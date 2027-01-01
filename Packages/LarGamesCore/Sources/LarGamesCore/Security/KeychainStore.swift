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
    public static let steamAccessToken = "steam.access_token"
    public static let steamRefreshToken = "steam.refresh_token"
    public static let steamAccountName = "steam.account_name"
    public static let steamID64 = "steam.id64"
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

public enum SteamCredentialCoordinatorError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case keychainFailure(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidInput(msg): return msg
        case let .keychainFailure(msg): return msg
        }
    }
}

public struct SteamCredentialSnapshot: Sendable, Equatable {
    public let accessToken: String?
    public let refreshToken: String?
    public let webAPIKey: String?
    public let generation: UInt64
}

/// Serializes ALL Steam credential mutations (QR login, manual Web API key switch, sign-out, and
/// background token-refresh write-back) behind a single lock + monotonic generation counter so a
/// concurrent token refresh can NEVER write old tokens back into Keychain after sign-out or account switch.
public final class SteamCredentialCoordinator: @unchecked Sendable {
    private let secretStore: any SecretStore
    private let lock = NSLock()
    private var sessionGeneration: UInt64 = 0

    public init(secretStore: any SecretStore) {
        self.secretStore = secretStore
    }

    public func currentGeneration() -> UInt64 {
        lock.withLock { sessionGeneration }
    }

    public func snapshotCredentials() -> SteamCredentialSnapshot {
        lock.withLock {
            let access = (try? secretStore.secret(forAccount: KeychainAccount.steamAccessToken)).flatMap { $0.isEmpty ? nil : $0 }
            let refresh = (try? secretStore.secret(forAccount: KeychainAccount.steamRefreshToken)).flatMap { $0.isEmpty ? nil : $0 }
            let apiKey = (try? secretStore.secret(forAccount: KeychainAccount.steamWebAPIKey)).flatMap { $0.isEmpty ? nil : $0 }
            return SteamCredentialSnapshot(
                accessToken: access,
                refreshToken: refresh,
                webAPIKey: apiKey,
                generation: sessionGeneration
            )
        }
    }

    /// Atomically verifies `expectedGeneration` AND the stored `refreshToken` before writing refreshed
    /// tokens back to Keychain. Returns `false` (writing nothing) if sign-out, QR re-login, or API-key
    /// replacement occurred at any point since `snapshotCredentials()`.
    @discardableResult
    public func commitRefreshedTokens(
        accessToken: String,
        rotatedRefreshToken: String?,
        expectedRefreshToken: String,
        expectedGeneration: UInt64
    ) -> Bool {
        lock.withLock {
            guard sessionGeneration == expectedGeneration else { return false }
            let currentRefresh = try? secretStore.secret(forAccount: KeychainAccount.steamRefreshToken)
            guard currentRefresh == expectedRefreshToken else { return false }
            try? secretStore.setSecret(accessToken, forAccount: KeychainAccount.steamAccessToken)
            if let rotatedRefreshToken, !rotatedRefreshToken.isEmpty {
                try? secretStore.setSecret(rotatedRefreshToken, forAccount: KeychainAccount.steamRefreshToken)
            }
            return true
        }
    }

    /// Atomically stores a Steam QR session (rolling back all written items on any Keychain failure)
    /// and advances `sessionGeneration` so any in-flight refresh from a prior session cannot overwrite it.
    public func saveQRSession(
        steamID64: String,
        accountName: String,
        accessToken: String,
        refreshToken: String
    ) throws {
        let entries: [(String, String)] = [
            (KeychainAccount.steamID64, steamID64.trimmingCharacters(in: .whitespacesAndNewlines)),
            (KeychainAccount.steamAccountName, accountName.trimmingCharacters(in: .whitespacesAndNewlines)),
            (KeychainAccount.steamAccessToken, accessToken.trimmingCharacters(in: .whitespacesAndNewlines)),
            (KeychainAccount.steamRefreshToken, refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        guard entries.allSatisfy({ !$0.1.isEmpty }) else {
            throw SteamCredentialCoordinatorError.invalidInput("All Steam QR credential fields are required.")
        }
        try lock.withLock {
            var priorValues: [(String, String?)] = []
            for (account, _) in entries {
                priorValues.append((account, try secretStore.secret(forAccount: account)))
            }
            var written: [String] = []
            do {
                for (account, value) in entries {
                    try secretStore.setSecret(value, forAccount: account)
                    written.append(account)
                }
                sessionGeneration &+= 1
            } catch {
                for (account, prior) in priorValues where written.contains(account) {
                    if let prior {
                        try? secretStore.setSecret(prior, forAccount: account)
                    } else {
                        try? secretStore.deleteSecret(forAccount: account)
                    }
                }
                throw SteamCredentialCoordinatorError.keychainFailure(error.localizedDescription)
            }
        }
    }

    /// Atomically clears stale Steam QR tokens AND saves `[steamID64, steamWebAPIKey]`.
    /// If ANY deletion or write fails, restores all prior values and throws so stale QR tokens can
    /// never remain active ahead of the Web API key.
    public func saveWebAPIKeySession(steamID64: String, apiKey: String) throws {
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedKey.isEmpty else {
            throw SteamCredentialCoordinatorError.invalidInput("Enter both your SteamID64 and Steam Web API key.")
        }
        let qrAccounts = [
            KeychainAccount.steamAccessToken,
            KeychainAccount.steamRefreshToken,
            KeychainAccount.steamAccountName,
        ]
        let allAccounts = qrAccounts + [KeychainAccount.steamID64, KeychainAccount.steamWebAPIKey]
        try lock.withLock {
            var priorValues: [(String, String?)] = []
            do {
                for account in allAccounts {
                    priorValues.append((account, try secretStore.secret(forAccount: account)))
                }
            } catch {
                throw SteamCredentialCoordinatorError.keychainFailure(
                    "Could not read existing Steam Keychain items: \(error.localizedDescription)"
                )
            }

            func rollbackAll() {
                for (account, prior) in priorValues {
                    if let prior {
                        try? secretStore.setSecret(prior, forAccount: account)
                    } else {
                        try? secretStore.deleteSecret(forAccount: account)
                    }
                }
            }

            var deleteErrors: [String] = []
            for account in qrAccounts {
                do {
                    try secretStore.deleteSecret(forAccount: account)
                } catch {
                    deleteErrors.append("\(account): \(error.localizedDescription)")
                }
            }
            if !deleteErrors.isEmpty {
                rollbackAll()
                throw SteamCredentialCoordinatorError.keychainFailure(
                    "Could not clear previous Steam QR session from Keychain: \(deleteErrors.joined(separator: "; "))"
                )
            }

            do {
                try secretStore.setSecret(trimmedID, forAccount: KeychainAccount.steamID64)
                try secretStore.setSecret(trimmedKey, forAccount: KeychainAccount.steamWebAPIKey)
                sessionGeneration &+= 1
            } catch {
                rollbackAll()
                throw SteamCredentialCoordinatorError.keychainFailure(
                    "Could not store Steam Web API key in Keychain: \(error.localizedDescription)"
                )
            }
        }
    }

    /// Advances `sessionGeneration` immediately (invalidating any in-flight refresh write-back) and
    /// attempts to delete every Steam Keychain item, throwing a combined error if any deletion fails.
    public func signOutSteam() throws {
        let accounts = [
            KeychainAccount.steamAccessToken,
            KeychainAccount.steamRefreshToken,
            KeychainAccount.steamAccountName,
            KeychainAccount.steamID64,
            KeychainAccount.steamWebAPIKey,
        ]
        try lock.withLock {
            sessionGeneration &+= 1
            var failures: [String] = []
            for account in accounts {
                do {
                    try secretStore.deleteSecret(forAccount: account)
                } catch {
                    failures.append("\(account): \(error.localizedDescription)")
                }
            }
            if !failures.isEmpty {
                throw SteamCredentialCoordinatorError.keychainFailure(failures.joined(separator: "; "))
            }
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
