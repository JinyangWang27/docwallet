#!/usr/bin/env bash
# Builds the Rust core (core/ in this monorepo by default) into the local Swift package
# Packages/DocWalletCore. Re-run after changing or updating the core.
#   DOCWALLET_CORE_DIR=/path/to/core scripts/build-core.sh [--debug]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="$(cd "${DOCWALLET_CORE_DIR:-$ROOT/../../core}" 2>/dev/null && pwd)" \
  || { echo "core not found at ${DOCWALLET_CORE_DIR:-$ROOT/../../core}" >&2; exit 1; }
PKG="$ROOT/Packages/DocWalletCore"
[[ -x "$CORE/scripts/build-xcframework.sh" ]] || { echo "core not found at $CORE" >&2; exit 1; }

mkdir -p "$PKG/Sources/DocWalletCore"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
"$CORE/scripts/build-xcframework.sh" --out "$OUT" "$@"
rm -rf "$PKG/DocWalletCoreFFI.xcframework"
mv "$OUT/DocWalletCoreFFI.xcframework" "$PKG/"
mv "$OUT/docwallet_core.swift" "$PKG/Sources/DocWalletCore/docwallet_core.swift"
# The last commit that touched the core directory, so iOS-only commits don't change it. "-dirty" marks
# uncommitted core changes; "unknown" means the core isn't in a Git checkout.
REV="$(git -C "$CORE" log -1 --format=%H -- . 2>/dev/null || true)"
if [[ -z "$REV" ]]; then
  REV=unknown
elif ! git -C "$CORE" diff --quiet HEAD -- . 2>/dev/null; then
  REV="$REV-dirty"
fi
echo "$REV" > "$PKG/CORE_REVISION"
echo "DocWalletCore package updated from core $REV"
