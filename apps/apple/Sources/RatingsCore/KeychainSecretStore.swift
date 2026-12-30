import Foundation
import os
import Security

public enum SecretStoreError: Error, LocalizedError, Equatable, Sendable {
    case keychainFailure(OSStatus)
    case encodingFailure

    public var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            return "Keychain operation failed (status \(status))."
        case .encodingFailure:
            return "Secret could not be UTF-8 encoded."
        }
    }
}

/// Abstract secret storage boundary allowing deterministic in-memory unit tests.
public protocol SecretStore: Sendable {
    func get(account: String) -> String?
    func set(_ value: String, account: String) throws
    func delete(account: String) throws
}

/// macOS Keychain-backed generic password store. Never logs secret values.
public final class KeychainSecretStore: SecretStore, Sendable {
    public static let tmdbService = "com.scenaplayer.app.tmdb"
    public static let doubanService = "com.scenaplayer.app.douban"
    public static let defaultAccount = "api-key"
    public static let doubanTokenAccount = "api-token"

    public let service: String

    public init(service: String = KeychainSecretStore.tmdbService) {
        self.service = service
    }

    public func get(account: String = KeychainSecretStore.defaultAccount) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func set(_ value: String, account: String = KeychainSecretStore.defaultAccount) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try delete(account: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw SecretStoreError.encodingFailure
        }

        let matchQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let updateAttributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(updateStatus)
        }

        var addQuery = matchQuery
        addQuery[kSecValueData] = data
        addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SecretStoreError.keychainFailure(addStatus)
        }
    }

    public func delete(account: String = KeychainSecretStore.defaultAccount) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychainFailure(status)
        }
    }
}

/// Thread-safe in-memory fake for unit tests (never touches the macOS Keychain).
public final class InMemorySecretStore: SecretStore, Sendable {
    private let storage = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    public init(initial: [String: String] = [:]) {
        self.storage.withLock { $0 = initial }
    }

    public func get(account: String) -> String? {
        storage.withLock { map in
            guard let val = map[account]?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty else {
                return nil
            }
            return val
        }
    }

    public func set(_ value: String, account: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        storage.withLock { map in
            if trimmed.isEmpty {
                map.removeValue(forKey: account)
            } else {
                map[account] = trimmed
            }
        }
    }

    public func delete(account: String) throws {
        storage.withLock { map in
            _ = map.removeValue(forKey: account)
        }
    }
}
