import Foundation
import Security

enum KeychainStore {
    static let workspaceTokenAccount = "workspace-agent-token"
    static let museAPIKeyAccount = "muse-api-key"
    static let spaceXAIKeyAccount = "spacexai-api-key"
    static let rewriteCustomKeyAccount = "rewrite-custom-api-key"
    private static let service = "com.zertyn.granipa"
    private static let museKeyCache = MuseKeyCache()

    static func hasMuseKey() -> Bool {
        if let cached = museKeyCache.get() { return cached }
        let present = get(account: museAPIKeyAccount) != nil
        museKeyCache.set(present)
        return present
    }

    @discardableResult
    static func set(_ value: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            let ok = status == errSecSuccess || status == errSecItemNotFound
            if ok, account == museAPIKeyAccount { museKeyCache.set(false) }
            return ok
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // Update atomically first so an error (e.g. locked keychain) never
        // deletes the previously saved API key.
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        let ok: Bool
        if updateStatus == errSecSuccess {
            ok = true
        } else if updateStatus == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        } else {
            ok = false
        }
        if ok, account == museAPIKeyAccount { museKeyCache.set(true) }
        return ok
    }

    static func get(account: String) -> String? {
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

    static func delete(account: String) {
        set("", account: account)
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
