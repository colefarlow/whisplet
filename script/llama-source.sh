#!/usr/bin/env bash
#
# llama-source.sh — the one llama.cpp pin both apps build from.
#
# Sourced, never run, by prepare-runtime.sh (the Mac's bundled llama-server)
# and prepare-ios-llama.sh (the iPhone's llama.xcframework), so the two
# platforms cannot drift onto different engine versions. The caller defines
# REPO_ROOT, die and note before sourcing.

# --- Pins -------------------------------------------------------------------
# v0.7.0 is build 11669. It is past CVE-2026-107183 (b8227 through b11393).
LLAMA_TAG="${WHISPLET_LLAMA_TAG:-v0.7.0}"
LLAMA_COMMIT="${WHISPLET_LLAMA_COMMIT:-620d2225cc436ab0b001e3200e590e3b286ef9ab}"
EXPECTED_VERSION="${WHISPLET_LLAMA_VERSION:-11669}"
EXPECTED_SHORT_COMMIT="${WHISPLET_LLAMA_SHORT_COMMIT:-620d2225c}"
LLAMA_REPO="${WHISPLET_LLAMA_REPO:-https://github.com/ggml-org/llama.cpp.git}"
# Pinned build tool, fetched as a wheel into our own build directory.
CMAKE_VERSION="${WHISPLET_CMAKE_VERSION:-3.31.4}"

BUILD_ROOT="$REPO_ROOT/build"          # gitignored
SRC_DIR="$BUILD_ROOT/src/llama.cpp"
TOOLCHAIN="$BUILD_ROOT/toolchain"

# --- Build tooling ----------------------------------------------------------
# Everything lands under build/, which is gitignored. No global configuration is
# changed and nothing is installed outside this repository.
find_cmake() {
    local wheel
    wheel="$(ls -d "$TOOLCHAIN"/venv/lib/python*/site-packages/cmake/data/bin/cmake 2>/dev/null | head -1 || true)"
    if [ -n "$wheel" ] && [ -x "$wheel" ]; then printf '%s\n' "$wheel"; return 0; fi
    if command -v cmake >/dev/null 2>&1; then command -v cmake; return 0; fi
    return 1
}

ensure_cmake() {
    if CMAKE_BIN="$(find_cmake)"; then return 0; fi
    note "cmake not found; fetching the pinned wheel into build/toolchain"
    command -v python3 >/dev/null 2>&1 || die "python3 is required to fetch the pinned cmake wheel"
    python3 -m venv "$TOOLCHAIN/venv" >/dev/null 2>&1 || die "could not create the local build venv"
    "$TOOLCHAIN/venv/bin/pip" install --quiet --disable-pip-version-check "cmake==$CMAKE_VERSION" \
        || die "could not install cmake==$CMAKE_VERSION"
    CMAKE_BIN="$(find_cmake)" || die "cmake still not available after install"
}

# --- Source at the exact pin -------------------------------------------------
ensure_source() {
    if [ ! -d "$SRC_DIR/.git" ]; then
        note "cloning llama.cpp $LLAMA_TAG"
        mkdir -p "$(dirname "$SRC_DIR")"
        git clone --quiet --filter=blob:none --no-checkout "$LLAMA_REPO" "$SRC_DIR" \
            || die "could not clone $LLAMA_REPO"
    fi
    local head
    head="$(git -C "$SRC_DIR" rev-parse HEAD 2>/dev/null || echo none)"
    if [ "$head" != "$LLAMA_COMMIT" ]; then
        note "checking out $LLAMA_TAG"
        git -C "$SRC_DIR" fetch --quiet --filter=blob:none origin tag "$LLAMA_TAG" \
            || die "could not fetch tag $LLAMA_TAG"
        git -C "$SRC_DIR" checkout --quiet "$LLAMA_TAG" || die "could not check out $LLAMA_TAG"
    fi
    head="$(git -C "$SRC_DIR" rev-parse HEAD)"
    [ "$head" = "$LLAMA_COMMIT" ] || die "source is at $head, expected the pin $LLAMA_COMMIT"

    # The reported build number is the commit count, so a shallow clone would
    # report the wrong version. Deepen once if needed.
    if [ -f "$SRC_DIR/.git/shallow" ]; then
        note "deepening the clone so the build number is accurate"
        git -C "$SRC_DIR" fetch --quiet --unshallow --filter=blob:none origin || true
    fi
    note "source pinned at $LLAMA_TAG ($(git -C "$SRC_DIR" rev-parse --short HEAD))"
}
