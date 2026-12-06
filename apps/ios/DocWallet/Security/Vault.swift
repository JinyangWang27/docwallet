import CryptoKit
import Foundation
import Security

enum VaultError: Error, Equatable {
    /// Encrypted data exists but its key is gone (e.g. Keychain reset). Data cannot be decrypted.
    case keyMissing
    case keychain(OSStatus)
    /// Ciphertext failed authentication or is malformed.
    case corrupted
}

protocol KeyStoring {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete() throws
}

/// Keychain storage for the data key: this device only, available while unlocked, never synced or backed up.
struct KeychainKeyStore: KeyStoring {
    var service = "io.github.jinyangwang27.docwallet.vault"
    var account = "data-key-v1"

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecUseDataProtectionKeychain: true,
        ]
    }

    func load() throws -> Data? {
        var q = query
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        switch status {
        case errSecSuccess: return out as? Data
        case errSecItemNotFound: return nil
        default: throw VaultError.keychain(status)
        }
    }

    func save(_ data: Data) throws {
        var q = query
        q[kSecValueData] = data
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        q[kSecAttrSynchronizable] = false
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw VaultError.keychain(status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw VaultError.keychain(status) }
    }
}

/// AES-256-GCM sealing of field values and attachments.
///
/// Blob format: `0x01 || nonce(12) || ciphertext || tag(16)`. The owning record's UUID is bound as
/// associated data, so a ciphertext cannot be moved to another record without failing authentication.
final class Vault {
    private static let version: UInt8 = 1
    private let keyStore: KeyStoring
    /// Records that a key was created. If the marker exists but the key does not, data was encrypted with
    /// a key that is gone, and we must not silently create a new one.
    private let markerURL: URL
    private var cachedKey: SymmetricKey?

    init(keyStore: KeyStoring, markerURL: URL) {
        self.keyStore = keyStore
        self.markerURL = markerURL
    }

    func key() throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        if let data = try keyStore.load() {
            guard data.count == 32 else { throw VaultError.corrupted }
            try writeMarkerIfNeeded()
            cachedKey = SymmetricKey(data: data)
            return cachedKey!
        }
        if FileManager.default.fileExists(atPath: markerURL.path) { throw VaultError.keyMissing }
        let key = SymmetricKey(size: .bits256)
        // Key first, marker second: a failure in between can only leave a key without marker, which is safe.
        try keyStore.save(key.withUnsafeBytes { Data($0) })
        try writeMarkerIfNeeded()
        cachedKey = key
        return key
    }

    /// True when a key is present or can be created; false when encrypted data has lost its key.
    func checkAvailability() -> VaultError? {
        do {
            _ = try key()
            return nil
        } catch let error as VaultError {
            return error
        } catch {
            return .corrupted
        }
    }

    func seal(_ plaintext: Data, context: UUID) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key(), authenticating: Self.aad(context))
        guard let combined = box.combined else { throw VaultError.corrupted }
        return Data([Self.version]) + combined
    }

    func open(_ blob: Data, context: UUID) throws -> Data {
        let key = try key()
        guard blob.first == Self.version else { throw VaultError.corrupted }
        do {
            let box = try AES.GCM.SealedBox(combined: blob.dropFirst())
            return try AES.GCM.open(box, using: key, authenticating: Self.aad(context))
        } catch {
            throw VaultError.corrupted
        }
    }

    func seal(_ string: String, context: UUID) throws -> Data {
        try seal(Data(string.utf8), context: context)
    }

    func openString(_ blob: Data, context: UUID) throws -> String {
        guard let s = String(data: try open(blob, context: context), encoding: .utf8) else {
            throw VaultError.corrupted
        }
        return s
    }

    /// Destroys the key and marker. Only used by the explicit, confirmed "erase everything" action.
    func destroyKey() throws {
        cachedKey = nil
        try keyStore.delete()
        try? FileManager.default.removeItem(at: markerURL)
    }

    private func writeMarkerIfNeeded() throws {
        guard !FileManager.default.fileExists(atPath: markerURL.path) else { return }
        try Data("DocWallet vault v1\n".utf8).write(to: markerURL, options: [.atomic, .completeFileProtection])
    }

    private static func aad(_ id: UUID) -> Data { Data(id.uuidString.utf8) }
}
