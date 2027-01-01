#!/bin/sh
# Compile and install from prepared sources. No network or host Go cache.
# Run from the Parkland source root (e.g. inside Flatpak Builder).
set -eu
[ "$#" -eq 5 ] || { echo 'usage: build-flatpak-source.sh MODE VERSION GO_PROXY GATE_SOURCE PREFIX' >&2; exit 2; }
mode=$1
version=$2
proxy=$3
gate_source=$4
prefix=$5
case "$mode" in with-gate|without-gate) ;; *) echo "invalid mode: $mode" >&2; exit 2;; esac
case "$version" in ''|*[!A-Za-z0-9._+-]*) echo 'invalid version' >&2; exit 2;; esac
[ -d "$proxy" ] && [ -f go.mod ] && [ -f go.sum ] || { echo 'missing source or Go proxy mirror' >&2; exit 1; }
proxy=$(cd "$proxy" && pwd -P)
case "$proxy" in *[!A-Za-z0-9_./+-]*) echo 'proxy path has unsupported URL characters' >&2; exit 2;; esac
case "$prefix" in /*) ;; *) echo 'PREFIX must be absolute' >&2; exit 2;; esac
GO=${GO:-go}
GOFMT=${GOFMT:-gofmt}
work=$(mktemp -d)
cleanup() {
    if [ -d "$work/modcache" ]; then
        chmod -R u+w "$work/modcache"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS='-mod=readonly -buildvcs=false'
export GOPROXY="file://$proxy" GOSUMDB=off GOPRIVATE= GONOPROXY=none GONOSUMDB= GOINSECURE=
export GOMODCACHE="$work/modcache" GOCACHE="$work/buildcache"
cp go.mod "$work/parkland.mod"
cp go.sum "$work/parkland.sum"
export GOOS=linux
case $(uname -m) in x86_64) export GOARCH=amd64;; aarch64) export GOARCH=arm64;; *) echo 'unsupported architecture' >&2; exit 1;; esac
arch=$(uname -m)
# Do not reuse a prebuilt or previously embedded payload, even in a dirty tree.
payload=internal/gatepayload/data/gate.tar.gz
[ ! -e "$payload" ] || { echo "unexpected existing $payload (remove it before building)" >&2; exit 1; }
# Remove only the payload created by this invocation, on both success/failure.
trap 'rm -f "$payload"; cleanup' EXIT
if [ "$mode" = with-gate ]; then
    gate_version=$(awk '$1 == "GATE_VERSION" {print $3}' internal/gatepayload/pin.mk)
    [ "$(awk '$1 == "github.com/flatpark/gate" {print $2}' go.mod)" = "v$gate_version" ] || { echo 'gate pin mismatch' >&2; exit 1; }
    [ -f "$gate_source/Makefile" ] && [ -f "$gate_source/go.mod" ] || { echo 'missing Gate source' >&2; exit 1; }
    # Fresh output directory prevents old native objects from being reused.
    # The upstream target builds the static Go executable, C shared library,
    # fish helper and deterministic tarball. Keep its original ABI cap.
    cp "$gate_source/go.mod" "$work/gate.mod"
    cp "$gate_source/go.sum" "$work/gate.sum"
    make -C "$gate_source" payload GO="$GO" GOFMT="$GOFMT" ARCH="$arch" VERSION="$gate_version" BUILD="$work/gate" SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
    cmp "$gate_source/go.mod" "$work/gate.mod"
    cmp "$gate_source/go.sum" "$work/gate.sum"
    sh "$gate_source/scripts/check-glibc.sh" "$work/gate/payload/lib/libgate.so" 2.34
    tarball="$work/gate/dist/gate-$gate_version-$arch.tar.gz"
    [ "$(tar xzOf "$tarball" VERSION)" = "$gate_version" ]
    tar tzf "$tarball" bin/gate lib/libgate.so share/fish/vendor_functions.d/fish_command_not_found.fish VERSION LICENSE >/dev/null
    install -m644 "$tarball" "$payload"
fi
# Wails compiles the already tracked JS/CSS/HTML assets via go:embed;
# no Node/npm or Wails CLI is needed. Use the SDK's GTK/WebKit libraries.
# Check the actual embedded data (including its architecture) before linking.
# Tests never deploy Gate or modify host overrides.
expected=none
[ "$mode" = without-gate ] || expected=$gate_version
PARKLAND_EXPECT_GATE="$expected" CGO_ENABLED=0 "$GO" test -count=1 -run '^TestEmbeddedBuildPayload$' ./internal/gatepayload
export CGO_ENABLED=1
pkg-config --exists gtk4 webkitgtk-6.0
"$GO" build -tags production -trimpath -ldflags="-s -w -X main.version=$version" -o "$work/parkland" .
cmp go.mod "$work/parkland.mod"
cmp go.sum "$work/parkland.sum"
# Verify the executable version before installing.
[ "$("$work/parkland" --version)" = "$version" ]
app=org.flatpark.Parkland
install -Dm755 "$work/parkland" "$prefix/bin/$app"
install -Dm644 "packaging/flatpak/$app.desktop" "$prefix/share/applications/$app.desktop"
install -Dm644 "packaging/flatpak/$app.metainfo.xml" "$prefix/share/metainfo/$app.metainfo.xml"
install -Dm644 "packaging/flatpak/$app.svg" "$prefix/share/icons/hicolor/scalable/apps/$app.svg"
install -Dm644 LICENSE "$prefix/share/licenses/$app/parkland/LICENSE"
if [ "$mode" = with-gate ]; then
    install -Dm644 "$gate_source/LICENSE" "$prefix/share/licenses/$app/gate/LICENSE"
fi
# Preserve licenses shipped by Go dependencies actually extracted for either
# build. Keep their module-relative paths to avoid collisions between versions.
find "$GOMODCACHE" -type f \
    \( -iname 'license*' -o -iname 'copying*' -o -iname 'notice*' \) \
    -exec sh -c '
        root=$1; dest=$2; shift 2
        for f do
            install -Dm644 "$f" "$dest/${f#"$root/"}" || exit
        done
    ' sh "$GOMODCACHE" "$prefix/share/licenses/$app/go-modules" {} +
