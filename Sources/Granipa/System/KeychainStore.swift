import Foundation
import Security
import Synchronization

enum KeychainStore {
    static let workspaceTokenAccount = "workspace-agent-token"
    static let museAPIKeyAccount = "muse-api-key"
    static let spaceXAIKeyAccount = "spacexai-api-key"
    static let rewriteCustomKeyAccount = "rewrite-custom-api-key"
    private static let vault = vault(rehearsal: Rehearsal.isActive)
    private static let museKeyCache = MuseKeyCache()

    static func hasMuseKey() -> Bool {
        if let cached = museKeyCache.get() { return cached }
        let present = get(account: museAPIKeyAccount) != nil
        museKeyCache.set(present)
        return present
    }

    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        let ok = vault.set(value, account: account)
        if ok, account == museAPIKeyAccount { museKeyCache.set(!value.isEmpty) }
        return ok
    }

    static func get(account: String) -> String? {
        vault.get(account: account)
    }

    static func delete(account: String) {
        set("", account: account)
    }

    /// Where the keys live: this Mac's keychain, unless the app is only being
    /// tried out. Then they last as long as the process.
    static func vault(rehearsal: Bool) -> any KeyVault {
        rehearsal ? MemoryVault() : SystemKeychain()
    }
}

protocol KeyVault: Sendable {
    /// An empty value deletes the key.
    func set(_ value: String, account: String) -> Bool
    func get(account: String) -> String?
}

struct SystemKeychain: KeyVault {
    private let service = "com.zertyn.granipa"

    func set(_ value: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // Update atomically first so an error (e.g. locked keychain) never
        // deletes the previously saved API key.
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard updateStatus == errSecItemNotFound else { return updateStatus == errSecSuccess }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(data: data, encoding: .utf8)
        return value?.isEmpty == true ? nil : value
    }
}

final class MemoryVault: KeyVault {
    private let keys = Mutex<[String: String]>([:])

    func set(_ value: String, account: String) -> Bool {
        keys.withLock { $0[account] = value.isEmpty ? nil : value }
        return true
    }

    func get(account: String) -> String? {
        keys.withLock { $0[account] }
    }
}

private final class MuseKeyCache: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool?

    func get() -> Bool? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ new: Bool) {
        lock.lock()
        value = new
        lock.unlock()
    }
}
