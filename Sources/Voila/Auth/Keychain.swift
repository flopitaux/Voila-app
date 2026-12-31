import Foundation
import Security

/// Tiny wrapper around generic-password Keychain items.
enum Keychain {
    /// The app's bundle id, so a test copy with its own id keeps its own items and never
    /// reads or replaces the sign-in of the installed app.
    private static let service = Bundle.main.bundleIdentifier ?? "com.lopitaux.Voila"

    #if DEBUG
    /// Demo/screenshot runs are ad-hoc signed; touching the real Keychain would trigger
    /// macOS password prompts, so they get an empty, in-memory keychain instead.
    private static let disabled = ProcessInfo.processInfo.environment["VOILA_DEMO"] == "1"
    #else
    private static let disabled = false
    #endif

    /// False when the value could not be saved (a locked or damaged keychain).
    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        guard !disabled else { return true }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return true }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// True in demo runs, where nothing is stored.
    static var isDisabled: Bool { disabled }

    static func get(_ account: String) -> String? {
        guard !disabled else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
