import Foundation
import Security

/// API keys for translation and the Spotify sign-in, kept in the login
/// keychain rather than in preferences or files.
enum KeychainStore {
    enum Account: String {
        case claude = "anthropic-api-key"
        case deepSeek = "deepseek-api-key"
        case qwen = "qwen-api-key"
        case gemini = "gemini-api-key"
        case openAI = "openai-api-key"
        case custom = "custom-openai-api-key"
        case spotify = "spotify-refresh-token"

        var label: String {
            self == .spotify ? "Lyris Spotify 登录" : "Lyris 翻译 API Key"
        }
    }

    private static let service = "com.dyifoo.lyris.translation"

    static func read(_ account: Account) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    /// Saves the key, or removes it when `value` is empty.
    @discardableResult
    static func save(_ value: String, for account: Account) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        SecItemDelete(baseQuery(account) as CFDictionary)
        guard !trimmed.isEmpty else { return true }
        var attributes = baseQuery(account)
        attributes[kSecValueData as String] = Data(trimmed.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        attributes[kSecAttrLabel as String] = account.label
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    private static func baseQuery(_ account: Account) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
        ]
    }
}
