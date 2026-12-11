import Foundation

/// On-disk layout. Everything lives in one directory with complete file protection that is excluded
/// from iCloud/iTunes backups (the Keychain key is device-only, so backed-up ciphertext would be useless).
struct DataLocation {
    let root: URL

    var store: URL { root.appending(path: "Wallet.store") }
    var attachments: URL { root.appending(path: "Attachments", directoryHint: .isDirectory) }
    var vaultMarker: URL { root.appending(path: "vault.marker") }

    static func standard() throws -> DataLocation {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var name = "DocWallet"
        #if DEBUG
            // UI tests run against an isolated, resettable directory.
            if let suffix = ProcessInfo.processInfo.environment["DOCWALLET_DATA_SUFFIX"] { name += "-\(suffix)" }
        #endif
        return DataLocation(root: support.appending(path: name, directoryHint: .isDirectory))
    }

    func prepare() throws {
        let fm = FileManager.default
        for dir in [root, attachments] {
            try fm.createDirectory(
                at: dir, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = root
        try root.setResourceValues(values)
    }

    /// The SQLite files behind `store`. SQLite creates them itself, and Core Data gives them a weaker default
    /// protection class than the directory they're in.
    var storeFiles: [URL] { ["", "-wal", "-shm"].map { root.appending(path: "Wallet.store\($0)") } }

    /// Gives the store's files complete protection, so they can't be read while the device is locked. Call it
    /// once the container has opened the store, on every launch: SQLite may have recreated `-wal` or `-shm`.
    func protectStoreFiles() throws {
        let fm = FileManager.default
        for file in storeFiles where fm.fileExists(atPath: file.path(percentEncoded: false)) {
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: file.path(percentEncoded: false))
        }
    }
}

enum AttachmentError: Error, Equatable {
    case missing
}

/// Encrypted attachment files, one per attachment id. Plaintext never touches disk.
struct AttachmentStore {
    let directory: URL
    let vault: Vault

    func url(for id: UUID) -> URL { directory.appending(path: "\(id.uuidString).dwenc") }

    func write(_ data: Data, id: UUID) throws {
        try vault.seal(data, context: id).write(to: url(for: id), options: [.atomic, .completeFileProtection])
    }

    func read(_ id: UUID) throws -> Data {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { throw AttachmentError.missing }
        return try vault.open(Data(contentsOf: url), context: id)
    }

    func exists(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(for: id).path) }

    /// Removes every encrypted attachment file, whether or not a record still points to it.
    func deleteAll() {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "dwenc" {
            try? fm.removeItem(at: url)
        }
    }

    func delete(_ id: UUID) throws {
        let url = url(for: id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
