#!/usr/bin/env bash
# Builds DocWalletCoreFFI.xcframework (static library) and the UniFFI Swift bindings.
#
# Usage: scripts/build-xcframework.sh [--out DIR] [--debug]
#   --out DIR   where to write DocWalletCoreFFI.xcframework and docwallet_core.swift (default: build/apple)
#   --debug     build the debug profile (faster, larger)
#
# Slices: aarch64-apple-ios (devices) and a fat simulator library (aarch64-apple-ios-sim + x86_64-apple-ios).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/apple"
PROFILE=release
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) OUT="$2"; shift 2 ;;
    --debug) PROFILE=debug; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

# Use full Xcode even when xcode-select points at the Command Line Tools.
if [[ -z "${DEVELOPER_DIR:-}" ]] && xcode-select -p 2>/dev/null | grep -q CommandLineTools \
   && [[ -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export IPHONEOS_DEPLOYMENT_TARGET=17.0

LIB=libdocwallet_ffi.a
CARGO_FLAGS=(-p docwallet-ffi --lib --locked)
[[ "$PROFILE" == release ]] && CARGO_FLAGS+=(--release)
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)

cd "$ROOT"
rustup target add "${TARGETS[@]}" >/dev/null
for t in "${TARGETS[@]}"; do
  echo "==> cargo build $t ($PROFILE)"
  cargo build "${CARGO_FLAGS[@]}" --target "$t"
done

# Bindings are generated from the host library's embedded UniFFI metadata.
echo "==> generating Swift bindings"
cargo build "${CARGO_FLAGS[@]}"
WORK="$ROOT/build/work"
rm -rf "$WORK" && mkdir -p "$WORK/headers" "$WORK/sim" "$WORK/bindings"
cargo run -q -p docwallet-ffi --features cli --bin uniffi-bindgen --locked -- \
  generate --library "target/$PROFILE/libdocwallet_ffi.dylib" --language swift --out-dir "$WORK/bindings"

cp "$WORK/bindings/docwallet_coreFFI.h" "$WORK/headers/"
cp "$WORK/bindings/docwallet_coreFFI.modulemap" "$WORK/headers/module.modulemap"

lipo -create \
  "target/aarch64-apple-ios-sim/$PROFILE/$LIB" \
  "target/x86_64-apple-ios/$PROFILE/$LIB" \
  -output "$WORK/sim/$LIB"

echo "==> creating xcframework"
mkdir -p "$OUT"
rm -rf "$OUT/DocWalletCoreFFI.xcframework"
xcodebuild -create-xcframework \
  -library "target/aarch64-apple-ios/$PROFILE/$LIB" -headers "$WORK/headers" \
  -library "$WORK/sim/$LIB" -headers "$WORK/headers" \
  -output "$OUT/DocWalletCoreFFI.xcframework" >/dev/null
cp "$WORK/bindings/docwallet_core.swift" "$OUT/docwallet_core.swift"

echo "==> done: $OUT"
# The last commit that touched this directory (the core lives in a monorepo, so HEAD may be an app commit).
REV="$(git -C "$ROOT" log -1 --format=%h -- . 2>/dev/null || true)"
echo "    core ${REV:-unknown}$(git -C "$ROOT" diff --quiet HEAD -- . 2>/dev/null || echo '-dirty')"
