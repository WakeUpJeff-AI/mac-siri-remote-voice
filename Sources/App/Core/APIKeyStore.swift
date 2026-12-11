//
//  APIKeyStore.swift — the OpenAI API key.
//  Never log the key or pass it anywhere except the Authorization header.
//
//  The key lives only in the user's login Keychain (generic password, service = this app's
//  bundle id). It is typed into Settings by the user; it is never written to a file, to
//  UserDefaults or to the log.
//
//  Note for people who rebuild the app: without an Apple Developer ID the app is signed
//  "ad hoc", so macOS sees every rebuild as a different app and asks once for the login
//  password before the new build may read the stored key ("Always Allow" then covers that
//  build). Saving the key again from Settings, or signing with a stable local identity
//  (scripts/make-signing-identity.sh), avoids the prompt.
//
import Foundation
import Security

enum APIKeyStore {
    private static let service = "io.github.wakeupjeff-ai.siri-remote-voice"
    private static let account = "openai-api-key"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// Read once per launch; settings changes go through save / delete, which update it.
    private static var cached: String?

    static func readAPIKey() -> String? {
        if let cached { return cached }
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            if status != errSecItemNotFound { Log.error("read api key failed: OSStatus \(status)") }
            return nil
        }
        cached = key
        return key
    }

    @discardableResult
    static func saveAPIKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return deleteAPIKey() }
        // Delete + add (not update): the new item then belongs to the build that is running,
        // so this build can read it back without a Keychain prompt.
        SecItemDelete(baseQuery as CFDictionary)
        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(trimmed.utf8)
        attributes[kSecAttrLabel as String] = "Siri Remote Voice (OpenAI API key)"
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            Log.error("save api key failed: OSStatus \(status)")
            cached = nil
            return false
        }
        cached = trimmed
        return true
    }

    @discardableResult
    static func deleteAPIKey() -> Bool {
        cached = nil
        let status = SecItemDelete(baseQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Existence check that never reads the secret itself (and never triggers a Keychain prompt).
    static var hasAPIKey: Bool {
        if cached != nil { return true }
        var query = baseQuery
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }
}
