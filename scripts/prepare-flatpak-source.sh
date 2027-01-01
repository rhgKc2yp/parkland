#!/bin/sh
# Network-enabled preparation, separate from the Flatpak build sandbox.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
GO=${GO:-go}
mode=${GATE_MODE:-with-gate}
version=${VERSION:-dev}
case "$mode" in with-gate|without-gate) ;; *) echo "invalid GATE_MODE: $mode" >&2; exit 2;; esac
case "$version" in ''|*[!A-Za-z0-9._+-]*) echo 'invalid VERSION' >&2; exit 2;; esac
pin=internal/gatepayload/pin.mk
gate_version=$(awk '$1 == "GATE_VERSION" {print $3}' "$pin")
gate_commit=$(awk '$1 == "GATE_COMMIT" {print $3}' "$pin")
[ "$(awk '$1 == "github.com/flatpark/gate" {print $2}' go.mod)" = "v$gate_version" ] || {
    echo 'gate pin and go.mod disagree' >&2; exit 1;
}
mkdir -p .cache
work=$(mktemp -d "$root/.cache/flatpak-source.XXXXXX")
cleanup() {
    if [ -d "$work/modcache" ]; then
        chmod -R u+w "$work/modcache"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
stage=$work/stage
mkdir -p "$stage/parkland" "$stage/go-proxy" "$work/modcache"
# Copy the working tree's sources, not .git, local builds or host caches.
# This also works with a GitHub source archive and uncommitted changes.
cp -a ./*.go go.mod go.sum LICENSE Makefile internal locales scripts packaging "$stage/parkland/"
rm -f "$stage/parkland/internal/gatepayload/data/gate.tar.gz"
# Fetch the immutable release source, not a Release asset. A local checkout
# is intentionally not accepted here: an edited tree could mismatch go.mod.
if [ "$mode" = with-gate ]; then
    mkdir -p "$work/gate-repo" "$stage/gate"
    git -C "$work/gate-repo" init -q
    git -C "$work/gate-repo" fetch --quiet --depth=1 https://github.com/flatpark/gate.git "refs/tags/v$gate_version"
    actual=$(git -C "$work/gate-repo" rev-parse 'FETCH_HEAD^{commit}')
    [ "$actual" = "$gate_commit" ] || { echo "gate tag changed: $actual" >&2; exit 1; }
    git -C "$work/gate-repo" archive "$actual" | tar -xf - -C "$stage/gate"
fi
# Use a fresh module cache and only the public module proxy. Do not silently
# change the upstream lockfiles. Go validates downloads against go.sum.
export GOENV=off GOWORK=off GOTOOLCHAIN=local GOFLAGS= GOMODCACHE="$work/modcache"
export GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org GOPRIVATE= GONOPROXY=none GONOSUMDB= GOINSECURE=
for module in parkland gate; do
    [ -d "$stage/$module" ] || continue
    cp "$stage/$module/go.mod" "$work/$module.mod"
    cp "$stage/$module/go.sum" "$work/$module.sum"
    (cd "$stage/$module" && "$GO" mod download all)
    cmp "$stage/$module/go.mod" "$work/$module.mod"
    # Downloading the entire graph may add checksums for modules unused by
    # the build. Check the original entries and restore the upstream lockfile.
    LC_ALL=C sort -u "$work/$module.sum" > "$work/$module.sum.original"
    LC_ALL=C sort -u "$stage/$module/go.sum" > "$work/$module.sum.downloaded"
    LC_ALL=C comm -23 "$work/$module.sum.original" "$work/$module.sum.downloaded" > "$work/$module.sum.missing"
    if [ -s "$work/$module.sum.missing" ]; then
        echo "existing Go checksums changed for $module" >&2
        cat "$work/$module.sum.missing" >&2
        exit 1
    fi
    cp "$work/$module.sum" "$stage/$module/go.sum"
done
# Only proxy protocol source files, no compiled objects, extracted cache,
# credentials, locks, sumdb cache or toolchains. Record byte hashes/URLs for
# downstream packagers to independently prepare their dependency declarations.
python3 - "$work/modcache/cache/download" "$stage" <<'PY'
import hashlib
import json
from pathlib import Path
import shutil
import sys
from urllib.parse import quote

cache, stage = map(Path, sys.argv[1:])
records = []
for src in sorted(cache.rglob('*')):
    rel = src.relative_to(cache)
    if not src.is_file() or '@v' not in rel.parts or src.suffix not in {'.mod', '.info', '.zip'}:
        continue
    dest = stage / 'go-proxy' / rel
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dest)
    with dest.open('rb') as f:
        digest = hashlib.file_digest(f, 'sha256').hexdigest()
    records.append({'path': rel.as_posix(), 'url': 'https://proxy.golang.org/' + quote(rel.as_posix(), safe='/@!+'),
                    'sha256': digest})
if not any(r['path'].endswith('.zip') for r in records):
    raise SystemExit('no Go module source archives staged')
(stage / 'go-proxy-lock.json').write_text(json.dumps(records, indent=2) + '\n')
PY
printf '%s\n' "$mode" > "$stage/gate-mode"
printf '%s\n' "$version" > "$stage/version"
# Publish only a fully prepared tree. A failed preparation keeps the last
# successful snapshot available for a deliberately offline rebuild.
rm -rf "$root/.cache/flatpak-source"
mv "$stage" "$root/.cache/flatpak-source"
printf 'Prepared %s (%s) in .cache/flatpak-source\n' "$version" "$mode"
