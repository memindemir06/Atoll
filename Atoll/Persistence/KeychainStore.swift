import Foundation
import Security

/// Minimal Keychain wrapper for storing sensitive credentials such as the Hevy API key.
public final class KeychainStore: Sendable {
    private let service: String

    public static let shared = KeychainStore(service: "com.atoll.credentials")

    public init(service: String) {
        self.service = service
    }

    public func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.osStatus(addStatus)
            }
        } else if status != errSecSuccess {
            throw KeychainError.osStatus(status)
        }
    }

    public func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

public enum KeychainError: LocalizedError, Sendable {
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .osStatus(let code):
            return "Keychain error (\(code))."
        }
    }
}

public extension KeychainStore {
    static let hevyAPIKeyAccount = "hevy_api_key"
    static let geminiAPIKeyAccount = "gemini_api_key"
    static let openaiAPIKeyAccount = "openai_api_key"
    static let customCoachAPIKeyAccount = "custom_coach_api_key"

    var hevyAPIKey: String? {
        let key = get(account: Self.hevyAPIKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    func saveHevyAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account: Self.hevyAPIKeyAccount)
        } else {
            try set(trimmed, for: Self.hevyAPIKeyAccount)
        }
    }

    var geminiAPIKey: String? {
        let key = get(account: Self.geminiAPIKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    func saveGeminiAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account: Self.geminiAPIKeyAccount)
        } else {
            try set(trimmed, for: Self.geminiAPIKeyAccount)
        }
    }

    var openaiAPIKey: String? {
        let key = get(account: Self.openaiAPIKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    func saveOpenAIAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account: Self.openaiAPIKeyAccount)
        } else {
            try set(trimmed, for: Self.openaiAPIKeyAccount)
        }
    }

    var customCoachAPIKey: String? {
        let key = get(account: Self.customCoachAPIKeyAccount)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
    }

    func saveCustomCoachAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account: Self.customCoachAPIKeyAccount)
        } else {
            try set(trimmed, for: Self.customCoachAPIKeyAccount)
        }
    }
}
