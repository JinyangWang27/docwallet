# DocWallet

*Your boring important stuff, organized.*

[![Download on the App Store](https://img.shields.io/badge/App_Store-Download-0D96F6?logo=apple&logoColor=white)](https://apps.apple.com/app/id6826170141)
[![core CI](https://github.com/JinyangWang27/docwallet/actions/workflows/core.yml/badge.svg)](https://github.com/JinyangWang27/docwallet/actions/workflows/core.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)
![Platform: iOS 17+](https://img.shields.io/badge/platform-iOS%2017%2B-lightgrey.svg)
[![Liberapay](https://img.shields.io/liberapay/receives/JinyangWang27.svg?logo=liberapay)](https://liberapay.com/JinyangWang27)

DocWallet is a free, private iPhone wallet for reference copies of your family's documents: passports, ID cards,
residence permits, visas, driving licences, bank and insurance cards and certificates. Everything stays on your
phone, encrypted. There's no account, no backend, no analytics and no network use.

[Website](https://jinyangwang27.github.io/docwallet/) · [中文](https://jinyangwang27.github.io/docwallet/zh/) ·
[Privacy policy](https://jinyangwang27.github.io/docwallet/privacy.html) ·
[Support](https://jinyangwang27.github.io/docwallet/support.html)

<p align="center">
  <img src="docs/screenshots/wallet.png" width="200" alt="The wallet, with a passport that expires in 24 days at the top">
  <img src="docs/screenshots/scan.png" width="200" alt="Reviewing a scanned passport page before reading it">
  <img src="docs/screenshots/suggestions.png" width="200" alt="Details filled in from the scan, each marked for checking">
  <img src="docs/screenshots/passport.png" width="200" alt="A passport's validity, reminder and protected details">
</p>
<p align="center"><sub>Screenshots use made-up sample data.</sub></p>

## Get it

DocWallet is on the [App Store](https://apps.apple.com/app/id6826170141) for iPhone (iOS 17 or later), listed as
**DocSafeWallet**. It's free, with no ads, in-app purchases or sign-up.

Before you trust it with real documents, read the [security design](apps/ios/docs/SECURITY.md), especially
the part about key loss: the encryption key never leaves your phone, so the app's own encrypted backup is the
only way to move your wallet to a new one.

## Features

- **Documents for the whole family.** Add people, then their documents. 12 built-in document types (passport, ID
  card, residence permit, visa, driving licence, bank and insurance cards, birth and marriage certificates,
  degree, police clearance, professional licence), plus Other and custom fields.
- **Scan or import.** Scan with the camera, or import photos and multi-page PDFs. Keep front, back and extra pages
  together.
- **On-device text recognition.** DocWallet reads passport MRZ codes (with check digits), IBANs, card numbers and
  expiry dates and suggests them for you to confirm. Nothing leaves the phone.
- **Expiry reminders.** See what's valid, expiring soon or expired, and get a local reminder well before it
  happens: 6 months ahead for passports, 3 months for IDs, permits and visas, adjustable per document.
- **Trip Check.** Pick a travel date and see which documents will have expired, and which passports will have
  less than six months left.
- **Search and filters** by category, person and status.
- **Encrypted backup.** Export a password-protected backup and restore it on the same or a new phone.
- **English and Simplified Chinese.**

## Privacy and security

These are design rules, and you can check each one in the code and in [SECURITY.md](apps/ios/docs/SECURITY.md):

- **No network.** The app has no networking code. Links to the website or a feedback email are handed to Safari
  and Mail, with nothing from your wallet in them.
- **Encrypted at rest.** Sensitive values and all attachments use AES-256-GCM. The key lives in the Keychain on
  this device only, and is never in iCloud or device backups.
- **Locked by default.** Face ID unlocks the app when it opens, and it locks again after you've been away
  (5 minutes by default, configurable).
- **Nothing left lying around.** A privacy cover hides the app in the app switcher, copied values expire from
  the clipboard after 60 seconds (adjustable) and never reach your other devices, photos are stripped of location data, and
  third-party keyboards are blocked.
- **No card security codes.** CVV/CVC is never stored.

Found a vulnerability? See [SECURITY.md](SECURITY.md).

## Support the project

DocWallet is free, with no ads and no paid tiers. If it's useful to you, you can support its development on
[Ko-fi](https://ko-fi.com/jinyangwang27), [Liberapay](https://liberapay.com/JinyangWang27) or
[PayPal](https://paypal.me/JinyangWangUAE).

## Development

DocWallet is a monorepo. The document rules (templates, field sensitivity, validation, ICAO 9303 MRZ, IBAN/Luhn,
expiry, versioned DTOs) live in a platform-independent Rust core. Each app reaches the core through UniFFI
bindings and owns its UI, storage, encryption and platform integration.

| Path | What | Docs |
|------|------|------|
| [`core/`](core) | Rust workspace: `docwallet-core` (pure domain crate) and `docwallet-ffi` (UniFFI adapter) | [core/README.md](core/README.md) |
| [`apps/ios/`](apps/ios) | SwiftUI app (iOS 17+) | [apps/ios/README.md](apps/ios/README.md), [architecture](apps/ios/docs/ARCHITECTURE.md), [security](apps/ios/docs/SECURITY.md) |
| [`docs/`](docs) | Website (GitHub Pages), in English and Chinese | |

Other apps that reuse the core (for example Android or web) would go under `apps/`.

### Build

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

### CI

GitHub Actions in [`.github/workflows/`](.github/workflows): `core.yml` (fmt, clippy, tests) runs on every pull
request and on pushes to `main` that change `core/`. `ios.yml` builds the core and runs the iOS unit tests; it is
manual-only until GitHub's macOS runners have Xcode 27, which the app needs.

## Licence

MIT. See [LICENSE](LICENSE).
