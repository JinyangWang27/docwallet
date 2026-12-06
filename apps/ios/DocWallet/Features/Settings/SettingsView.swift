import DocWalletCore
import StoreKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.clipboardSecondsKey) private var clipboardSeconds = Int(SecureClipboard.defaultExpiry)
    @State private var showingExport = false
    @AppStorage(AppSettings.lastBackupKey) private var lastBackup = 0.0
    @State private var showingRestorePicker = false
    @State private var confirmErase = false
    @State private var eraseFailed = false
    @State private var language = AppLanguage.stored()
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system
    @AppStorage(AutoLock.key) private var autoLock = AutoLock.defaultChoice
    @State private var tipsReset = false
    @State private var noMailApp = false
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview

    private var changedSinceBackup: Int {
        guard lastBackup > 0 else { return 0 }
        return (try? store.documentsChanged(since: Date(timeIntervalSince1970: lastBackup))) ?? 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Language", selection: $language) {
                        ForEach(AppLanguage.allCases) { language in
                            if let name = language.nativeName {
                                Text(verbatim: name).tag(language)
                            } else {
                                Text("System").tag(language)
                            }
                        }
                    }
                    .accessibilityIdentifier("languagePicker")
                    .onChange(of: language) { AppLanguage.store(language) }
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("appearancePicker")
                } footer: {
                    if language != AppLanguage.atLaunch {
                        Text("Close DocWallet in the app switcher and open it again to switch the language.")
                            .foregroundStyle(.orange)
                    } else {
                        Text("System uses your iPhone's language.")
                    }
                }

                Section {
                    ForEach(DocumentType.all.filter { AppSettings.suggestedReminderDays(for: $0) != nil }) {
                        TypeReminderRow(type: $0)
                    }
                } header: {
                    Text("Expiry reminders")
                } footer: {
                    Text("Used for new documents of each type. You can change it for each document.")
                }

                Section {
                    Picker("Clear clipboard after", selection: $clipboardSeconds) {
                        ForEach(AppSettings.clipboardChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                    }
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Copied values stay on this device (no Universal Clipboard) and are cleared after this time. Clearing can't take back a value another app has already read or pasted.")
                }

                Section {
                    Picker("Auto-Lock", selection: $autoLock) {
                        ForEach(AutoLock.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("autoLockPicker")
                } header: {
                    Text("Security")
                } footer: {
                    if autoLock == .immediately {
                        Text("DocWallet locks as soon as you leave it.")
                    } else {
                        Text("DocWallet locks when you've been away for this long. Protected details are hidden whenever you leave, even before it locks.")
                    }
                }

                Section {
                    Label("\(Biometry.name) unlocks DocWallet when you open it. After that, protected details are shown until you hide them with the eye.", systemImage: Biometry.symbol)
                    Label("Exporting a backup always asks for \(Biometry.name) again.", systemImage: "externaldrive.badge.checkmark")
                    Label("If \(Biometry.name) is unavailable or locked, you can choose to use your device passcode instead.", systemImage: "key")
                    Label("Only the system keyboards can be used in DocWallet, so a third-party keyboard never sees what you type here.", systemImage: "keyboard")
                    Label("Details and attachments are encrypted on this device with a key that never leaves it.", systemImage: "lock.shield")
                }
                .font(.subheadline)

                Section {
                    LabeledContent("Last backup") {
                        if lastBackup > 0 {
                            Text(Date(timeIntervalSince1970: lastBackup).formatted(date: .abbreviated, time: .omitted))
                        } else {
                            Text("Never")
                        }
                    }
                    if changedSinceBackup > 0 {
                        Label("\(changedSinceBackup) documents changed since then", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                    Button { showingExport = true } label: { Label("Export Encrypted Backup", systemImage: "square.and.arrow.up") }
                    Button { showingRestorePicker = true } label: { Label("Restore from Backup", systemImage: "square.and.arrow.down") }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("DocWallet isn't included in iCloud or device backups. Export an encrypted backup regularly and keep the password safe — without it the backup can't be opened.")
                }

                helpAndAbout

                Section {
                    Button("Erase All Data", role: .destructive) { confirmErase = true }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showingExport) { BackupExportView() }
            .backupRestore(isPresented: $showingRestorePicker)
            .confirmationDialog("Erase all DocWallet data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase Everything", role: .destructive) {
                    do {
                        try store.eraseEverything()
                        dismiss()
                    } catch {
                        eraseFailed = true
                    }
                }
            } message: {
                Text("All people, documents and attachments will be permanently deleted from this device.")
            }
            .alert("Couldn't Erase Everything", isPresented: $eraseFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Some data may still be on this device. Restart DocWallet and try again.")
            }
            .alert("Tips Will Show Again", isPresented: $tipsReset) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Tips you've dismissed appear again where they first showed.")
            }
            .alert("No Mail App", isPresented: $noMailApp) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Write to \(AppLinks.contactAddress) from any email app.")
            }
        }
    }

    /// Help, links to the website (opened in Safari; DocWallet itself sends nothing), tips and the version.
    private var helpAndAbout: some View {
        Section {
            Button {
                openURL(AppLinks.feedbackMail()) { accepted in if !accepted { noMailApp = true } }
            } label: {
                SettingsLinkLabel(title: "Help & Feedback", systemImage: "envelope") {
                    Text(verbatim: AppLinks.contactAddress)
                }
            }
            .accessibilityIdentifier("helpFeedback")
            Link(destination: AppLinks.support) {
                SettingsLinkLabel(title: "Support Website", systemImage: "questionmark.circle")
            }
            .accessibilityIdentifier("supportWebsite")
            Link(destination: AppLinks.privacyPolicy) {
                SettingsLinkLabel(title: "Privacy Policy", systemImage: "hand.raised")
            }
            .accessibilityIdentifier("privacyPolicy")
            if AppLinks.isOnAppStore {
                Button {
                    requestReview()
                } label: {
                    SettingsLinkLabel(title: "Rate DocWallet", systemImage: "star", external: false)
                }
                .accessibilityIdentifier("rateApp")
                ShareLink(item: AppLinks.appStore) {
                    SettingsLinkLabel(title: "Share DocWallet", systemImage: "square.and.arrow.up", external: false)
                }
                .accessibilityIdentifier("shareApp")
            }
            Button {
                AppSettings.resetTips()
                tipsReset = true
            } label: {
                SettingsLinkLabel(title: "Show Tips Again", systemImage: "lightbulb", external: false)
            }
            .accessibilityIdentifier("resetTips")
            LabeledContent("Version", value: AppLinks.version)
                .accessibilityIdentifier("appVersion")
            LabeledContent("Core", value: coreVersion())
        } header: {
            Text("Help & About")
        } footer: {
            Text("Documents in DocWallet are reference copies, not official digital identities.")
        }
    }
}

/// A Settings row that hands off to another app or acts: an icon, a title in the primary colour, an optional
/// detail line, and an arrow for rows that leave DocWallet.
private struct SettingsLinkLabel<Detail: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    var external = true
    @ViewBuilder var detail: Detail

    var body: some View {
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    detail.font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: systemImage)
            }
            Spacer()
            if external {
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

extension SettingsLinkLabel where Detail == EmptyView {
    init(title: LocalizedStringKey, systemImage: String, external: Bool = true) {
        self.init(title: title, systemImage: systemImage, external: external) { EmptyView() }
    }
}

struct RestoreFile: Identifiable {
    let id = UUID()
    let data: Data
}

extension View {
    /// The restore flow: a file picker, then the password sheet. Used from Settings and from the first screen,
    /// so a new phone can start from a backup instead of an empty wallet.
    func backupRestore(isPresented: Binding<Bool>) -> some View {
        modifier(BackupRestoreFlow(isPresented: isPresented))
    }
}

private struct BackupRestoreFlow: ViewModifier {
    @Binding var isPresented: Bool
    @State private var file: RestoreFile?
    @State private var unreadable = false

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    file = RestoreFile(data: data)
                } else {
                    unreadable = true
                }
            }
            .sheet(item: $file) { BackupRestoreView(file: $0) }
            .alert("The backup file couldn't be read.", isPresented: $unreadable) { Button("OK", role: .cancel) {} }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct BackupExportView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var exported: BackupDocument?
    @State private var backup: WalletStore.BackupExport?
    @State private var missingAttachments = 0
    @State private var handler = ProtectedActionHandler()
    @State private var finished = false

    private var valid: Bool { password.count >= BackupFile.minimumPasswordLength && password == confirmation }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password).textContentType(.newPassword)
                    SecureField("Repeat password", text: $confirmation).textContentType(.newPassword)
                } footer: {
                    Text("At least \(BackupFile.minimumPasswordLength) characters. The backup is encrypted with this password (PBKDF2-SHA256 + AES-GCM). If you forget it, the backup can't be restored.")
                }
                Section {
                    Button(action: export) {
                        HStack {
                            Text("Create Backup")
                            if working { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!valid || working)
                }
            }
            .navigationTitle("Encrypted Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .protectedActionAlerts(handler)
            .fileExporter(
                isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } }),
                document: exported, contentType: .data,
                defaultFilename: "DocWallet-\(ISODay.today).dwbackup"
            ) { result in
                guard case .success = result else { return }
                if let backup { store.recordBackupSaved(backup) }
                finished = true
            }
            .alert("Backup Saved", isPresented: $finished) {
                Button("OK") { dismiss() }
            } message: {
                if missingAttachments > 0 {
                    Text("\(missingAttachments) attachments have a missing file and couldn't be included.")
                }
            }
        }
    }

    private func export() {
        working = true
        let password = password
        Task {
            await handler.run { method in
                let backup = try await store.exportBackup(password: password, method: method)
                missingAttachments = backup.missingAttachments
                self.backup = backup
                exported = BackupDocument(data: backup.data)
            }
            working = false
        }
    }
}

struct BackupRestoreView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let file: RestoreFile
    @State private var password = ""
    @State private var message: String?
    @State private var restored = false
    @State private var working = false
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Backup password", text: $password)
                } footer: {
                    Text("People and documents from the backup are added. Anything already in DocWallet is kept as it is.")
                }
                Button {
                    restore()
                } label: {
                    HStack {
                        Text("Restore")
                        if working { Spacer(); ProgressView() }
                    }
                }
                .disabled(password.isEmpty || working)
            }
            .navigationTitle("Restore Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
            }
            // A restore in progress finishes or fails here; it is never left running behind a closed sheet.
            .interactiveDismissDisabled(working)
            .onDisappear { task?.cancel() }
            .alert("Restore", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) { if restored { dismiss() } }
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func restore() {
        working = true
        task = Task {
            do {
                let (holders, documents) = try await store.importBackup(file.data, password: password)
                restored = true
                message = String(localized: "Restored \(holders) people and \(documents) documents.")
            } catch BackupError.wrongPasswordOrCorrupted {
                message = String(localized: "Wrong password, or the backup is damaged.")
            } catch is CancellationError {
                return
            } catch BackupError.notABackup, BackupError.unsupportedVersion {
                message = String(localized: "This file isn't a DocWallet backup this version can read.")
            } catch {
                message = String(localized: "The backup couldn't be fully restored. Data already in DocWallet wasn't changed.")
            }
            working = false
        }
    }
}

/// Default reminder for new documents of one type, stored per type and starting at the core's suggestion.
private struct TypeReminderRow: View {
    let type: DocumentType
    private let suggested: Int
    @AppStorage private var days: Int

    init(type: DocumentType) {
        self.type = type
        suggested = AppSettings.suggestedReminderDays(for: type) ?? 30
        _days = AppStorage(wrappedValue: suggested, AppSettings.reminderDaysKey(for: type))
    }

    var body: some View {
        ReminderDaysPicker(
            title: Text(type.localizedName),
            days: Binding(get: { days }, set: { if let new = $0 { days = new } }),
            allowsOff: false
        ) { value in
            value == suggested ? Text("\(value) days before (suggested)") : Text("\(value) days before")
        }
        .accessibilityIdentifier("reminder.\(type.rawValue)")
    }
}
