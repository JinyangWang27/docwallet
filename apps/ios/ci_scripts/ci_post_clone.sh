#!/usr/bin/env bash
# Xcode Cloud: build the Rust core into Packages/DocWalletCore before Xcode resolves packages.
# The core's XCFramework and Swift bindings are git-ignored, so they are built here from core/ in this
# repository. Xcode Cloud runs this script from this directory after cloning.
set -euo pipefail

IOS="$(cd "$(dirname "$0")/.." && pwd)"

# build-xcframework.sh adds the iOS targets with rustup, so a Cargo without rustup is not enough.
export PATH="$HOME/.cargo/bin:$PATH"
if ! command -v rustup >/dev/null; then
  echo "==> installing Rust"
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --no-modify-path
fi
rustup show active-toolchain >/dev/null 2>&1 || rustup default stable

"$IOS/scripts/build-core.sh"

# The signing team is not in the project (see Config/Shared.xcconfig). Xcode Cloud provides it.
if [ -n "${CI_TEAM_ID:-}" ]; then
  echo "DEVELOPMENT_TEAM = $CI_TEAM_ID" > "$IOS/Config/Local.xcconfig"
fi
