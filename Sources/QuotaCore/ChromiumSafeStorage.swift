import CommonCrypto
import Foundation
import Security

/// Chromium's macOS seal, which Electron's `safeStorage` is too: "v10", then
/// AES-128-CBC under PBKDF2-SHA1(a keychain password, "saltysalt", 1003
/// rounds), with an IV of sixteen spaces. Grok Bot, Qoder, Cursor and the
/// browsers' cookie jars all keep what QuotaBar reads this way; each keeps
/// its own keychain item and what it does with the plain text.
enum ChromiumSafeStorage {
    static func deriveKey(password: Data) -> Data? {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                    salt, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                    keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
        return status == kCCSuccess ? key : nil
    }

    /// The plain bytes of a "v10" seal; nil for anything else or a wrong key.
    static func decrypt(_ sealed: Data, key: Data) -> Data? {
        guard sealed.starts(with: Array("v10".utf8)) else { return nil }
        let body = sealed.dropFirst(3)
        guard !body.isEmpty, body.count % kCCBlockSizeAES128 == 0 else { return nil }
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: body.count + kCCBlockSizeAES128)
        var written = 0
        let capacity = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            body.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(
                        CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                        keyBytes.baseAddress, key.count, iv,
                        inBytes.baseAddress, body.count,
                        outBytes.baseAddress, capacity, &written)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return out.prefix(written)
    }

    // MARK: The keychain item

    enum KeychainRead: Sendable {
        case password(Data)
        /// macOS would ask, or did and was told no.
        case refused
        case missing
    }

    enum KeyAnswer { case key(Data), refused, missing }

    private static func query(_ service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
    }

    static func readPassword(service: String, interactive: Bool) -> KeychainRead {
        let query = query(service)
        var result: AnyObject?
        let status: OSStatus = interactive
            ? LocalCredentials.KeychainUI.withPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
            : LocalCredentials.KeychainUI.withoutPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, !data.isEmpty else { return .missing }
            return .password(data)
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            return .refused
        default:
            return .missing
        }
    }

    /// The raw answer to the read the Allow button makes, dialog allowed, for
    /// when the button seems to do nothing (`--grok-bot-keychain` and kin).
    static func probe(service: String) -> String {
        let query = query(service)
        var result: AnyObject?
        let status = LocalCredentials.KeychainUI.withPrompts { SecItemCopyMatching(query as CFDictionary, &result) }
        let message = SecCopyErrorMessageString(status, nil) as String? ?? ""
        let found = (result as? Data).map { "\($0.count) bytes" } ?? "nothing"
        return "[\(service)] status: \(status) \(message) · read: \(found)"
    }

    /// A key does not change while its app stays installed: read once, kept
    /// for the life of the process, so one "Allow" lasts until the next
    /// launch. A refusal is kept for a minute so a refresh timer cannot
    /// knock on the keychain every cycle.
    final class KeyMemo: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: [String: Data] = [:]
        private var refusedAt: [String: Date] = [:]

        func key(service: String, interactive: Bool, read: (Bool) -> KeychainRead) -> KeyAnswer {
            lock.lock(); defer { lock.unlock() }
            if let key = keys[service] { return .key(key) }
            if !interactive, Date().timeIntervalSince(refusedAt[service] ?? .distantPast) < 60 { return .refused }
            switch read(interactive) {
            case let .password(password):
                guard let derived = ChromiumSafeStorage.deriveKey(password: password) else { return .missing }
                keys[service] = derived
                return .key(derived)
            case .refused:
                refusedAt[service] = Date()
                return .refused
            case .missing:
                return .missing
            }
        }

        func reset() {
            lock.lock(); keys = [:]; refusedAt = [:]; lock.unlock()
        }
    }
}
