import Foundation
import Security

/// Abstraction over macOS Keychain (`works.lar.games`) so unit tests can inject an isolated
/// in-memory secret store without touching the user's real login Keychain.
public protocol SecretStore: Sendable {
    func setSecret(_ value: String, forAccount account: String) throws
    func secret(forAccount account: String) throws -> String?
    func deleteSecret(forAccount account: String) throws
    func hasSecret(forAccount account: String) -> Bool
}

public enum KeychainAccount {
    public static let steamGridDBAPIKey = "artwork.steamgriddb.api_key"
    public static let screenScraperUsername = "artwork.screenscraper.username"
    public static let screenScraperPassword = "artwork.screenscraper.password"
    public static let igdbClientID = "artwork.igdb.client_id"
    public static let igdbClientSecret = "artwork.igdb.client_secret"
    public static let steamWebAPIKey = "steam.web_api_key"
    public static let retroAchievementsUsername = "retroachievements.username"
    public static let retroAchievementsToken = "retroachievements.token"
}

public enum KeychainStoreError: Error, LocalizedError, Sendable, Equatable {
    case unexpectedStatus(OSStatus)
    case invalidUTF8Data

    public var errorDescription: String? {
        switch self {
        case let .unexpectedStatus(status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))."
        case .invalidUTF8Data:
            return "Keychain item contained invalid UTF-8 data."
        }
    }
}

/// Native macOS Keychain store scoped strictly to `works.lar.games` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
public final class KeychainStore: SecretStore, Sendable {
    public let service: String

    public init(service: String = "works.lar.games") {
        self.service = service
    }

    public func setSecret(_ value: String, forAccount account: String) throws {
        let data = Data(value.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = data
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainStoreError.unexpectedStatus(addStatus)
            }
            return
        }
        throw KeychainStoreError.unexpectedStatus(updateStatus)
    }

    public func secret(forAccount account: String) throws -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainStoreError.unexpectedStatus(status)
        }
        guard let data = result as? Data, let string = String(data: data, encoding: .utf8) else {
            throw KeychainStoreError.invalidUTF8Data
        }
        return string
    }

    public func deleteSecret(forAccount account: String) throws {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return
        }
        throw KeychainStoreError.unexpectedStatus(status)
    }

    public func hasSecret(forAccount account: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnAttributes: false,
            kSecReturnData: false,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

/// Thread-safe in-memory `SecretStore` for isolated unit tests and UI previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String]

    public init(initial: [String: String] = [:]) {
        self.storage = initial
    }

    public func setSecret(_ value: String, forAccount account: String) throws {
        lock.withLock { storage[account] = value }
    }

    public func secret(forAccount account: String) throws -> String? {
        lock.withLock { storage[account] }
    }

    public func deleteSecret(forAccount account: String) throws {
        _ = lock.withLock { storage.removeValue(forKey: account) }
    }

    public func hasSecret(forAccount account: String) -> Bool {
        lock.withLock {
            guard let v = storage[account] else { return false }
            return !v.isEmpty
        }
    }
}
