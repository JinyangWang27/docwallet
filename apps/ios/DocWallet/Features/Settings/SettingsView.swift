import DocWalletCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.reminderDaysKey) private var reminderDays = 30
    @AppStorage(AppSettings.clipboardSecondsKey) private var clipboardSeconds = Int(SecureClipboard.defaultExpiry)
    @State private var showingExport = false
    @State private var showingRestorePicker = false
    @State private var restoreData: RestoreFile?
    @State private var confirmErase = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Default reminder", selection: $reminderDays) {
                        ForEach(AppSettings.reminderChoices, id: \.self) { Text("\($0) days before").tag($0) }
                    }
                } header: {
                    Text("Expiry reminders")
                } footer: {
                    Text("Used for new documents. You can change it for each document.")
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
                    Label("Face ID is required every time you reveal or copy a protected detail, view an attachment or edit protected details.", systemImage: "faceid")
                    Label("If Face ID is unavailable or locked, you can choose to use your device passcode instead.", systemImage: "key")
                    Label("Details and attachments are encrypted on this device with a key that never leaves it.", systemImage: "lock.shield")
                } header: {
                    Text("Security")
                }
                .font(.subheadline)

                Section {
                    Button { showingExport = true } label: { Label("Export Encrypted Backup", systemImage: "square.and.arrow.up") }
                    Button { showingRestorePicker = true } label: { Label("Restore from Backup", systemImage: "square.and.arrow.down") }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("DocWallet isn't included in iCloud or device backups. Export an encrypted backup regularly and keep the password safe — without it the backup can't be opened.")
                }

                Section {
                    Button("Erase All Data", role: .destructive) { confirmErase = true }
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                    LabeledContent("Core", value: coreVersion())
                } footer: {
                    Text("Documents in DocWallet are reference copies, not official digital identities.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showingExport) { BackupExportView() }
            .fileImporter(isPresented: $showingRestorePicker, allowedContentTypes: [.data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) { restoreData = RestoreFile(data: data) }
            }
            .sheet(item: $restoreData) { BackupRestoreView(file: $0) }
            .confirmationDialog("Erase all DocWallet data?", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Erase Everything", role: .destructive) {
                    try? store.eraseEverything()
                    dismiss()
                }
            } message: {
                Text("All people, documents and attachments will be permanently deleted from this device.")
            }
        }
    }
}

struct RestoreFile: Identifiable {
    let id = UUID()
    let data: Data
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
                if case .success = result { finished = true }
            }
            .alert("Backup Saved", isPresented: $finished) { Button("OK") { dismiss() } }
        }
    }

    private func export() {
        working = true
        let password = password
        Task {
            await handler.run { method in
                exported = BackupDocument(data: try await store.exportBackup(password: password, method: method))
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
    @State private var working = false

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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Restore", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func restore() {
        working = true
        // PBKDF2 takes a moment; yield so the spinner shows.
        Task {
            await Task.yield()
            do {
                let (holders, documents) = try store.importBackup(file.data, password: password)
                message = String(localized: "Restored \(holders) people and \(documents) documents.")
            } catch BackupError.wrongPasswordOrCorrupted {
                message = String(localized: "Wrong password, or the backup is damaged.")
            } catch BackupError.notABackup, BackupError.unsupportedVersion {
                message = String(localized: "This file isn't a DocWallet backup this version can read.")
            } catch {
                message = String(localized: "The backup couldn't be fully restored. Data already in DocWallet wasn't changed.")
            }
            working = false
        }
    }
}
