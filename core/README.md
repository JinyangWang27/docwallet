# DocWallet core

Platform-independent document semantics for [DocWallet](../README.md):
"Your boring important stuff organized."

| Crate | Purpose |
|-------|---------|
| `crates/docwallet-core` | Pure Rust. Only depends on `serde`. No I/O, async, networking or platform code. |
| `crates/docwallet-ffi` | Thin [UniFFI](https://mozilla.github.io/uniffi-rs/) adapter. Exports core types with `uniffi::remote`, so the core crate doesn't need to know about FFI. |

## What the core does

- **Document types and templates**: passport, national ID, residence permit, visa, driving licence,
  bank card, insurance card, birth/marriage certificate, degree/diploma, police clearance certificate,
  professional licence, other. Each field has a kind and a sensitivity
  (`Public`, `Sensitive`, `HighlySensitive`). Non-public fields are protected by default, and highly
  sensitive ones must always be protected.
- **Normalization and validation**: dates, `MM/YY`, country codes, document numbers, card numbers (Luhn),
  IBAN (ISO 13616 mod-97), BIC, sex. `is_forbidden_field_label` rejects CVV/CVC-style custom fields.
- **ICAO 9303 MRZ**: TD1, TD2 and TD3, with every check digit, OCR digit repair in numeric positions,
  and detection inside noisy OCR text.
- **OCR field suggestions**: MRZ, IBAN, card number, card expiry. `verified` is true only when a checksum
  confirms the value.
- **Expiry**: `NoExpiry` / `Valid` / `ExpiringSoon` / `Expired`, plus reminder dates. A document is
  valid through its expiry day.
- **Versioned DTOs** (`model::WalletDto`, `SCHEMA_VERSION = 1`) with a serde JSON round trip, for
  backups and future clients.

Dates are a small built-in `Date` type, serialized as `YYYY-MM-DD`. It crosses the FFI as `IsoDate`
(a `String` in Swift).

## Develop

```sh
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

## Build for Apple platforms

Needs Xcode. If `xcode-select` points at the Command Line Tools, the script uses
`/Applications/Xcode.app` automatically. It installs the required rustup targets itself.

```sh
scripts/build-xcframework.sh [--out DIR] [--debug]
```

This produces `DocWalletCoreFFI.xcframework` (static library; `ios-arm64` plus a fat
`ios-arm64_x86_64-simulator` slice) and `docwallet_core.swift` (UniFFI bindings). By default they go in
`build/apple/`, which is git-ignored.

During development the iOS app consumes these through a **local** Swift package. Run
`apps/ios/scripts/build-core.sh`, which calls this script and copies the output into
`apps/ios/Packages/DocWalletCore/`. Nothing has to be published.

### Versioned releases (future)

1. Tag `core-vX.Y.Z` in this repo.
2. Run `scripts/build-xcframework.sh`, then
   `cd build/apple && zip -ry DocWalletCoreFFI.xcframework.zip DocWalletCoreFFI.xcframework`.
3. `swift package compute-checksum DocWalletCoreFFI.xcframework.zip`, then attach the zip to the
   GitHub release.
4. In a distribution `Package.swift`, replace the local `.binaryTarget(path:)` with
   `.binaryTarget(name: "DocWalletCoreFFI", url: "<release asset URL>", checksum: "<checksum>")` and
   ship `docwallet_core.swift` as the Swift target's source.

Generated binaries stay out of Git.

## Licence

MIT. See [LICENSE](LICENSE) (the same text as the repository's root [LICENSE](../LICENSE)).
