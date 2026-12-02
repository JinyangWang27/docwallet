# Dismissible backup banner, per-type reminders, simpler add-document screen

Date: 2026-12-02. Size: two small changes and one medium one. Touches `docwallet-core` and `docwallet-ios`.

## Why

Feedback from a tester:

- She couldn't close the yellow backup banner on the home screen.
- One 30-day default doesn't fit every document type. A passport needs months of notice, and a bank card doesn't.
- After she picked a document type, the add-document screen showed "too much info".

## Goals and non-goals

- Goal: you can close the banner, and it comes back only when there's a new reason to show it.
- Goal: each document type gets a sensible default reminder, and you can change it in Settings.
- Goal: a new passport opens with about 7 rows instead of about 20, and nothing is removed.
- Non-goal: changing the data model, scanning or validation.
- Anti-goal: hiding a field that already holds a value. That includes values filled in from a scan, because the
  user has to check those.

## 1. Backup banner

- Add a close button (✕) to the "Back Up Your Wallet" row in `WalletView`.
- When it's tapped, save the time in `@AppStorage` (a new key, `backupBannerDismissedAt`).
- `backupHint` returns nil for 14 days after that time. After 14 days the normal rule applies again (no backup and
  3 or more documents, or changes since a backup more than 14 days old).
- A successful backup clears the saved time.
- My call: 14 days matches the existing reminder interval.

## 1b. Collapsible home sections

- On the home screen, "Recently added" repeats documents that also appear in their category sections, so the list
  looks like it has duplicates.
- Make "Recently added" and each category section collapsible: tap the header to show or hide it, with a chevron.
  Use `Section(isExpanded:)` (iOS 17).
- "Recently added" starts collapsed. Category sections start expanded. "Needs attention" and the backup banner are
  not collapsible, because they exist to be seen.
- Store each section's state in `@AppStorage` (one key per section), so it stays the same between launches.
- My call: the state is remembered between launches. Otherwise a section you closed would open again every time.

## 2. Reminder days by document type

- Core: add `DocumentType::suggested_reminder_days() -> Option<u32>`. It returns `None` for types without an expiry
  date.

  | Type | Days |
  |---|---|
  | Passport | 180 |
  | National ID, Residence permit, Visa | 90 |
  | Driving licence | 60 |
  | Bank card, Insurance card, Other | 30 |
  | Birth and Marriage certificates | none |

  Add it to the FFI export.
- iOS: store one setting per type (`reminderDays.<rawValue>`). It falls back to the core suggestion.
  - `AppSettings.defaultReminderDays(for:)` replaces the single global value.
  - `DocumentDraft.init` and `WalletDocument.expiryStatus` (its fallback window) use the per-type value.
- Settings → Expiry reminders: one `ReminderDaysPicker` row for each type that has an expiry date. It shows that
  type's value, with the suggested value labelled "(suggested)". The footer stays the same.
- `AppSettings.reminderChoices` becomes `[7, 14, 30, 60, 90, 180]`.
- Documents you already have keep their stored `reminderDays`.
- My call: the old global `defaultReminderDays` setting is no longer used. We have few users, and the new
  suggestions are better defaults.

## 3. Add/edit document screen (approach A: trim the single screen)

- Core: add `primary: bool` to `FieldDefinition`, and mirror it in `docwallet-ffi`. Primary fields:

  | Type | Primary fields |
  |---|---|
  | Passport, National ID, Residence permit, Driving licence | surname, given names, document number, expiry |
  | Visa | visa type, issuing country, document number, valid until |
  | Bank card | bank, card number, expiry (MM/YY) |
  | Insurance card | insurer, member number, expiry |
  | Birth certificate | full name, date of birth, certificate number |
  | Marriage certificate | both spouses, date of marriage |
  | Other | all fields |

  Add a test: every template has at least one primary field.
- Editor layout:
  - Top section: title (already prefilled with the type name) and holder.
  - The three capture buttons become one "Add Scan or File" menu: Camera (when supported), Photos, Files. The
    attachment list, autofill status and "Suggest Details from Scan" stay as they are.
  - Details shows primary fields, plus any other field that has a value.
  - A collapsed "More details (N)" `DisclosureGroup` holds the remaining empty template fields, custom fields and
    the reminder picker.
  - When a field fills in, it moves up, either from autofill or on editing. Membership is worked out once when
    the screen opens and again after each scan or autofill, so fields don't jump while you type.
- Lock icons: protected fields always show the lock. An unprotected field shows the open lock only once it has a
  value. (A context menu would clash with the text field's own long-press menu.)
- Custom fields stay in Details because they're the user's own. "Add Field" and the reminder go under "More details".
- Editing an existing document uses the same rules, so filled fields always show.

## Approaches considered for the editor

- **A: trim the single screen (chosen).** It removes the most clutter for the least change and helps editing too.
- B: ask "Scan, Photo, File or Type" first, then show the trimmed form. It adds a step for everyone.
- C: a wizard with one page per group of fields. It turns a short task into many pages.

## Left to the builder

- Exact wording of the new strings (English and zh-Hans, through `scripts/gen_strings.py`).
- Update the UI tests that tap fields which are now inside "More details". Add a test that the banner can be
  closed.
- Which PRs to open: probably one core PR and one iOS PR, with the iOS one built against the new core.
