#!/usr/bin/env bash
# Xcode Cloud: build the Rust core into Packages/DocWalletCore before Xcode resolves packages.
# The core's XCFramework and Swift bindings are git-ignored, so they are built here from core/ in this
# repository. Xcode Cloud runs this script from this directory after cloning.
set -euo pipefail

IOS="$(cd "$(dirname "$0")/.." && pwd)"

if ! command -v cargo >/dev/null; then
  echo "==> installing Rust"
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --no-modify-path
fi
export PATH="$HOME/.cargo/bin:$PATH"

"$IOS/scripts/build-core.sh"
