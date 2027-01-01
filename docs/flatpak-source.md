# Building Parkland from sources in Flatpak

The existing `make flatpak`, `make gui`, and FlatPark release workflow keep
working as before. The separate source build never reads `dist/` or downloads
Gate's release tarball. Both architectures use the GNOME SDK, not a binary
linked against the host distribution.

## Prerequisites

Linux with Flatpak, Git, GNU make, Python 3.11+, and Go matching `go.mod` for
source preparation. Install the SDK and Builder once, while online:

```sh
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install --user flathub org.flatpak.Builder org.gnome.Platform//51 \
  org.gnome.Sdk//51 org.freedesktop.Sdk.Extension.golang//26.08
```

The Go SDK extension must provide at least the Go version in `go.mod`.
The build uses `GOTOOLCHAIN=local`, so an incompatible extension fails rather
than downloading another toolchain.

## Two variants

```sh
# 1. Download source inputs only (network allowed before Flatpak Builder).
make flatpak-source-prepare GATE_MODE=with-gate VERSION=dev
# 2. This stage can run offline, including with a fresh Go cache.
make flatpak-source-build
# 3. Explicitly install the local result, if desired.
flatpak install --user .cache/flatpak-source-repo org.flatpark.Parkland
flatpak run org.flatpark.Parkland --version
```

For the build without an embedded Gate payload:

```sh
make flatpak-source-prepare GATE_MODE=without-gate VERSION=dev
make flatpak-source-build
```

`make flatpak-source GATE_MODE=with-gate VERSION=dev` runs preparation and
build in sequence. Both modes use the same app ID; install the one you wish to
test, not both at once. The existing user installation may be replaced by
an explicit install; use a test account or VM to avoid replacing a release.
The build alone does not install or change an app.

`without-gate` omits `gate.tar.gz` from the binary. It does **not** disable all
Gate-related UI or operations: the existing Go code can still manage an
already deployed payload, including migration and sync. It is not a security
isolation profile. No permissions have been widened in either mode.

## Source preparation and offline execution

* The Gate release tag must resolve to `GATE_COMMIT` in
  `internal/gatepayload/pin.mk`, and the version must match `go.mod`.
* `go mod download all` is executed only during preparation in a fresh cache;
  extra checksums for unused transitive modules may be added temporarily;
  existing checksums are checked and the upstream lockfile is restored. The
  checked-in module lockfiles remain unchanged. The staged file
  proxy contains only `.mod`, `.info` and source `.zip` files, with no toolchain,
  precompiled application or Gate release archive. The proxy lock records
  original URLs and byte hashes for downstream packaging.
* Builder receives the prepared snapshot under `.cache/flatpak-source`.
  The build explicitly disables source downloads; the manifest grants no
  build-time network access. The Go environment uses that file-only proxy,
  `GOTOOLCHAIN=local`, `-mod=readonly`, isolated caches and `GOWORK=off`.
  `GOSUMDB=off` in the offline stage does not turn off `go.sum` validation.
* `with-gate` builds Gate's Go program, C library, fish helper and tarball
  through its own pinned `make payload` target, with a fresh output directory.
  The tarball version, contents and ELF architecture are checked before
  embedding; its shared library must pass Gate's own GLIBC 2.34 check.
  Gate's binary payload and the Parkland executable are build outputs only.
* Wails uses Parkland's already tracked `internal/gui/assets` and `locales`
  through Go embedding. No npm, frontend asset download or Wails CLI is needed.
* Builder installs the desktop file, MetaInfo, SVG icon and licenses into
  `/app`; the smoke test validates `--version` and `--dump` inside Flatpak.

A successful preparation can be reused with `make flatpak-source-build` while
network access is unavailable. Re-run preparation whenever source, lockfiles,
version or variant changes. The workflow is configured to test both variants on x86_64 and
aarch64. The host SDK/Go extension must be installed before the offline stage.

## Downstream packaging notes

The local development manifest under `packaging/flatpak/source/` deliberately
uses a local directory input. It is not a distribution submission manifest.
A distribution can fetch the pinned Parkland and Gate Git sources as separate
input directories, and declare the individual sources found in
`.cache/flatpak-source/go-proxy-lock.json` (with SHA256 and proxy-relative path)
using its own manifest. The same `scripts/build-flatpak-source.sh` accepts
absolute paths to the assembled proxy, Gate source and installation prefix.
Do not commit the staged sources, Go caches, bundles or binary payloads.

Before a stable submission, maintainers must add accurate tagged release
entries to the upstream MetaInfo, check AppStream and permission moderation,
review the Gate security model, and verify SDK availability for both arches.
The source-build change does not claim approval of Gate or of the app's
existing runtime permissions.

For distribution diagnostics after the build, run:

```sh
flatpak run --command=flatpak-builder-lint org.flatpak.Builder repo .cache/flatpak-source-repo
```

The local development manifest uses a local source snapshot, so validate the
separately maintained distribution manifest rather than submitting this file.
