import CryptoKit
import Foundation
import IOKit
import LocalAuthentication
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
    case unreadableVault(OSStatus)
    case corruptedVaultData

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus:
            return "Couldn't access saved sign-in storage."
        case .invalidUTF8Data:
            return "Couldn't read saved sign-in data."
        case .unreadableVault:
            return "Saved sign-in storage is currently locked. Existing sign-ins were kept intact."
        case .corruptedVaultData:
            return "Couldn't read saved sign-in data. Existing sign-ins were kept intact."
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
            throw SteamCredentialCoordinatorError.invalidInput("Couldn't save your Steam sign-in. Try signing in again.")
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
                    "Couldn't read your saved Steam sign-in data from Keychain."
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

            var deleteFailed = false
            for account in qrAccounts {
                do {
                    try secretStore.deleteSecret(forAccount: account)
                } catch {
                    deleteFailed = true
                }
            }
            if deleteFailed {
                rollbackAll()
                throw SteamCredentialCoordinatorError.keychainFailure(
                    "Couldn't replace your previous Steam sign-in in Keychain."
                )
            }

            do {
                try secretStore.setSecret(trimmedID, forAccount: KeychainAccount.steamID64)
                try secretStore.setSecret(trimmedKey, forAccount: KeychainAccount.steamWebAPIKey)
                sessionGeneration &+= 1
            } catch {
                rollbackAll()
                throw SteamCredentialCoordinatorError.keychainFailure(
                    "Couldn't save your Steam Web API key in Keychain."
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

/// Low-level Keychain operations abstracted so `KeychainStore` can be deterministically tested
/// for legacy migration, unreadable/locked vaults (`errSecInteractionNotAllowed`), and corrupted JSON
/// without mutating the developer's real macOS Keychain.
public protocol KeychainBackend: Sendable {
    func isDataProtectionAvailable(service: String, probeAccount: String) -> Bool
    func readRawItem(service: String, account: String, useDataProtection: Bool) throws -> String?
    func writeRawItem(_ data: Data, service: String, account: String, useDataProtection: Bool) throws
    func deleteRawItem(service: String, account: String, useDataProtection: Bool) throws
}

public struct SystemKeychainBackend: KeychainBackend, Sendable {
    public init() {}

    private func baseQuery(service: String, account: String, useDataProtection: Bool) -> [CFString: Any] {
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

    private func nonInteractiveContext() -> LAContext {
        let ctx = LAContext()
        ctx.interactionNotAllowed = true
        return ctx
    }

    private func hasDataProtectionEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        if let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String],
           !groups.isEmpty {
            return true
        }
        if let appID = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String,
           !appID.isEmpty {
            return true
        }
        return false
    }

    public func isDataProtectionAvailable(service: String, probeAccount: String) -> Bool {
        // On macOS, a Developer ID app without a provisioning profile / `keychain-access-groups`
        // gets `errSecItemNotFound` (-25300) from `SecItemCopyMatching` but `errSecMissingEntitlement`
        // (-34018) on `SecItemAdd`. Check actual process entitlements first so unentitled builds use
        // the standard Login Keychain cleanly without ever hitting -34018.
        guard hasDataProtectionEntitlement() else {
            return false
        }
        var query = baseQuery(service: service, account: probeAccount, useDataProtection: true)
        query[kSecReturnAttributes] = false
        query[kSecReturnData] = false
        query[kSecMatchLimit] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status != errSecMissingEntitlement
    }

    public func readRawItem(service: String, account: String, useDataProtection: Bool) throws -> String? {
        var query = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        if !useDataProtection {
            query[kSecUseAuthenticationContext] = nonInteractiveContext()
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, let string = String(data: data, encoding: .utf8) else {
                throw KeychainStoreError.invalidUTF8Data
            }
            return string
        }
        if status == errSecItemNotFound {
            return nil
        }
        if status == errSecInteractionNotAllowed {
            throw KeychainStoreError.unreadableVault(status)
        }
        throw KeychainStoreError.unexpectedStatus(status)
    }

    public func writeRawItem(_ data: Data, service: String, account: String, useDataProtection: Bool) throws {
        var query = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
        if !useDataProtection {
            query[kSecUseAuthenticationContext] = nonInteractiveContext()
        }
        var attributes: [CFString: Any] = [kSecValueData: data]
        if useDataProtection {
            attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
            addQuery[kSecValueData] = data
            if useDataProtection {
                addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            } else {
                addQuery[kSecUseAuthenticationContext] = nonInteractiveContext()
            }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecInteractionNotAllowed {
                throw KeychainStoreError.unreadableVault(addStatus)
            }
            guard addStatus == errSecSuccess else {
                throw KeychainStoreError.unexpectedStatus(addStatus)
            }
            return
        }
        if updateStatus == errSecInteractionNotAllowed {
            throw KeychainStoreError.unreadableVault(updateStatus)
        }
        throw KeychainStoreError.unexpectedStatus(updateStatus)
    }

    public func deleteRawItem(service: String, account: String, useDataProtection: Bool) throws {
        let query = baseQuery(service: service, account: account, useDataProtection: useDataProtection)
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound || status == errSecMissingEntitlement {
            return
        }
        throw KeychainStoreError.unexpectedStatus(status)
    }
}

/// Native macOS Keychain store scoped strictly to `works.lar.games`.
/// Consolidates all secrets into a SINGLE Keychain vault item (`vault.v1`) cached in RAM so app startup
/// performs at most ONE Keychain read instead of 15+ separate prompts, while transparently migrating any
/// readable legacy per-account Keychain items on first load within the active Keychain tier.
/// Prefers the macOS Data Protection Keychain (`kSecUseDataProtectionKeychain: true` with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) on signed/entitled builds, and falls back
/// cleanly to the standard login Keychain with non-interactive `LAContext` when `errSecMissingEntitlement`
/// occurs on unsigned local builds.
/// Never treats an unreadable (`errSecInteractionNotAllowed`) or corrupted `vault.v1` as an empty vault
/// so existing credentials can never be accidentally overwritten.
public final class KeychainStore: SecretStore, @unchecked Sendable {
    public let service: String
    public static let vaultAccount = "vault.v1"
    public static let legacyAccounts: [String] = [
        KeychainAccount.steamGridDBAPIKey,
        KeychainAccount.screenScraperDevID,
        KeychainAccount.screenScraperDevPassword,
        KeychainAccount.screenScraperUsername,
        KeychainAccount.screenScraperPassword,
        KeychainAccount.igdbClientID,
        KeychainAccount.igdbClientSecret,
        KeychainAccount.steamWebAPIKey,
        KeychainAccount.steamAccessToken,
        KeychainAccount.steamRefreshToken,
        KeychainAccount.steamAccountName,
        KeychainAccount.steamID64,
        KeychainAccount.retroAchievementsUsername,
        KeychainAccount.retroAchievementsWebAPIKey,
        KeychainAccount.retroAchievementsToken,
    ]

    private let backend: any KeychainBackend
    private let lock = NSLock()
    private var cachedVault: [String: String]?
    private var dataProtectionSupported: Bool?

    public init(service: String = "works.lar.games", backend: any KeychainBackend = SystemKeychainBackend()) {
        self.service = service
        self.backend = backend
    }

    private func isDataProtectionAvailableLocked() -> Bool {
        if let known = dataProtectionSupported { return known }
        let supported = backend.isDataProtectionAvailable(service: service, probeAccount: Self.vaultAccount)
        dataProtectionSupported = supported
        return supported
    }

    /// Loads the single `vault.v1` JSON dictionary (caching in RAM so startup performs at most one
    /// Keychain read). If `vault.v1` does not exist yet, silently migrates any readable legacy per-account
    /// items inside the same Keychain tier (using non-interactive access on Login Keychain so `SecurityAgent`
    /// never prompts). Automatically downgrades to the Login Keychain if a Data Protection Keychain call
    /// throws `errSecMissingEntitlement` (-34018). Throws on locked/unreadable or corrupted `vault.v1`
    /// instead of caching an empty vault.
    private func loadVaultLocked() throws -> [String: String] {
        if let cachedVault {
            return cachedVault
        }
        let useDP = isDataProtectionAvailableLocked()
        do {
            return try loadVaultLocked(useDataProtection: useDP)
        } catch KeychainStoreError.unexpectedStatus(errSecMissingEntitlement) where useDP {
            dataProtectionSupported = false
            return try loadVaultLocked(useDataProtection: false)
        }
    }

    private func loadVaultLocked(useDataProtection useDP: Bool) throws -> [String: String] {
        if let rawJSON = try backend.readRawItem(service: service, account: Self.vaultAccount, useDataProtection: useDP) {
            guard let data = rawJSON.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
                throw KeychainStoreError.corruptedVaultData
            }
            cachedVault = decoded
            return decoded
        }

        // `vault.v1` does not exist yet: transparently migrate any readable legacy per-account items
        // inside the active Keychain tier without triggering interactive SecurityAgent dialogs.
        var migrated: [String: String] = [:]
        var migratedAccounts: [String] = []
        for account in Self.legacyAccounts {
            do {
                if let value = try backend.readRawItem(service: service, account: account, useDataProtection: useDP),
                   !value.isEmpty {
                    migrated[account] = value
                    migratedAccounts.append(account)
                }
            } catch KeychainStoreError.unreadableVault {
                // Skip locked legacy ad-hoc items without prompting or failing startup.
                continue
            } catch KeychainStoreError.unexpectedStatus(errSecMissingEntitlement) where useDP {
                throw KeychainStoreError.unexpectedStatus(errSecMissingEntitlement)
            } catch {
                continue
            }
        }

        if !migrated.isEmpty {
            let encoded = try JSONEncoder().encode(migrated)
            try backend.writeRawItem(encoded, service: service, account: Self.vaultAccount, useDataProtection: useDP)
            for account in migratedAccounts {
                try? backend.deleteRawItem(service: service, account: account, useDataProtection: useDP)
            }
            cachedVault = migrated
            return migrated
        }

        // If Data Protection Keychain has no vault yet, check the Login Keychain (non-interactively)
        // in case credentials were previously stored there (e.g. after a -34018 fallback or build tier switch).
        if useDP {
            if let fallbackJSON = try? backend.readRawItem(
                service: service,
                account: Self.vaultAccount,
                useDataProtection: false
            ),
               let data = fallbackJSON.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([String: String].self, from: data),
               !decoded.isEmpty {
                do {
                    let encoded = try JSONEncoder().encode(decoded)
                    try backend.writeRawItem(encoded, service: service, account: Self.vaultAccount, useDataProtection: true)
                    cachedVault = decoded
                    return decoded
                } catch KeychainStoreError.unexpectedStatus(errSecMissingEntitlement) {
                    dataProtectionSupported = false
                    cachedVault = decoded
                    return decoded
                } catch {
                    cachedVault = decoded
                    return decoded
                }
            }
        }

        cachedVault = [:]
        return [:]
    }

    private func saveVaultLocked(_ vault: [String: String]) throws {
        let useDP = isDataProtectionAvailableLocked()
        do {
            try saveVaultLocked(vault, useDataProtection: useDP)
        } catch KeychainStoreError.unexpectedStatus(errSecMissingEntitlement) where useDP {
            dataProtectionSupported = false
            try saveVaultLocked(vault, useDataProtection: false)
        }
    }

    private func saveVaultLocked(_ vault: [String: String], useDataProtection useDP: Bool) throws {
        if vault.isEmpty {
            try backend.deleteRawItem(service: service, account: Self.vaultAccount, useDataProtection: useDP)
            cachedVault = [:]
            return
        }
        let encoded = try JSONEncoder().encode(vault)
        try backend.writeRawItem(encoded, service: service, account: Self.vaultAccount, useDataProtection: useDP)
        cachedVault = vault
    }

    public func setSecret(_ value: String, forAccount account: String) throws {
        try lock.withLock {
            var vault = try loadVaultLocked()
            vault[account] = value
            try saveVaultLocked(vault)
        }
    }

    public func secret(forAccount account: String) throws -> String? {
        try lock.withLock {
            let vault = try loadVaultLocked()
            return vault[account]
        }
    }

    public func deleteSecret(forAccount account: String) throws {
        try lock.withLock {
            var vault = try loadVaultLocked()
            if vault.removeValue(forKey: account) != nil {
                try saveVaultLocked(vault)
            }
            // Also clean up any stray legacy item in the active tier if present.
            let useDP = isDataProtectionAvailableLocked()
            try? backend.deleteRawItem(service: service, account: account, useDataProtection: useDP)
        }
    }

    public func hasSecret(forAccount account: String) -> Bool {
        lock.withLock {
            guard let vault = try? loadVaultLocked(), let value = vault[account] else {
                return false
            }
            return !value.isEmpty
        }
    }
}

/// App-private AES-256-GCM encrypted credential store inside `~/Library/Application Support/Lar Games/Auth/`
/// (`0700` directory, `0600` files).
///
/// Deliberately avoids macOS's legacy Login Keychain (`SecItem*` without a Data Protection provisioning
/// profile) so Developer ID builds and Sparkle updates NEVER trigger macOS Keychain password prompts
/// (`SecurityAgent`), while still keeping all tokens encrypted at rest (bound to a per-install random key
/// mixed with the Mac's hardware `IOPlatformUUID` via `HKDF<SHA256>`).
public final class LocalEncryptedSecretStore: SecretStore, @unchecked Sendable {
    public let directoryURL: URL
    public let vaultURL: URL
    public let keyURL: URL

    private let lock = NSLock()
    private var cachedVault: [String: String]?

    public init(directory: URL) {
        self.directoryURL = directory
        self.vaultURL = directory.appendingPathComponent("vault.enc", isDirectory: false)
        self.keyURL = directory.appendingPathComponent("device.key", isDirectory: false)
    }

    private static func machineUUIDData() -> Data {
        let matching = IOServiceMatching("IOPlatformExpertDevice")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        if service != 0 {
            defer { IOObjectRelease(service) }
            if let uuid = IORegistryEntryCreateCFProperty(
                service,
                kIOPlatformUUIDKey as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !uuid.isEmpty {
                return Data(uuid.utf8)
            }
        }
        return Data("works.lar.games.fallback-host".utf8)
    }

    private func ensureDirectoryLocked() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try fm.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }
    }

    private func loadOrCreateSymmetricKeyLocked(createIfMissing: Bool) throws -> SymmetricKey? {
        let fm = FileManager.default
        let rawKeyData: Data
        if fm.fileExists(atPath: keyURL.path) {
            rawKeyData = try Data(contentsOf: keyURL)
            guard rawKeyData.count == 32 else {
                throw KeychainStoreError.corruptedVaultData
            }
        } else {
            guard createIfMissing else { return nil }
            try ensureDirectoryLocked()
            let generated = SymmetricKey(size: .bits256)
            rawKeyData = generated.withUnsafeBytes { Data($0) }
            try writeFile0600(rawKeyData, to: keyURL)
        }

        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: rawKeyData),
            salt: Data("works.lar.games.local-vault.v1".utf8),
            info: Self.machineUUIDData(),
            outputByteCount: 32
        )
    }

    private func writeFile0600(_ data: Data, to destination: URL) throws {
        try ensureDirectoryLocked()
        let tmpURL = directoryURL.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw KeychainStoreError.unexpectedStatus(OSStatus(errno))
        }
        var writeFailed = false
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var offset = 0
            while offset < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuf.count - offset)
                if n <= 0 {
                    if errno == EINTR { continue }
                    writeFailed = true
                    break
                }
                offset += n
            }
        }
        _ = fsync(fd)
        _ = close(fd)
        if writeFailed {
            try? FileManager.default.removeItem(at: tmpURL)
            throw KeychainStoreError.unexpectedStatus(OSStatus(errno))
        }
        _ = chmod(tmpURL.path, 0o600)
        if rename(tmpURL.path, destination.path) != 0 {
            let err = errno
            try? FileManager.default.removeItem(at: tmpURL)
            throw KeychainStoreError.unexpectedStatus(OSStatus(err))
        }
    }

    private func loadVaultLocked() throws -> [String: String] {
        if let cachedVault {
            return cachedVault
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: vaultURL.path) else {
            cachedVault = [:]
            return [:]
        }
        guard let key = try loadOrCreateSymmetricKeyLocked(createIfMissing: false) else {
            throw KeychainStoreError.corruptedVaultData
        }
        let ciphertext = try Data(contentsOf: vaultURL)
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
            let plaintext = try AES.GCM.open(sealedBox, using: key)
            let decoded = try JSONDecoder().decode([String: String].self, from: plaintext)
            cachedVault = decoded
            return decoded
        } catch {
            throw KeychainStoreError.corruptedVaultData
        }
    }

    private func saveVaultLocked(_ vault: [String: String]) throws {
        let fm = FileManager.default
        if vault.isEmpty {
            if fm.fileExists(atPath: vaultURL.path) {
                try fm.removeItem(at: vaultURL)
            }
            cachedVault = [:]
            return
        }
        guard let key = try loadOrCreateSymmetricKeyLocked(createIfMissing: true) else {
            throw KeychainStoreError.corruptedVaultData
        }
        let plaintext = try JSONEncoder().encode(vault)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealed.combined else {
            throw KeychainStoreError.corruptedVaultData
        }
        try writeFile0600(combined, to: vaultURL)
        cachedVault = vault
    }

    public func setSecret(_ value: String, forAccount account: String) throws {
        try lock.withLock {
            var vault = try loadVaultLocked()
            vault[account] = value
            try saveVaultLocked(vault)
        }
    }

    public func secret(forAccount account: String) throws -> String? {
        try lock.withLock {
            let vault = try loadVaultLocked()
            return vault[account]
        }
    }

    public func deleteSecret(forAccount account: String) throws {
        try lock.withLock {
            var vault = try loadVaultLocked()
            if vault.removeValue(forKey: account) != nil {
                try saveVaultLocked(vault)
            }
        }
    }

    public func hasSecret(forAccount account: String) -> Bool {
        lock.withLock {
            guard let vault = try? loadVaultLocked(), let value = vault[account] else {
                return false
            }
            return !value.isEmpty
        }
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
