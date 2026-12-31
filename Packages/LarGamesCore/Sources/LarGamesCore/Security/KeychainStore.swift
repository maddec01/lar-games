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
    public static let screenScraperDevID = "artwork.screenscraper.dev_id"
    public static let screenScraperDevPassword = "artwork.screenscraper.dev_password"
    public static let screenScraperUsername = "artwork.screenscraper.username"
    public static let screenScraperPassword = "artwork.screenscraper.password"
    public static let igdbClientID = "artwork.igdb.client_id"
    public static let igdbClientSecret = "artwork.igdb.client_secret"
    public static let steamWebAPIKey = "steam.web_api_key"
    public static let retroAchievementsUsername = "retroachievements.username"
    public static let retroAchievementsWebAPIKey = "retroachievements.web_api_key"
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

/// Native macOS Keychain store scoped strictly to `works.lar.games`.
/// Prefers the macOS Data Protection Keychain (`kSecUseDataProtectionKeychain: true` with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) on signed/entitled builds, and falls back
/// cleanly to the standard login Keychain when `errSecMissingEntitlement` occurs on unsigned local builds.
public final class KeychainStore: SecretStore, Sendable {
    public let service: String

    public init(service: String = "works.lar.games") {
        self.service = service
    }

    private func baseQuery(forAccount account: String, useDataProtection: Bool) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        if useDataProtection {
            query[kSecUseDataProtectionKeychain] = true
        }
        return query
    }

    public func setSecret(_ value: String, forAccount account: String) throws {
        let data = Data(value.utf8)
        let status = writeSecret(data, forAccount: account, useDataProtection: true)
        if status == errSecSuccess {
            return
        }
        if status == errSecMissingEntitlement {
            let fallbackStatus = writeSecret(data, forAccount: account, useDataProtection: false)
            guard fallbackStatus == errSecSuccess else {
                throw KeychainStoreError.unexpectedStatus(fallbackStatus)
            }
            return
        }
        throw KeychainStoreError.unexpectedStatus(status)
    }

    private func writeSecret(_ data: Data, forAccount account: String, useDataProtection: Bool) -> OSStatus {
        let query = baseQuery(forAccount: account, useDataProtection: useDataProtection)
        var attributes: [CFString: Any] = [kSecValueData: data]
        if useDataProtection {
            attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return errSecSuccess
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = data
            if useDataProtection {
                addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            return SecItemAdd(addQuery as CFDictionary, nil)
        }
        return updateStatus
    }

    public func secret(forAccount account: String) throws -> String? {
        for useDP in [true, false] {
            var query = baseQuery(forAccount: account, useDataProtection: useDP)
            query[kSecReturnData] = true
            query[kSecMatchLimit] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess {
                guard let data = result as? Data, let string = String(data: data, encoding: .utf8) else {
                    throw KeychainStoreError.invalidUTF8Data
                }
                return string
            }
            if status == errSecMissingEntitlement || status == errSecItemNotFound {
                continue
            }
            throw KeychainStoreError.unexpectedStatus(status)
        }
        return nil
    }

    public func deleteSecret(forAccount account: String) throws {
        var sawRealError: OSStatus?
        for useDP in [true, false] {
            let query = baseQuery(forAccount: account, useDataProtection: useDP)
            let status = SecItemDelete(query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement {
                continue
            }
            sawRealError = status
        }
        if let err = sawRealError {
            throw KeychainStoreError.unexpectedStatus(err)
        }
    }

    public func hasSecret(forAccount account: String) -> Bool {
        for useDP in [true, false] {
            var query = baseQuery(forAccount: account, useDataProtection: useDP)
            query[kSecReturnAttributes] = false
            query[kSecReturnData] = false
            query[kSecMatchLimit] = kSecMatchLimitOne
            let status = SecItemCopyMatching(query as CFDictionary, nil)
            if status == errSecSuccess {
                return true
            }
            if status != errSecItemNotFound && status != errSecMissingEntitlement {
                return false
            }
        }
        return false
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
