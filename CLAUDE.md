# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

One Git repo (monorepo) with two parts:

- `core/`: Rust workspace. It holds the platform-independent document rules (templates, field sensitivity,
  normalization/validation, ICAO 9303 MRZ, IBAN/Luhn, expiry, versioned serde DTOs).
- `apps/ios/`: SwiftUI app (iOS 17+). It handles UI, SwiftData persistence, encryption, biometrics, OCR,
  reminders and localization.

Future apps that reuse the core (Android, web) go under `apps/`.

DocWallet is a local-first wallet for reference copies of personal documents. It has no backend, accounts,
analytics or network use, so don't add any.

CI is GitHub Actions (`.github/workflows/`): `core.yml` runs fmt/clippy/tests on `core/` changes. `ios.yml`
builds the core and runs `DocWalletTests` on a macOS runner, but is manual-only (`workflow_dispatch`) because
hosted runners have Xcode 26.6 at most and the app needs Xcode 27. Run the iOS tests locally.

## Commands

### Rust core (`cd core`)

```sh
cargo fmt --all --check                                  # rustfmt.toml: max_width = 110
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cargo test -p docwallet-core mrz::                       # one module's tests
cargo test -p docwallet-core <test_name>                 # single test
scripts/build-xcframework.sh [--out DIR] [--debug]       # XCFramework + Swift bindings → build/apple/
```

Tests are inline `#[cfg(test)]` modules in each source file.

### iOS app (`cd apps/ios`)

```sh
scripts/build-core.sh [--debug]     # REQUIRED first, and after every core change (uses ../../core,
                                    # or DOCWALLET_CORE_DIR)
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # only if xcode-select points at the CLT
xcodebuild -project DocWallet.xcodeproj -scheme DocWallet \
  -destination 'platform=iOS Simulator,name=<simulator>' test
# single test:
xcodebuild ... test -only-testing:DocWalletTests/CoreIntegrationTests/testMRZParsing
```

List simulators with `xcrun simctl list devices available`.

`build-core.sh` writes git-ignored generated files into `apps/ios/Packages/DocWalletCore/`:
`DocWalletCoreFFI.xcframework`, `Sources/DocWalletCore/docwallet_core.swift` and `CORE_REVISION` (the last
commit that touched `core/`, with `-dirty` for uncommitted core changes). If the app fails to compile against
core types, rebuild the core before anything else.

**Localization:** UI text goes in `apps/ios/DocWallet/Localizable.xcstrings` (English and Simplified Chinese).
After you change UI strings:

1. Build for the simulator with `-derivedDataPath build/DerivedData`.
2. Add the zh-Hans translations to `apps/ios/scripts/gen_strings.py`.
3. Run `scripts/gen_strings.py`. It regenerates the catalog, so don't edit the catalog by hand.

## Architecture

### Rust ↔ Swift boundary

- `core/crates/docwallet-core` is pure Rust and depends only on `serde`: no I/O, async or platform code. It
  knows nothing about FFI.
- `core/crates/docwallet-ffi` is a thin UniFFI adapter. It re-declares the core types with
  `#[uniffi::remote(...)]`, so **adding or changing a public core enum or struct means you must update its
  mirror in `core/crates/docwallet-ffi/src/lib.rs` too**. Core `Date` crosses the boundary as the custom type
  `IsoDate` (a `YYYY-MM-DD` `String` in Swift). It's named that way to avoid shadowing `Foundation.Date`.
- The bindings are generated from the host dylib's metadata by the in-repo `uniffi-bindgen` binary
  (`--features cli`).
- On the Swift side, `apps/ios/DocWallet/Core/CoreBridge.swift` only adds persistence raw values, localized
  names and symbols on top of the UniFFI types. **Don't duplicate domain rules in Swift.** Validation,
  templates, MRZ parsing, suggestions and expiry belong in Rust.
- `model::WalletDto` (`SCHEMA_VERSION`) is the portable DTO used for backups.
- A change that touches both the core and the app can now be one commit or PR.

### iOS app (paths relative to `apps/ios/`)

- `Storage/WalletStore.swift` handles all persistence and is the **only** route to protected plaintext.
  Reveal, copy, attachment reads and edits go through it. They need an unlocked session, or else they
  authenticate for that action (see Security invariants below).
- `Model/Schema.swift`: SwiftData `DocWalletSchema` (a `VersionedSchema`) plus `DocWalletMigrationPlan`.
  A model change needs a schema version and migration.
- `Security/`: `Vault` (AES-GCM, with one 256-bit key in the Keychain, `WhenUnlockedThisDeviceOnly`; the
  record UUID is the associated data), `Authenticator`, `SecureClipboard` (local-only and expiring) and
  `PrivacySession` (clears revealed state when the app goes to the background).
- Data model: `Holder` → `Document` → `DocumentField` / `DocumentVersion` → `Attachment`. Fields belong to the
  document and are shared by its versions (original, attestation, translation…); a version is pages only.
  Every document has at least one version (schema 1 data migrates to one Original version).
  - Protected field values live only in `sealedValue`. Unprotected ones live in `plainValue`.
  - Attachments are encrypted files at `Attachments/<uuid>.dwenc`.
  - Search covers only the title, type and holder name.
- `Services/`: encrypted backup file format and the reminder scheduler.
- `Features/`: SwiftUI screens.
- `Preview/`: DEBUG-only synthetic data. `PreviewAuthenticator` always refuses.

### Security invariants (see `apps/ios/docs/SECURITY.md`)

- The app unlocks once per session (`WalletStore.unlock`, a fresh `LAContext`) and relocks after the auto-lock
  delay chosen in Settings (`AutoLock`: Immediately, 1, 5 or 15 minutes; default 5) in the background;
  "Immediately" locks on entering the background. `PrivacySession.shouldRelock` is the decision. While unlocked, reveal/copy/attachment/edit don't prompt;
  backup export always creates a **fresh** `LAContext`. The passcode fallback appears only as an explicit
  "Use Passcode" choice when biometrics are unavailable or locked out.
- Never log values (no `print` or `os_log` of field data), and never put values in error messages.
- Imports stay in memory: nothing goes to `tmp/` or caches, and no thumbnails are made. Photos are re-encoded
  to strip EXIF.
- CVV/CVC is never stored. Custom field labels are rejected both by core `is_forbidden_field_label` and by
  the store.
- Release builds contain only `LocalAuthenticator`. The test fakes (`FakeAuthenticator`, `FakePasteboard`,
  `RecordingReminders`) live in `apps/ios/DocWalletTests/TestSupport.swift`.

### UI tests

`DocWalletUITests` launches the app with the environment variable `DOCWALLET_DATA_SUFFIX` (an isolated data
directory) and the launch argument `-resetTestData`. The reset only takes effect when the suffix is also set.
Face ID, camera scan, the clipboard, notifications and the app switcher can't be automated. The iOS README has
a manual on-device checklist for them.
