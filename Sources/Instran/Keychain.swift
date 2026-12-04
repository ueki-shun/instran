import Foundation
import Security

/// APIキーの保存先。service = com.plant.instran、account = エンジン id。config.json には書かない。
enum Keychain {
    private static let service = "com.plant.instran"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: String?] = [:] // 翻訳のたびに Keychain を叩かない

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func get(_ account: String) -> String? {
        lock.lock()
        if let hit = cache[account] { lock.unlock(); return hit }
        lock.unlock()
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        var value: String?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data {
            value = String(data: d, encoding: .utf8)
        }
        lock.lock(); cache[account] = .some(value); lock.unlock()
        return value
    }

    /// 空文字なら削除。成功したら true。
    @discardableResult
    static func set(_ value: String, for account: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return delete(account) }
        let data = Data(v.utf8)
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(add as CFDictionary, nil)
        }
        lock.lock(); cache[account] = status == errSecSuccess ? .some(v) : nil; lock.unlock()
        if status != errSecSuccess { Log.write("keychain set failed: \(status)") }
        return status == errSecSuccess
    }

    @discardableResult
    static func delete(_ account: String) -> Bool {
        let status = SecItemDelete(query(account) as CFDictionary)
        lock.lock(); cache[account] = .some(nil); lock.unlock()
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func has(_ account: String) -> Bool { !(get(account) ?? "").isEmpty }
}
