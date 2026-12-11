# DocWallet for iOS: security design and threat model

## What is protected and how

| Data | At rest | Who can read it |
|------|---------|-----------------|
| Protected field values (passport/ID/card numbers, MRZ, date of birth, address, IBAN by default, custom fields by default) | AES-256-GCM in `DocumentField.sealedValue`. The field's UUID is bound as associated data. | Released only while the app is unlocked (one authentication per session), or after an authentication for that action while locked |
| Attachments (images, PDFs) | AES-256-GCM files in `Attachments/<uuid>.dwenc`, bound to the attachment UUID | Released only while the app is unlocked (one authentication per session), or after an authentication for that action while locked |
| Index metadata (title, type, holder name, issue/expiry date, reminder, unprotected field values) | SwiftData SQLite store | The app while the device is unlocked |

- **Key:** one random 256-bit key from CryptoKit. It's stored in the Keychain with
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = false`, so it is never in
  iCloud Keychain or device backups.
- **Files:** the whole data directory (`Application Support/DocWallet`) uses `NSFileProtectionComplete` and is
  excluded from iCloud/iTunes backup. The SwiftData store's SQLite files (`Wallet.store`, `-wal`, `-shm`) get
  `NSFileProtectionComplete` explicitly on every launch, because Core Data would otherwise give them
  `CompleteUntilFirstUserAuthentication`. Attachment files are also written with `.completeFileProtection`.
- **Imports:** handled in memory. Photos are re-encoded to JPEG, which strips EXIF/GPS. Nothing is written to `tmp/`
  or caches, there are no thumbnails, and previews decrypt into memory only. The import review (edge detection,
  perspective correction, rotation, page choice) works on in-memory images; its page strip is drawn from them and
  never saved, and Core Image runs without caching intermediates.
- **Search** covers title, type and holder name only. Protected values are never indexed.
- **Logging:** no `print`/`os_log` of values anywhere. Error messages never include values.
- **CVV/CVC:** not in any template. Custom fields whose label looks like a card security code are rejected, by both
  the core rule `is_forbidden_field_label` and the store.

## Authentication policy

- **App unlock:** every launch starts locked. A wallet with documents shows only the lock screen until one
  authentication (`WalletStore.unlock`, a fresh `LAContext` evaluating `.deviceOwnerAuthenticationWithBiometrics`)
  succeeds. While unlocked, protected values are shown by default and reveal, copy, attachment view and editing
  need no further prompt. An empty wallet (no people yet) has nothing to protect and opens unlocked, also on return after a relock.
- **Relock:** leaving the app for the auto-lock delay or more locks it again on return. The delay is chosen in
  Settings → Auto-Lock (`AutoLock`: Immediately, 1, 5 or 15 minutes; default 5, stored in `UserDefaults`) and read
  on every trip, so a change applies at once. "Immediately" locks as the app enters the background, before the
  app switcher snapshot. The decision is `PrivacySession.shouldRelock`. Time away is measured on a monotonic clock that keeps counting while the device sleeps (`ContinuousClock`), not the wall clock, so setting the device's time back does not keep the session; a negative time away relocks. Shorter trips keep the session, but revealed plaintext is still dropped in the background and decrypted again.
- **Eye toggle:** the eye in a document's toolbar masks protected values (and drops their plaintext) until it
  is tapped again. Each unlock starts with values shown.
- **Backup export** always creates a fresh `LAContext`, even while unlocked, because it releases everything.
- While locked, any protected API still authenticates per action (defence in depth; the UI is not reachable).
- The implicit "Enter Passcode" fallback button is hidden. If biometrics are **unavailable, not
  enrolled or locked out**, the alert offers an explicit **Use Passcode** button. That retries the same
  action (unlock or export) with `.deviceOwnerAuthentication`. A cancelled or failed Face ID never falls back
  silently.
- Copy works without displaying the value, so it also works while values are masked.
- The test-only `FakeAuthenticator` lives in the unit test target. `PreviewAuthenticator` (DEBUG previews)
  always refuses. Release builds contain only `LocalAuthenticator`.

## Clipboard

`UIPasteboard.setItems(_:options:)` with `.localOnly: true` (no Universal Clipboard) and `.expirationDate`.
The default is 60 s, and you can pick 30/60/120/300 s in Settings. **Limitation:** expiry can't recall a value that
another app has already read or pasted. The app says so in the document footer and in Settings.

## App lifecycle

- When the scene leaves `.active`, a separate `UIWindow` at `.alert + 1` covers all content, sheets
  included, for the app-switcher snapshot. It is skipped while the system Face ID prompt is up.
- On `.background`: every revealed value is cleared and the attachment viewer closes. On return within
  the auto-lock delay they are decrypted again; after it, the lock screen appears.
- Revealed values are also dropped when you leave the document or hide them with the eye.
- Saving an edit hides every value of that document that was revealed before it.
- On iPad each window has its own privacy cover.

## Keyboards

Third-party keyboards are refused app-wide (`application(_:shouldAllowExtensionPointIdentifier:)` returns
`false` for `.keyboard`), so a keyboard extension with full access never sees document numbers typed here.
Autocorrection is off for every field.

## Network and links out of the app

DocWallet has no networking code. Settings → Help & About only hands addresses to the system (`openURL`, `Link`,
`ShareLink`, the StoreKit review request): the support and privacy pages open in Safari, Help & Feedback opens a
`mailto:` draft in the user's mail app, and Rate/Share use the system review prompt and share sheet. The feedback draft holds only a fixed
subject, the app version and build, and the iOS version; nothing from the wallet is ever added to it.

## Threat model

**In scope:**
- Someone holding your **unlocked** phone who opens DocWallet: the app is locked until Face ID (or, by
  your explicit choice, the passcode). It relocks after the auto-lock delay (default 5 minutes). **Trade-off:** someone handed the
  phone while DocWallet is unlocked and open can see protected values; the eye toggle masks them first.
- Shoulder-surfing or screenshots via the app switcher: values are masked and the privacy cover is shown.
- Lost or stolen **locked** device: Data Protection (complete) plus Keychain *WhenUnlocked*.
- Device and iCloud backups: DocWallet data is excluded, and the key is `ThisDeviceOnly`.
- Clipboard leaking to other devices: blocked with `localOnly`. Lingering clipboard values are limited by expiry.

**Out of scope / limitations:**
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
  An export leaves out an attachment whose file is missing or damaged, or a detail whose encrypted value is damaged, and says how many (never which values), so one bad item can't block the backup. Settings shows
  the date of the last backup and how many documents changed since. A forgotten backup password can't be recovered.

**Backups are manual.** Until you've exported one and checked a restore, treat the data on the phone as a
single copy.
