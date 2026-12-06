# DocWallet

*Your boring important stuff organized.*

DocWallet is a private, local-first wallet for reference copies of personal documents: passports, ID cards,
residence permits, visas, driving licences, bank and insurance cards and certificates. It has no backend, no
accounts, no analytics and no network use.

The document rules (templates, field sensitivity, validation, ICAO 9303 MRZ, IBAN/Luhn, expiry, versioned
DTOs) live in a platform-independent Rust core. Each app reaches the core through UniFFI bindings and owns its
UI, storage, encryption and platform integration.

## Layout

| Path | What | Docs |
|------|------|------|
| [`core/`](core) | Rust workspace: `docwallet-core` (pure domain crate) and `docwallet-ffi` (UniFFI adapter) | [core/README.md](core/README.md) |
| [`apps/ios/`](apps/ios) | SwiftUI app (iOS 17+) | [apps/ios/README.md](apps/ios/README.md), [architecture](apps/ios/docs/ARCHITECTURE.md), [security](apps/ios/docs/SECURITY.md) |

Other apps that reuse the core (for example Android or web) would go under `apps/`.

## Build

Core (Rust stable via rustup):

```sh
cd core
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

iOS app (macOS with Xcode and rustup):

```sh
cd apps/ios
scripts/build-core.sh            # builds core/ into Packages/DocWalletCore; re-run after core changes
xcodebuild -project DocWallet.xcodeproj -scheme DocWallet \
  -destination 'platform=iOS Simulator,name=<simulator name>' test
```

See [apps/ios/README.md](apps/ios/README.md) for running on a device and the manual test checklist.

## CI

GitHub Actions in [`.github/workflows/`](.github/workflows): `core.yml` (fmt, clippy, tests) runs when `core/`
changes. `ios.yml` builds the core and runs the iOS unit tests; it is manual-only until GitHub's macOS runners
have Xcode 27, which the app needs.

## Licence

MIT. See [LICENSE](LICENSE).
