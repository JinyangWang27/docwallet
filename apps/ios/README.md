# DocWallet for iOS

*Your boring important stuff organized.*

DocWallet is a private, local-first wallet for reference copies of passports, ID cards, residence permits,
visas, driving licences, bank and insurance cards and certificates, for you and your family.
It has no account, no backend, no analytics and no network use.

Document semantics (templates, validation, MRZ, expiry) come from the Rust core in [`core/`](../../core)
through UniFFI.

**Status:** version 1.0 has been on the [App Store](https://apps.apple.com/app/id6826170141) since 2026-12-11.
Read [docs/SECURITY.md](docs/SECURITY.md) before you trust it with real documents, especially the section on key
loss and backups.

## Features

- People (holders) and documents: create, edit, delete. Every document belongs to a person.
- Templates for 13 document types from the Rust core (including Other), plus custom fields. CVV/CVC is never stored.
- Scan with VisionKit, or import from Photos or Files (images, multi-page PDFs). Front/back and several attachments
  per document.
- On-device Vision OCR, then Rust suggestions (MRZ with check digits, IBAN, card number, card expiry).
  Every suggestion is shown for confirmation, and unverified values are flagged.
- The app unlocks with Face ID once when it opens and relocks after 5 minutes away (Settings → Auto-Lock: Immediately, 1, 5 or 15
  minutes). While unlocked, protected
  fields are shown; the eye in the toolbar hides them. Backup export always asks for Face ID again.
- Secure clipboard: local-only, expires after 60 s (configurable).
- AES-GCM encryption of protected values and attachments. The key is in the Keychain (this device only).
- Expiry status (Valid / Expiring soon / Expired / No expiry) from the core, plus local reminders. The
  default lead time depends on the document type (from the core, e.g. 180 days for a passport); it can be
  changed per type in Settings and per document.
- Trip Check: pick a travel date and see which documents will have expired, and which passports have less than
  six months left (rule from the core).
- Search, category/holder chips, status filter, sorting.
- Privacy cover in the app switcher. Revealed values are cleared when the app goes to the background.
- Password-encrypted backup export and restore.
- English and Simplified Chinese (String Catalog). Follows the iPhone's language, or the language chosen in Settings
  (applies the next time the app opens).

## Requirements

- macOS with Xcode 16 or later (developed with Xcode 27.1). The deployment target is iOS 17.0.
- Rust via rustup (stable). The build script adds the iOS targets.
- The Rust core at `core/` in this repository (this app lives at `apps/ios/`). To build against a core
  somewhere else, set `DOCWALLET_CORE_DIR`.

## Build and test

```sh
# 1. Build the Rust core into Packages/DocWalletCore (XCFramework + generated Swift; git-ignored).
#    Re-run whenever core/ changes. Pass --debug for a faster, larger build.
scripts/build-core.sh

# 2. Build and run the tests on a simulator. List simulators with: xcrun simctl list devices available
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # only if xcode-select points at the CLT
xcodebuild -project DocWallet.xcodeproj -scheme DocWallet \
  -destination 'platform=iOS Simulator,name=<simulator name>' test
```

`Packages/DocWalletCore/CORE_REVISION` records the last commit that touched `core/` when it was built
(with `-dirty` if `core/` had uncommitted changes).

To update the String Catalog after changing UI text: build for the simulator with
`-derivedDataPath build/DerivedData`, add translations in `scripts/gen_strings.py`, and run it.

### Xcode Cloud

`ci_scripts/ci_post_clone.sh` installs Rust and runs `scripts/build-core.sh`, because the core's framework and
Swift bindings are git-ignored. The core comes from `core/` in the same clone, so no token or pinned revision
is needed.
The script also writes `Config/Local.xcconfig` from Xcode Cloud's `CI_TEAM_ID`, because the signing team is not in the
project.

## Run on your iPhone

1. Run `scripts/build-core.sh`, then open `DocWallet.xcodeproj` in Xcode.
2. Set your signing team: copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your team ID
   in it (a free Apple ID works). The file is git-ignored, so the team stays out of the project file; choosing
   the team in *Signing & Capabilities* instead writes it into `project.pbxproj`, which should not be
   committed. If Xcode reports the identifier is taken, change the bundle identifier to something unique
   (e.g. `com.<you>.docwallet`).
3. Connect the iPhone, enable **Developer Mode** (Settings → Privacy & Security), and select it as the run
   destination.
4. Press **Run** (⌘R). With a free account, trust the developer profile on the phone first
   (Settings → General → VPN & Device Management). Free-account builds expire after 7 days. Your data stays
   as long as you reinstall the same bundle identifier and don't delete the app.

### Manual checklist on a device

These can't be automated on the simulator:

1. **Unlock:** relaunch with documents saved. Face ID appears at once; after it, open a passport and the
   *Passport number* shows. The eye in the toolbar masks it and shows it again.
2. **Cancel:** cancel Face ID on the lock screen. It stays locked, doesn't prompt again by itself, and
   *Unlock with Face ID* tries again.
3. **Fail or lockout:** fail Face ID until it locks out. The alert offers *Use Passcode*, which works only after you tap it.
4. **Relock:** with Auto-Lock at 5 minutes (the default), leave the app for under 5 minutes and come back: still unlocked.
   Leave for 5 minutes or more: locked. Set Auto-Lock to Immediately: any trip to the home screen locks it.
   Do this while adding a document with unsaved changes: after unlocking, the editor and its changes are still there.
5. **Copy:** tap copy on a protected field (no prompt while unlocked). The toast says "Copied · clears in 60 s". Paste in
   Notes and it's right. After 60 s, paste again and nothing is there. A Mac or iPad with the same Apple ID never receives it
   (no Universal Clipboard).
6. **Camera scan:** tap + → *Scan with Camera* → scan a passport's photo page. The type is worked out as
   Passport and the MRZ details fill in by themselves ("Filled … details from the scan"). Check each one against
   the page, correct anything wrong and save.
7. **App switcher:** with a value showing, swipe up to the app switcher. The DocWallet cover shows instead of the value.
   Try the same with the editor sheet open.
8. **Persistence:** force-quit and relaunch, then restart the phone. Documents and attachments are still there.
9. **Reminders:** set a document's expiry to ~31 days out with a 30-day reminder. Allow notifications and check the
   reminder (or check pending notifications from a debug session).
10. **Backup:** Settings → *Export Encrypted Backup* → save to Files. Delete one document, then *Restore from Backup* with the
   password. It comes back.

## Project layout

```
DocWallet/
  App/            entry point, root, privacy shield
  Core/           Swift conveniences over UniFFI types (no duplicated domain rules)
  Model/          SwiftData DocWalletSchema + migration plan
  Security/       Vault (CryptoKit/Keychain), LocalAuthenticator, SecureClipboard, PrivacySession
  Storage/        WalletStore (all persistence + the only route to protected plaintext), drafts, files
  Services/       backup format, reminders
  Features/       SwiftUI screens
  Preview/        DEBUG-only synthetic preview data
Packages/DocWalletCore/   local Swift package wrapping the Rust XCFramework
docs/             ARCHITECTURE.md, SECURITY.md
```

## Open work

Version 1.0 has been on the App Store since 2026-12-11. Still open:

- Hardware-backed key protection (Secure Enclave / `SecAccessControl`) and a decision on the policy, plus an independent
  security review.
- Scheduled or reminded backups, and field-level tests of restore on real devices.
- Running the iOS tests automatically in CI (`ios.yml` is manual-only until hosted runners have Xcode 27).
- Wider OCR heuristics (non-MRZ IDs, licences), MRV-A/B visa MRZ, an accessibility audit (VoiceOver, Dynamic
  Type at the largest sizes), and a review of the Chinese translation by a native speaker.
