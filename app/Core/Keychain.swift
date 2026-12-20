import Foundation
import Security

/// Небольшая обёртка над Keychain для ключа прямого API.
enum Keychain {
    static let service = "ai.opencode.runvoice"
    static let directAPIKeyAccount = "direct-api-key"

    enum ReadError: Error {
        case status(OSStatus)
        case invalidData
        case blockedProfile
    }

    static func value(for account: String) -> String? {
        try? read(account: account)
    }

    static func set(_ value: String, for account: String) {
        do { try store(value, account: account) }
        catch {
#if !RUNVOICE_TEST_BUILD
            Log.write("keychain: ошибка записи")
#endif
        }
    }

    static func delete(account: String) {
        do { try store(nil, account: account) }
        catch {
#if !RUNVOICE_TEST_BUILD
            Log.write("keychain: ошибка удаления")
#endif
        }
    }

#if RUNVOICE_TEST_BUILD
    static let isTestBackend = true
    private static let storageLock = NSLock()
    private static var storage: [String: String] = [:]
    enum TestOperation {
        case read, set, delete
    }
    static var testFailure: ((TestOperation, String) -> Bool)?

    static func read(account: String) throws -> String? {
        storageLock.lock()
        defer { storageLock.unlock() }
        if testFailure?(.read, account) == true { throw ReadError.status(errSecNotAvailable) }
        return storage[account]
    }

    static func store(_ value: String?, account: String, onlyIfMissing: Bool = false) throws {
        storageLock.lock()
        defer { storageLock.unlock() }
        if testFailure?(value == nil ? .delete : .set, account) == true {
            throw ReadError.status(errSecNotAvailable)
        }
        if onlyIfMissing && storage[account] != nil { throw ReadError.status(errSecDuplicateItem) }
        storage[account] = value
    }
#else
    private static let accessibility = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

    static func read(account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw ReadError.status(status) }
        guard let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { throw ReadError.invalidData }
        return value
    }

    static func store(_ value: String?, account: String, onlyIfMissing: Bool = false) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ReadError.status(status) }
            return
        }
        let data = Data(value.utf8)
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility,
        ]
        var status = onlyIfMissing ? errSecItemNotFound : SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecParam {
            // Некоторые старые связки ключей не позволяют менять accessibility
            // у существующего элемента; данные сохраняем без потери.
            attributes.removeValue(forKey: kSecAttrAccessible as String)
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            Log.write("keychain: не удалось обновить accessibility")
        }
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = accessibility
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ReadError.status(status) }
    }
#endif
}
