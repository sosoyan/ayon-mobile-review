import Foundation
import Security

/// Stores the server, the session token and, when the user wants that, the password. They stay on this iPhone.
/// The notification service extension shares this file to find the server.
enum Keychain {
    /// What was typed for a login that worked.
    struct SavedLogin: Codable, Equatable {
        var host: String
        var port: String
        var username: String
        var password: String
    }

    static var token: String? {
        get { read("token").flatMap { String(data: $0, encoding: .utf8) } }
        set { write(newValue.map { Data($0.utf8) }, "token", kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) }
    }

    static var server: String? {
        get { read("server").flatMap { String(data: $0, encoding: .utf8) } }
        set { write(newValue.map { Data($0.utf8) }, "server", kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) }
    }

    static var login: SavedLogin? {
        get { read("login").flatMap { try? JSONDecoder().decode(SavedLogin.self, from: $0) } }
        set { write(newValue.flatMap { try? JSONEncoder().encode($0) }, "login", kSecAttrAccessibleWhenUnlockedThisDeviceOnly) }
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            // The app's first name. Changing it would log everyone out.
            kSecAttrService: "AyonReview",
            kSecAttrAccount: account,
        ]
    }

    private static func read(_ account: String) -> Data? {
        var item: CFTypeRef?
        let search = query(account).merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func write(_ data: Data?, _ account: String, _ access: CFString) {
        SecItemDelete(query(account) as CFDictionary)
        guard let data else { return }
        let item = query(account).merging([kSecValueData: data, kSecAttrAccessible: access]) { $1 }
        SecItemAdd(item as CFDictionary, nil)
    }
}
