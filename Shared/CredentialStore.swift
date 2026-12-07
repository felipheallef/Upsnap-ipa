import Foundation
import Security

/// Collection PocketBase dùng để đăng nhập: admin (superuser) hoặc user thường.
enum AuthCollection: String, Sendable {
    case superusers = "_superusers"
    case users
}

struct Credentials: Sendable {
    var serverURL: URL
    var identity: String
    var password: String
}

/// Lưu thông tin đăng nhập trong App Group (để widget Control Center dùng chung).
/// Mật khẩu nằm trong Keychain; token nằm trong UserDefaults của App Group.
final class CredentialStore: @unchecked Sendable {
    static let shared = CredentialStore()

    private enum Key {
        static let serverURL = "serverURL"
        static let identity = "identity"
        static let collection = "authCollection"
        static let token = "token"
        /// Older versions stored the password here in plain text. Only read to migrate and delete it.
        static let legacyPasswordFallback = "passwordFallback"
    }

    /// Keychain items stay on this device: not synced, not restored from backups.
    private static let keychainAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    // Ghi vào CẢ App Group (để widget đọc) VÀ UserDefaults riêng của app.
    // Nếu App Group không hoạt động (vd. sideload bằng Apple ID miễn phí), app vẫn nhớ đăng nhập.
    private var group: UserDefaults { AppConfig.defaults }
    private var local: UserDefaults { .standard }

    private func string(_ key: String) -> String? {
        group.string(forKey: key) ?? local.string(forKey: key)
    }

    private func set(_ value: String?, _ key: String) {
        for d in [group, local] {
            if let value { d.set(value, forKey: key) } else { d.removeObject(forKey: key) }
        }
    }

    var credentials: Credentials? {
        guard
            let urlString = string(Key.serverURL),
            let url = URL(string: urlString),
            let identity = string(Key.identity),
            let password = readPassword()
        else { return nil }
        return Credentials(serverURL: url, identity: identity, password: password)
    }

    var serverURL: URL? { string(Key.serverURL).flatMap(URL.init(string:)) }

    var identity: String? { string(Key.identity) }

    var token: String? {
        get { string(Key.token) }
        set { set(newValue, Key.token) }
    }

    var collection: AuthCollection? {
        get { string(Key.collection).flatMap(AuthCollection.init(rawValue:)) }
        set { set(newValue?.rawValue, Key.collection) }
    }

    /// Đã đăng nhập nếu có server + tài khoản và (token hoặc mật khẩu).
    var isLoggedIn: Bool {
        serverURL != nil && identity != nil && (token != nil || readPassword() != nil)
    }

    func save(_ credentials: Credentials, collection: AuthCollection, token: String) {
        set(credentials.serverURL.absoluteString, Key.serverURL)
        set(credentials.identity, Key.identity)
        self.collection = collection
        self.token = token
        writePassword(credentials.password)
    }

    func clear() {
        for key in [Key.serverURL, Key.identity, Key.collection, Key.token, Key.legacyPasswordFallback] {
            set(nil, key)
        }
        SecItemDelete(keychainQuery(shared: true) as CFDictionary)
        SecItemDelete(keychainQuery(shared: false) as CFDictionary)
        DeviceCache.clear()
    }

    // MARK: - Keychain

    /// shared = true: keychain dùng chung với widget qua App Group.
    /// shared = false: keychain riêng của app (dự phòng khi không có App Group).
    private func keychainQuery(shared: Bool) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppConfig.keychainService,
            kSecAttrAccount as String: "password",
        ]
        if shared { q[kSecAttrAccessGroup as String] = AppConfig.appGroup }
        return q
    }

    /// The password is only ever stored in the Keychain. If the shared (App Group) Keychain is not
    /// available, the widget cannot read it and falls back to the session token, which the app
    /// renews each time it is opened.
    private func writePassword(_ password: String) {
        let data = Data(password.utf8)
        for shared in [true, false] {
            let base = keychainQuery(shared: shared)
            SecItemDelete(base as CFDictionary)
            var add = base
            add[kSecValueData as String] = data
            // Readable by the widget once the device has been unlocked after boot.
            add[kSecAttrAccessible as String] = Self.keychainAccessibility
            SecItemAdd(add as CFDictionary, nil)
        }
        set(nil, Key.legacyPasswordFallback)
    }

    /// Cleans up data written by older versions. Safe to call on every launch.
    ///  - Moves a plain-text password out of UserDefaults into the Keychain, then deletes it.
    ///  - Makes existing Keychain items device-only (they used to be allowed in backups).
    func migrateLegacyStorage() {
        if let legacy = string(Key.legacyPasswordFallback) {
            if readPassword() == nil {
                writePassword(legacy)
            } else {
                set(nil, Key.legacyPasswordFallback)
            }
        }
        let update = [kSecAttrAccessible as String: Self.keychainAccessibility] as CFDictionary
        for shared in [true, false] {
            SecItemUpdate(keychainQuery(shared: shared) as CFDictionary, update)
        }
    }

    private func readPassword() -> String? {
        for shared in [true, false] {
            var query = keychainQuery(shared: shared)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data,
               let password = String(data: data, encoding: .utf8) {
                return password
            }
        }
        return nil
    }
}

/// Lưu tạm danh sách máy để chọn trong Control Center khi mất mạng.
enum DeviceCache {
    private static let key = "cachedDevices"

    static func save(_ devices: [Device]) {
        if let data = try? JSONEncoder().encode(devices) {
            AppConfig.defaults.set(data, forKey: key)
        }
    }

    static func load() -> [Device] {
        guard let data = AppConfig.defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Device].self, from: data)) ?? []
    }

    static func clear() {
        AppConfig.defaults.removeObject(forKey: key)
    }
}
