#!/usr/bin/env bash
#
# prepare-ios-llama.sh — build the iPhone's llama.xcframework from pinned source.
#
#   script/prepare-ios-llama.sh
#
# Upstream release xcframeworks stopped carrying iOS Simulator slices after
# b10360 (ggml-org/llama.cpp#27252 builds only macOS and iOS device). Hosted
# tests and CI run in the Simulator, so this builds the device and Simulator
# slices with upstream's own build-xcframework.sh at the commit the Mac helper
# uses. The result lands at ios/Dependencies/build/llama.xcframework, which
# ios/Dependencies/Package.swift references by path.
#
# A finished framework is cached per commit under ~/Library/Caches/Whisplet so
# that a clean CI checkout copies it instead of rebuilding for several minutes.
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { printf 'prepare-ios-llama: %s\n' "$*" >&2; exit 1; }
note() { printf 'prepare-ios-llama: %s\n' "$*"; }
. "$REPO_ROOT/script/llama-source.sh"

TARGET="$REPO_ROOT/ios/Dependencies/build/llama.xcframework"
CACHE="${WHISPLET_CACHE_DIR:-$HOME/Library/Caches/Whisplet}/llama-xcframework/$LLAMA_COMMIT/llama.xcframework"
STAMP=".whisplet-llama-commit"
SLICES=(ios-arm64 ios-arm64_x86_64-simulator)

# The framework is complete only with both slices and the pin's stamp.
is_complete() {
    [ "$(cat "$1/$STAMP" 2>/dev/null)" = "$LLAMA_COMMIT" ] || return 1
    local slice
    for slice in "${SLICES[@]}"; do
        [ -f "$1/$slice/llama.framework/llama" ] || return 1
        [ -f "$1/$slice/llama.framework/Headers/llama.h" ] || return 1
    done
}

if is_complete "$TARGET"; then
    note "llama.xcframework is current ($LLAMA_TAG)"
    exit 0
fi

if ! is_complete "$CACHE"; then
    ensure_cmake
    ensure_source
    note "building iOS device and Simulator slices (several minutes)"
    LOG="$BUILD_ROOT/ios-llama-xcframework.log"
    mkdir -p "$BUILD_ROOT"
    (cd "$SRC_DIR" && PATH="$(dirname "$CMAKE_BIN"):$PATH" ./build-xcframework.sh ios-sim ios-device) \
        > "$LOG" 2>&1 || { tail -30 "$LOG" >&2; die "build-xcframework.sh failed; log: $LOG"; }
    BUILT="$SRC_DIR/build-apple/llama.xcframework"
    printf '%s\n' "$LLAMA_COMMIT" > "$BUILT/$STAMP"
    is_complete "$BUILT" || die "the built framework is missing a device or Simulator slice"
    rm -rf "$CACHE"
    mkdir -p "$(dirname "$CACHE")"
    ditto "$BUILT" "$CACHE"
fi

rm -rf "$TARGET"
mkdir -p "$(dirname "$TARGET")"
ditto "$CACHE" "$TARGET"
is_complete "$TARGET" || die "copying the framework into ios/Dependencies failed"
note "llama.xcframework ready at ${TARGET#"$REPO_ROOT"/} ($LLAMA_TAG)"
