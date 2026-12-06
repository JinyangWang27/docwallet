#!/usr/bin/env bash
# Builds the Rust core (sibling checkout ../docwallet-core by default) into the local
# Swift package Packages/DocWalletCore. Re-run after changing or updating the core.
#   DOCWALLET_CORE_DIR=/path/to/docwallet-core scripts/build-core.sh [--debug]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="${DOCWALLET_CORE_DIR:-$ROOT/../docwallet-core}"
PKG="$ROOT/Packages/DocWalletCore"
[[ -x "$CORE/scripts/build-xcframework.sh" ]] || { echo "docwallet-core not found at $CORE" >&2; exit 1; }

mkdir -p "$PKG/Sources/DocWalletCore"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
"$CORE/scripts/build-xcframework.sh" --out "$OUT" "$@"
rm -rf "$PKG/DocWalletCoreFFI.xcframework"
mv "$OUT/DocWalletCoreFFI.xcframework" "$PKG/"
mv "$OUT/docwallet_core.swift" "$PKG/Sources/DocWalletCore/docwallet_core.swift"
git -C "$CORE" rev-parse HEAD > "$PKG/CORE_REVISION"
echo "DocWalletCore package updated from core $(cat "$PKG/CORE_REVISION")"
