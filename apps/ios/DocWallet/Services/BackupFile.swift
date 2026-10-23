import CommonCrypto
import CryptoKit
import Foundation

enum BackupError: Error, Equatable {
    case notABackup
    case unsupportedVersion
    case wrongPasswordOrCorrupted
    case weakPassword
}

/// Password-protected backup container.
///
/// Layout: `"DWBK" | version u8 (1) | PBKDF2 iterations u32be | salt[16] | AES-256-GCM combined`.
/// Key = PBKDF2-HMAC-SHA256(password NFC, salt, iterations). The header is bound as associated data.
/// Plaintext = `u32be jsonLength | wallet JSON (core WalletDto) | u32be count | (uuid[16] | u64be length | bytes)*`.
enum BackupFile {
    static let magic = Data("DWBK".utf8)
    static let version: UInt8 = 1
    static let iterations: UInt32 = 600_000
    static let minimumPasswordLength = 8
    private static let maxIterations: UInt32 = 10_000_000

    static func seal(
        walletJSON: String, attachments: [UUID: Data], password: String, iterations: UInt32 = iterations
    ) throws -> Data {
        guard password.count >= minimumPasswordLength else { throw BackupError.weakPassword }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw BackupError.wrongPasswordOrCorrupted }

        var header = magic
        header.append(version)
        header.append(contentsOf: withUnsafeBytes(of: iterations.bigEndian, Array.init))
        header.append(salt)

        var payload = Data()
        let json = Data(walletJSON.utf8)
        payload.append(contentsOf: withUnsafeBytes(of: UInt32(json.count).bigEndian, Array.init))
        payload.append(json)
        payload.append(contentsOf: withUnsafeBytes(of: UInt32(attachments.count).bigEndian, Array.init))
        for (id, bytes) in attachments {
            payload.append(contentsOf: withUnsafeBytes(of: id.uuid, Array.init))
            payload.append(contentsOf: withUnsafeBytes(of: UInt64(bytes.count).bigEndian, Array.init))
            payload.append(bytes)
        }

        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let box = try AES.GCM.seal(payload, using: key, authenticating: header)
        return header + box.combined!
    }

    static func open(_ file: Data, password: String) throws -> (walletJSON: String, attachments: [UUID: Data]) {
        var reader = Reader(data: file)
        guard reader.read(4) == magic else { throw BackupError.notABackup }
        guard reader.read(1)?.first == version else { throw BackupError.unsupportedVersion }
        guard let iterations = reader.uint32(), iterations > 0, iterations <= maxIterations,
            let salt = reader.read(16)
        else { throw BackupError.notABackup }
        let header = file.prefix(reader.offset)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let payload: Data
        do {
            payload = try AES.GCM.open(AES.GCM.SealedBox(combined: file.dropFirst(reader.offset)), using: key, authenticating: header)
        } catch {
            throw BackupError.wrongPasswordOrCorrupted
        }

        var p = Reader(data: payload)
        guard let jsonLength = p.uint32(), let jsonData = p.read(Int(jsonLength)),
            let json = String(data: jsonData, encoding: .utf8), let count = p.uint32()
        else { throw BackupError.wrongPasswordOrCorrupted }
        var attachments: [UUID: Data] = [:]
        for _ in 0..<count {
            guard let idBytes = p.read(16), let length = p.uint64(), length <= UInt64(Int.max),
                let bytes = p.read(Int(length))
            else { throw BackupError.wrongPasswordOrCorrupted }
            let id = idBytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
            attachments[id] = bytes
        }
        return (json, attachments)
    }

    static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        let pw = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations, &derived, derived.count)
        }
        guard status == kCCSuccess else { throw BackupError.wrongPasswordOrCorrupted }
        return SymmetricKey(data: derived)
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func read(_ n: Int) -> Data? {
            guard n >= 0, data.count - offset >= n else { return nil }
            let start = data.startIndex + offset
            offset += n
            return data.subdata(in: start..<start + n)
        }

        mutating func uint32() -> UInt32? { read(4).map { $0.reduce(0) { $0 << 8 | UInt32($1) } } }
        mutating func uint64() -> UInt64? { read(8).map { $0.reduce(0) { $0 << 8 | UInt64($1) } } }
    }
}
