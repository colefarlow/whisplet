#!/usr/bin/env bash
#
# prepare-runtime.sh — build and bundle the local inference server for Whisplet.
#
#   script/prepare-runtime.sh <path/to/Whisplet.app>
#
# Builds llama.cpp from pinned source with its compute backends linked
# STATICALLY, installs the result at Contents/Helpers/llama-server, keeps the
# upstream licenses, development-signs it, and then proves portability by looking at
# the images dyld actually loads.
#
# Why it builds instead of copying Homebrew's binary
# --------------------------------------------------
# Homebrew builds ggml with GGML_BACKEND_DL=ON: the CPU, Metal and BLAS backends
# are separate .so files discovered at runtime. ggml_backend_load_best() dlopens
# every matching file in every search path in order to score it, and the first
# search path is GGML_BACKEND_DIR, compiled into libggml as
# /opt/homebrew/Cellar/ggml/<v>/libexec. So a copied Homebrew binary loads
# Homebrew's backends no matter where the bundle sits, and no amount of
# install_name/rpath rewriting changes that — otool cannot see a dlopen.
#
# Building with GGML_BACKEND_DL=OFF links the backends into the binary, so no
# search path is ever consulted and there is nothing to discover. Metal shaders
# are embedded too, so there is no external .metallib to ship.
#
# Model weights are never bundled — they stay in the user's own folder.
#
set -euo pipefail

# Use your own signing identity. The default is an ad hoc local build.
SIGNING_IDENTITY="${WHISPLET_CODE_SIGN_IDENTITY:--}"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { printf 'prepare-runtime: %s\n' "$*" >&2; exit 1; }
note() { printf 'prepare-runtime: %s\n' "$*"; }
# Pins, source checkout and cmake, shared with the iPhone build.
. "$REPO_ROOT/script/llama-source.sh"

OUT_DIR="$BUILD_ROOT/llama-arm64"
BUILT_SERVER="$OUT_DIR/bin/llama-server"

# The exact flags that make the result standalone. Changing any of these
# invalidates the portability proof at the end of this script.
CMAKE_FLAGS=(
    -DCMAKE_BUILD_TYPE=Release
    -DBUILD_SHARED_LIBS=OFF          # one binary, no dylibs to place
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DGGML_BACKEND_DL=OFF            # THE fix: backends linked in, never dlopened
    -DGGML_METAL=ON
    -DGGML_METAL_EMBED_LIBRARY=ON    # shaders inside the binary, no .metallib
    -DGGML_OPENMP=OFF                # no libomp dependency
    -DGGML_NATIVE=OFF                # generic Apple Silicon, not this exact chip
    -DGGML_ACCELERATE=ON             # BLAS via the system Accelerate framework
    -DLLAMA_CURL=OFF                 # no remote model resolution, ever
    -DLLAMA_OPENSSL=OFF              # loopback HTTP only; drops libssl/libcrypto
    -DLLAMA_BUILD_TESTS=OFF
    -DLLAMA_BUILD_EXAMPLES=OFF
    -DLLAMA_BUILD_TOOLS=ON
    -DLLAMA_BUILD_SERVER=ON
    -DLLAMA_BUILD_IS_DEV=OFF         # the pin is a release tag, not a nightly
)

[ $# -eq 1 ] || die "usage: $(basename "$0") <path/to/Whisplet.app>"
APP="$1"
[ -d "$APP/Contents" ] || die "$APP does not look like an app bundle"

HELPERS="$APP/Contents/Helpers"
LICENSES="$APP/Contents/Resources/runtime-licenses"

# --- Build ------------------------------------------------------------------
build_server() {
    note "configuring (backends static, Metal embedded)"
    arch -arm64 "$CMAKE_BIN" -S "$SRC_DIR" -B "$OUT_DIR" "${CMAKE_FLAGS[@]}" > "$BUILD_ROOT/configure.log" 2>&1 \
        || { tail -20 "$BUILD_ROOT/configure.log" >&2; die "cmake configure failed"; }
    grep -q "Including METAL backend" "$BUILD_ROOT/configure.log" \
        || die "the Metal backend was not included; refusing to ship a CPU-only runtime"

    note "building llama-server"
    arch -arm64 "$CMAKE_BIN" --build "$OUT_DIR" --target llama-server -j "$(sysctl -n hw.ncpu)" \
        > "$BUILD_ROOT/build.log" 2>&1 \
        || { tail -20 "$BUILD_ROOT/build.log" >&2; die "build failed"; }
    [ -x "$BUILT_SERVER" ] || die "build reported success but $BUILT_SERVER is missing"
}

# Reuse a previous build only when it is the pinned version; a pin change
# rebuilds instead of failing the version check below.
if [ -x "$BUILT_SERVER" ] && [ "${WHISPLET_FORCE_REBUILD:-0}" != "1" ] \
    && "$BUILT_SERVER" --version 2>&1 | head -1 | grep -q "$EXPECTED_VERSION.*$EXPECTED_SHORT_COMMIT"; then
    note "reusing existing build at ${BUILT_SERVER#"$REPO_ROOT"/}"
else
    ensure_cmake
    ensure_source
    build_server
fi

# --- Validate the built binary before it goes anywhere -----------------------
lipo -info "$BUILT_SERVER" 2>/dev/null | grep -q "arm64" \
    || die "the built binary is not arm64"
VERSION_LINE="$("$BUILT_SERVER" --version 2>&1 | head -1)"
case "$VERSION_LINE" in
    *"$EXPECTED_VERSION"*"$EXPECTED_SHORT_COMMIT"*) ;;
    *) die "version mismatch. expected $EXPECTED_VERSION ($EXPECTED_SHORT_COMMIT), got: $VERSION_LINE" ;;
esac
note "built: $VERSION_LINE"

# --- Install ----------------------------------------------------------------
mkdir -p "$HELPERS" "$LICENSES"
TARGET_SERVER="$HELPERS/llama-server"
cp -f "$BUILT_SERVER" "$TARGET_SERVER"
chmod u+w "$TARGET_SERVER"
note "installed -> Contents/Helpers/llama-server"

# Static build: nothing else to place. Say so out loud, because the previous
# version of this script shipped nine dylibs and still was not portable.
DYLIB_COUNT=0
if [ -d "$APP/Contents/Frameworks" ]; then
    DYLIB_COUNT="$(ls -1 "$APP/Contents/Frameworks"/*.dylib 2>/dev/null | wc -l | tr -d ' ')"
fi

# --- Licenses ---------------------------------------------------------------
cp -f "$SRC_DIR/LICENSE" "$LICENSES/LICENSE-llama.cpp.txt" \
    || die "missing llama.cpp LICENSE; refusing to ship without it"
[ -f "$SRC_DIR/vendor/cpp-httplib/LICENSE" ] \
    && cp -f "$SRC_DIR/vendor/cpp-httplib/LICENSE" "$LICENSES/LICENSE-cpp-httplib.txt"
note "retained upstream licenses in ${LICENSES#"$APP"/}"

# --- Development signature -------------------------------------------------
codesign --force --sign "$SIGNING_IDENTITY" --timestamp=none "$TARGET_SERVER" >/dev/null 2>&1 \
    || die "failed to sign llama-server with the configured development identity"
note "development-signed the helper"

# --- Seal the outer bundle --------------------------------------------------
# Staging is finished, and adding the helper and the licenses invalidated the
# signature Xcode wrote over the app's resources. Without resealing, the app
# reports "a sealed resource is missing or invalid" and macOS can refuse to run
# it — the helper alone being signed is not enough. --deep reseals the nested
# helper together with the app.
#
# Use the same stable development identity for the helper and the outer app.
note "sealing the app bundle"
codesign --force --deep --sign "$SIGNING_IDENTITY" --timestamp=none "$APP" >/dev/null 2>&1 \
    || die "could not seal $APP. This step needs a real .app with an Info.plist and an executable."

# Hard gate. An app that does not verify is not shippable, whatever else passed.
if ! codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    # `|| true`: this pipeline is expected to fail — it exists to show why —
    # and pipefail would otherwise abort before the explanation below is printed.
    codesign --verify --deep --strict "$APP" 2>&1 | head -5 >&2 || true
    die "the sealed app does not verify"
fi
note "outer signature verified"

# --- Static proof -----------------------------------------------------------
note "checking declared dependencies"
STATIC_VIOLATIONS="$(otool -L "$TARGET_SERVER" | tail -n +2 | awk '{print $1}' \
    | grep -vE "^/usr/lib/|^/System/" || true)"
[ -z "$STATIC_VIOLATIONS" ] || die "non-system declared dependency: $STATIC_VIOLATIONS"

# --- Loaded-image proof -----------------------------------------------------
# The check that actually matters. otool cannot see a dlopen, which is exactly
# how the previous bundle kept a Homebrew dependency while passing inspection.
# This runs the real binary and looks at what dyld really mapped.
note "verifying loaded images (this is the check otool cannot do)"
LOADER_LOG="$BUILD_ROOT/loaded-images.log"
env -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH -u DYLD_INSERT_LIBRARIES \
    -u DYLD_FRAMEWORK_PATH -u DYLD_FALLBACK_FRAMEWORK_PATH \
    DYLD_PRINT_LIBRARIES=1 "$TARGET_SERVER" --list-devices > "$LOADER_LOG" 2>&1 \
    || die "the installed binary failed to run --list-devices"

LOADED="$(grep -E "^dyld\[[0-9]+\]: <[0-9A-Fa-f-]+> /" "$LOADER_LOG" | sed -E 's/^.*> //' || true)"
[ -n "$LOADED" ] || die "no loaded images were reported; the proof is inconclusive"

TOTAL_IMAGES="$(printf '%s\n' "$LOADED" | wc -l | tr -d ' ')"
FOREIGN="$(printf '%s\n' "$LOADED" \
    | grep -vE "^/usr/lib/|^/System/" \
    | grep -vFx "$TARGET_SERVER" || true)"

if [ -n "$FOREIGN" ]; then
    printf 'prepare-runtime: images loaded from outside the bundle and the OS:\n' >&2
    printf '  %s\n' $FOREIGN >&2
    die "the bundle is NOT portable"
fi

# Belt and braces: name the paths that caused the original failure.
if printf '%s\n' "$LOADED" | grep -qE "/opt/homebrew|/usr/local|/opt/local"; then
    die "a package-manager path was loaded; the bundle is NOT portable"
fi

# --- Metal proof ------------------------------------------------------------
# A CPU-only fallback would be portable and useless. Require a real GPU device.
grep -qE "^ *MTL[0-9]+:" "$LOADER_LOG" \
    || { grep -A5 "Available devices" "$LOADER_LOG" >&2; die "no Metal device was reported"; }
METAL_DEVICE="$(grep -E "^ *MTL[0-9]+:" "$LOADER_LOG" | head -1 | sed 's/^ *//')"

printf '\nprepare-runtime: done.\n'
printf '  server:        %s\n' "${TARGET_SERVER#"$APP"/}"
printf '  version:       %s\n' "$VERSION_LINE"
printf '  bundled dylibs: %s (backends are linked in, not discovered)\n' "$DYLIB_COUNT"
printf '  loaded images:  %s, all from the OS or the bundle itself\n' "$TOTAL_IMAGES"
printf '  metal device:   %s\n' "$METAL_DEVICE"
printf '  licenses:       %s\n' "${LICENSES#"$APP"/}"
printf '  signature:      helper and outer app development-signed, verified strict\n'
printf '  models stay in the user-selected folder; no weights are bundled.\n'
