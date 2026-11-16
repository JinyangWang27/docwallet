# DocWallet v0.1: security design and threat model

## What is protected and how

| Data | At rest | Who can read it |
|------|---------|-----------------|
| Protected field values (passport/ID/card numbers, MRZ, date of birth, address, IBAN by default, custom fields by default) | AES-256-GCM in `DocumentField.sealedValue`. The field's UUID is bound as associated data. | Released only after an authentication for that action |
| Attachments (images, PDFs) | AES-256-GCM files in `Attachments/<uuid>.dwenc`, bound to the attachment UUID | Released only after an authentication for that action |
| Index metadata (title, type, holder name, issue/expiry date, reminder, unprotected field values) | SwiftData SQLite store | The app while the device is unlocked |

- **Key:** one random 256-bit key from CryptoKit. It's stored in the Keychain with
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = false`, so it is never in
  iCloud Keychain or device backups.
- **Files:** the whole data directory (`Application Support/DocWallet`) uses `NSFileProtectionComplete` and is
  excluded from iCloud/iTunes backup. Attachment files are also written with `.completeFileProtection`.
- **Imports:** handled in memory. Photos are re-encoded to JPEG, which strips EXIF/GPS. Nothing is written to `tmp/`
  or caches, there are no thumbnails, and previews decrypt into memory only.
- **Search** covers title, type and holder name only. Protected values are never indexed.
- **Logging:** no `print`/`os_log` of values anywhere. Error messages never include values.
- **CVV/CVC:** not in any template. Custom fields whose label looks like a card security code are rejected, by both
  the core rule `is_forbidden_field_label` and the store.

## Authentication policy

- **Every** reveal, copy, attachment view, edit of a document with protected values, and backup export
  creates a fresh `LAContext` and evaluates `.deviceOwnerAuthenticationWithBiometrics`.
  Nothing is reused between actions.
- The implicit "Enter Passcode" fallback button is hidden. If biometrics are **unavailable, not
  enrolled or locked out**, the alert offers an explicit **Use Passcode** button. That retries the same single
  action with `.deviceOwnerAuthentication`. A cancelled or failed Face ID never falls back silently.
- Copy never displays the value. Unprotected values (e.g. surname) copy without authentication.
- The test-only `FakeAuthenticator` lives in the unit test target. `PreviewAuthenticator` (DEBUG previews)
  always refuses. Release builds contain only `LocalAuthenticator`.

## Clipboard

`UIPasteboard.setItems(_:options:)` with `.localOnly: true` (no Universal Clipboard) and `.expirationDate`.
The default is 60 s, and you can pick 30/60/120/300 s in Settings. **Limitation:** expiry can't recall a value that
another app has already read or pasted. The app says so in the document footer and in Settings.

## App lifecycle

- When the scene leaves `.active`, a separate `UIWindow` at `.alert + 1` covers all content, sheets
  included, for the app-switcher snapshot. It is skipped while the system Face ID prompt is up.
- On `.background`: every revealed value is cleared and the attachment viewer closes.
- Revealed values also hide automatically after 30 s, and when you leave the document.
- Saving an edit hides every value of that document that was revealed before it.
- On iPad each window has its own privacy cover.

## Keyboards

Third-party keyboards are refused app-wide (`application(_:shouldAllowExtensionPointIdentifier:)` returns
`false` for `.keyboard`), so a keyboard extension with full access never sees document numbers typed here.
Autocorrection is off for every field.

## Threat model

**In scope:**
- Someone holding your **unlocked** phone who opens DocWallet: protected values and attachments need
  Face ID (or, by your explicit choice, the passcode) for each action.
- Shoulder-surfing or screenshots via the app switcher: values are masked and the privacy cover is shown.
- Lost or stolen **locked** device: Data Protection (complete) plus Keychain *WhenUnlocked*.
- Device and iCloud backups: DocWallet data is excluded, and the key is `ThisDeviceOnly`.
- Clipboard leaking to other devices: blocked with `localOnly`. Lingering clipboard values are limited by expiry.

**Out of scope / limitations (v0.1):**
- The biometric gate is **enforced by the app**: the Keychain item has no `SecAccessControl` biometric
  flag. An attacker with code execution in the app process (jailbreak, malicious debugger) can read
  the key while the device is unlocked. A future hardening is a Secure-Enclave key with `.userPresence` ACL.
  We avoided `.biometryCurrentSet` deliberately, because re-enrolling Face ID would destroy all data.
- Index metadata (titles, holder names, dates, unprotected fields) is readable by anyone who can
  run code as the app on an unlocked device.
- While the **editor** is open after authentication, decrypted values sit in memory until it closes.
  Backgrounding covers the UI but doesn't close the editor, so unsaved edits aren't lost.
- Compromised OS and screen recording by the user are out of scope.

## Key loss, migration and recovery

- The key **never leaves the device**. A new phone, a restore from backup, "Erase All Content", or a
  Keychain reset means the old encrypted data **can't be decrypted**. Because the data directory is also excluded from
  backup, a restored device usually just starts empty.
- If encrypted data exists but the key is gone (a `vault.marker` file exists), DocWallet **doesn't** create a new
  key or delete anything. It shows "Encryption Key Unavailable". Erasing is a separate, explicit, confirmed action.
- **Encrypted backup** (Settings → Backup) is the only way to recover or migrate. The format:
  `"DWBK" | v1 | PBKDF2 iterations | salt(16) | AES-256-GCM(payload)`. The key is
  PBKDF2-HMAC-SHA256 (CommonCrypto, 600 000 iterations, NFC-normalized password), and the header is authenticated.
  The payload is the core's versioned `WalletDto` JSON plus attachment bytes. Restore only adds records and never
  overwrites existing ones. It is offered on the first screen too, so a new phone can start from a backup.
  An export says how many attachments it had to leave out because their file is missing, and Settings shows
  the date of the last backup and how many documents changed since. A forgotten backup password can't be recovered.

**Status:** this is a **personal beta**. Backups are manual. Until you've exported one and checked a restore,
treat the data on the phone as a single copy.
