import Foundation
import Security

/// Keeps the mobile session (server address + 30-day bearer token) in the
/// Keychain, so the app can sign itself back in after iOS relaunches it in the
/// background for a VoIP push (incoming call) or a notification Reply. Android
/// keeps the same values in its preferences. The SIP password is never stored:
/// it comes back from api/mobile/refresh.php with a fresh token.
public enum SessionStore {
    private static let service = "com.mhrgl.AiPBX.session"
    private static let account = "mobile_session"
    private static let launchSentinelKey = "aipbx_has_launched_v1"
    private static let lock = NSRecursiveLock()

    public struct Saved: Codable {
        public let baseUrl: String
        public let token: String
        public let generation: String?

        public init(baseUrl: String, token: String, generation: String? = nil) {
            self.baseUrl = baseUrl
            self.token = token
            self.generation = generation
        }
    }

    /// Clears orphaned Keychain credentials left behind from a previous installation
    /// (on iOS, Keychain survives app deletion while UserDefaults is wiped).
    public static func clearIfFreshInstall(defaults: UserDefaults = .standard) {
        lock.lock()
        defer { lock.unlock() }
        if !defaults.bool(forKey: launchSentinelKey) {
            clear()
            defaults.set(true, forKey: launchSentinelKey)
        }
    }

    @discardableResult
    public static func save(baseUrl: String, token: String, generation: String? = UUID().uuidString) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? JSONEncoder().encode(Saved(baseUrl: baseUrl, token: token, generation: generation)) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        // Readable while locked after the first unlock, for incoming calls; never synced to iCloud.
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            }
        }
        if status != errSecSuccess {
            AppLogManager.shared.warn("SessionStore", "Could not save the session (\(status))")
        }
        return status == errSecSuccess
    }

    public static func load() -> Saved? {
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    public static func clear() {
        lock.lock()
        defer { lock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func replaceToken(_ token: String, ifCurrent expected: Saved) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isCurrent(expected) else { return false }
        return save(baseUrl: expected.baseUrl, token: token, generation: expected.generation)
    }

    static func clear(ifCurrent expected: Saved) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard isCurrent(expected) else { return false }
        clear()
        return true
    }

    private static func isCurrent(_ expected: Saved) -> Bool {
        guard let current = load() else { return false }
        return current.baseUrl == expected.baseUrl && current.token == expected.token && current.generation == expected.generation
    }
}
