import Foundation

/// Persisted marker inside `<StorageRoot>/EmulatorData/<runtimeID>/.lar-configured.json`
/// tracking when Lar Games configured a runtime and under which app-settings signature.
public struct RuntimeConfigurationMarker: Codable, Sendable, Equatable {
    public static let filename = ".lar-configured.json"

    public let runtimeID: String
    public let configuredAt: Date
    public let settingsSignature: String
    public let configFiles: [String]
    /// Records whether Lar configured a `.managed` runtime or an explicitly opted-in `.systemApplication`.
    /// Optional for backward compatibility with older markers (which default to managed-only).
    public let configuredRuntimeSource: String?

    public init(
        runtimeID: String,
        configuredAt: Date = Date(),
        settingsSignature: String,
        configFiles: [String],
        configuredRuntimeSource: String? = RuntimeSource.managed.rawValue
    ) {
        self.runtimeID = runtimeID
        self.configuredAt = configuredAt
        self.settingsSignature = settingsSignature
        self.configFiles = configFiles
        self.configuredRuntimeSource = configuredRuntimeSource
    }

    public static func read(in directory: URL) -> RuntimeConfigurationMarker? {
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RuntimeConfigurationMarker.self, from: data)
    }

    public func write(in directory: URL, anchorRoot: URL) throws {
        let url = directory.appendingPathComponent(Self.filename, isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try ConfigFileWriter.writeAtomically(data, to: url, inside: anchorRoot)
    }
}

/// Safe, confinement-checked directory and file I/O helpers for runtime configurators and runners.
/// Ensures configurators and runners NEVER follow symlinks or write/delete outside `paths.dataRoot`.
public enum ConfigFileWriter: Sendable {
    public static func ensureStorageAvailable(_ paths: LarGamesPaths) throws {
        guard paths.isStorageRootAvailable else {
            throw RuntimeConfigurationError.storageRootUnavailable(
                "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
            )
        }
    }

    public static func isRealNonSymlinkEntry(at url: URL, fileManager fm: FileManager = .default) -> Bool {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return true }
        return (attrs[.type] as? FileAttributeType) != .typeSymbolicLink
    }

    /// Validates that `directory` (and every existing ancestor down from `anchorRoot`) is a real
    /// non-symlink directory strictly contained inside `anchorRoot`. Fails closed on symlink escapes
    /// without mutating the filesystem.
    public static func verifyContainedDirectory(_ directory: URL, inside anchorRoot: URL) throws {
        let fm = FileManager.default
        guard isRealNonSymlinkEntry(at: anchorRoot, fileManager: fm) else {
            throw RuntimeConfigurationError.unsafePath("Storage root cannot be a symbolic link.")
        }
        let canonicalAnchor = URL(fileURLWithPath: DurableFileIO.resolveDeepestExistingPath(anchorRoot.path), isDirectory: true).standardizedFileURL
        let stdTarget = directory.standardizedFileURL
        let anchorPath = canonicalAnchor.path
        let rawAnchorPath = anchorRoot.standardizedFileURL.path
        if stdTarget.path == rawAnchorPath || stdTarget.path == anchorPath {
            return
        }
        let rawPrefix = rawAnchorPath.hasSuffix("/") ? rawAnchorPath : rawAnchorPath + "/"
        let canPrefix = anchorPath.hasSuffix("/") ? anchorPath : anchorPath + "/"
        let relPath: String
        if stdTarget.path.hasPrefix(rawPrefix) {
            relPath = String(stdTarget.path.dropFirst(rawPrefix.count))
        } else if stdTarget.path.hasPrefix(canPrefix) {
            relPath = String(stdTarget.path.dropFirst(canPrefix.count))
        } else {
            throw RuntimeConfigurationError.unsafePath("Path escapes storage root: \(directory.path)")
        }

        var cursor = canonicalAnchor
        for comp in relPath.split(separator: "/") {
            let segment = String(comp)
            guard segment != "..", !segment.isEmpty else {
                throw RuntimeConfigurationError.unsafePath("Invalid path component in \(directory.path)")
            }
            cursor = cursor.appendingPathComponent(segment, isDirectory: true)
            if (try? fm.attributesOfItem(atPath: cursor.path)) != nil {
                guard isRealNonSymlinkEntry(at: cursor, fileManager: fm),
                      PathConfinement.isContained(cursor, inside: canonicalAnchor)
                else {
                    throw RuntimeConfigurationError.unsafePath("Symlink escape detected at \(cursor.path)")
                }
            }
        }
    }

    /// Creates `directory` strictly inside `anchorRoot`, rejecting any symlinked root, dangling symlink,
    /// or intermediate symlink escape.
    public static func ensureContainedDirectory(_ directory: URL, inside anchorRoot: URL) throws {
        let fm = FileManager.default
        // Check symlink BEFORE `fileExists` so dangling symlinks at `anchorRoot` are caught immediately!
        guard isRealNonSymlinkEntry(at: anchorRoot, fileManager: fm) else {
            throw RuntimeConfigurationError.unsafePath("Storage root cannot be a symbolic link.")
        }
        if !fm.fileExists(atPath: anchorRoot.path) {
            try fm.createDirectory(at: anchorRoot, withIntermediateDirectories: true)
        }

        let canonicalAnchor = anchorRoot.resolvingSymlinksInPath().standardizedFileURL
        let stdTarget = directory.standardizedFileURL
        let anchorPath = canonicalAnchor.path
        let rawAnchorPath = anchorRoot.standardizedFileURL.path
        if stdTarget.path == rawAnchorPath || stdTarget.path == anchorPath {
            return
        }
        let rawPrefix = rawAnchorPath.hasSuffix("/") ? rawAnchorPath : rawAnchorPath + "/"
        let canPrefix = anchorPath.hasSuffix("/") ? anchorPath : anchorPath + "/"
        let relPath: String
        if stdTarget.path.hasPrefix(rawPrefix) {
            relPath = String(stdTarget.path.dropFirst(rawPrefix.count))
        } else if stdTarget.path.hasPrefix(canPrefix) {
            relPath = String(stdTarget.path.dropFirst(canPrefix.count))
        } else {
            throw RuntimeConfigurationError.unsafePath("Configuration path escapes storage root: \(directory.path)")
        }

        var cursor = canonicalAnchor
        for comp in relPath.split(separator: "/") {
            let segment = String(comp)
            guard segment != "..", !segment.isEmpty else {
                throw RuntimeConfigurationError.unsafePath("Invalid path component in \(directory.path)")
            }
            cursor = cursor.appendingPathComponent(segment, isDirectory: true)
            if (try? fm.attributesOfItem(atPath: cursor.path)) != nil {
                guard isRealNonSymlinkEntry(at: cursor, fileManager: fm),
                      PathConfinement.isContained(cursor, inside: canonicalAnchor)
                else {
                    throw RuntimeConfigurationError.unsafePath("Symlink escape detected at \(cursor.path)")
                }
            } else {
                try fm.createDirectory(at: cursor, withIntermediateDirectories: false)
            }
        }
    }

    /// Writes `data` atomically to `fileURL`, ensuring `fileURL` and its parent directory are strictly
    /// contained inside `anchorRoot` and are not symlinks.
    public static func writeAtomically(_ data: Data, to fileURL: URL, inside anchorRoot: URL) throws {
        let fm = FileManager.default
        let parent = fileURL.deletingLastPathComponent()
        try ensureContainedDirectory(parent, inside: anchorRoot)

        let canonicalAnchor = anchorRoot.resolvingSymlinksInPath().standardizedFileURL
        if (try? fm.attributesOfItem(atPath: fileURL.path)) != nil {
            guard isRealNonSymlinkEntry(at: fileURL, fileManager: fm),
                  PathConfinement.isContained(fileURL, inside: canonicalAnchor)
            else {
                throw RuntimeConfigurationError.unsafePath("Refused to write through symlink at \(fileURL.path)")
            }
        }
        guard PathConfinement.isContained(parent, inside: canonicalAnchor) else {
            throw RuntimeConfigurationError.unsafePath("Config file parent escapes storage root: \(fileURL.path)")
        }
        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw RuntimeConfigurationError.writeFailed("Could not write \(fileURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    public static func writeTextAtomically(_ text: String, to fileURL: URL, inside anchorRoot: URL) throws {
        try writeAtomically(Data(text.utf8), to: fileURL, inside: anchorRoot)
    }

    /// Reads an existing UTF-8 config file strictly so corrupted or non-UTF-8 user configs are
    /// NEVER silently discarded and overwritten. Returns `nil` only when the file does not exist.
    public static func readExistingTextIfPresent(at fileURL: URL, inside anchorRoot: URL? = nil) throws -> String? {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: fileURL.path)) != nil else {
            return nil
        }
        guard isRealNonSymlinkEntry(at: fileURL, fileManager: fm) else {
            throw RuntimeConfigurationError.unsafePath("Refused to read through symlink at \(fileURL.path)")
        }
        if let anchorRoot {
            try verifyContainedDirectory(fileURL.deletingLastPathComponent(), inside: anchorRoot)
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw RuntimeConfigurationError.configReadFailed(
                "Could not read existing \(fileURL.lastPathComponent): \(error.localizedDescription). Refusing to overwrite it."
            )
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw RuntimeConfigurationError.configReadFailed(
                "Existing \(fileURL.lastPathComponent) isn't valid UTF-8 text. Refusing to overwrite user settings."
            )
        }
        return text
    }

    /// Returns `true` if `directory` exists and contains at least one meaningful file or subfolder
    /// (ignoring `.DS_Store`). Used to avoid silently isolating legacy emulators that already have saves.
    public static func directoryHasEntries(at directory: URL, fileManager fm: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        guard let entries = try? fm.contentsOfDirectory(atPath: directory.path) else {
            return false
        }
        return entries.contains { $0 != ".DS_Store" }
    }

    /// Verifies that deleting `target` cannot overlap any protected path (such as an explicitly placed Save Vault).
    public static func validateNoProtectedPathOverlap(for target: URL, protectedPaths: [URL]) throws {
        guard !protectedPaths.isEmpty else { return }
        let canonicalTarget = DurableFileIO.resolveDeepestExistingPath(target.standardizedFileURL.path)
        let targetPrefix = canonicalTarget.hasSuffix("/") ? canonicalTarget : canonicalTarget + "/"
        for protectedURL in protectedPaths {
            let canonicalProtected = DurableFileIO.resolveDeepestExistingPath(protectedURL.standardizedFileURL.path)
            let protectedPrefix = canonicalProtected.hasSuffix("/") ? canonicalProtected : canonicalProtected + "/"
            if canonicalProtected == canonicalTarget
                || canonicalProtected.hasPrefix(targetPrefix)
                || canonicalTarget.hasPrefix(protectedPrefix) {
                throw RuntimeConfigurationError.protectedPathOverlap(
                    "Refused to remove \(target.lastPathComponent) because a protected folder (\(protectedURL.lastPathComponent)) overlaps it. Move that folder first."
                )
            }
        }
    }

    /// Preflights managed data removal (storage availability, containment, and protected-path overlap)
    /// WITHOUT deleting anything, so callers can reject unsafe full uninstalls before deleting the runtime bundle.
    public static func preflightRemoveManagedDataDirectory(
        runtimeID: String,
        paths: LarGamesPaths,
        protectedPaths: [URL] = []
    ) throws {
        guard paths.isStorageRootAvailable else {
            throw RuntimeConfigurationError.storageRootUnavailable(
                "Your storage location isn't available. Reconnect the drive before removing managed data."
            )
        }
        let fm = FileManager.default
        let dataRoot = paths.dataRoot
        let emuRoot = paths.emulatorDataRootDirectory
        let target = paths.emulatorDataDirectory(for: runtimeID)
        guard (try? fm.attributesOfItem(atPath: target.path)) != nil else { return }
        guard isRealNonSymlinkEntry(at: dataRoot, fileManager: fm),
              isRealNonSymlinkEntry(at: emuRoot, fileManager: fm),
              isRealNonSymlinkEntry(at: target, fileManager: fm),
              PathConfinement.isContained(emuRoot, inside: dataRoot),
              PathConfinement.isContained(target, inside: emuRoot)
        else {
            throw RuntimeConfigurationError.unsafePath("Refused to delete managed data outside storage root.")
        }
        try validateNoProtectedPathOverlap(for: target, protectedPaths: protectedPaths)
    }

    /// Safely removes `<StorageRoot>/EmulatorData/<runtimeID>` when strictly contained inside `paths.dataRoot`
    /// and not overlapping any protected path (such as an explicitly placed Save Vault).
    public static func removeManagedDataDirectory(
        runtimeID: String,
        paths: LarGamesPaths,
        protectedPaths: [URL] = []
    ) throws {
        try preflightRemoveManagedDataDirectory(
            runtimeID: runtimeID,
            paths: paths,
            protectedPaths: protectedPaths
        )
        let fm = FileManager.default
        let target = paths.emulatorDataDirectory(for: runtimeID)
        guard (try? fm.attributesOfItem(atPath: target.path)) != nil else { return }
        try fm.removeItem(at: target)
    }

    /// Returns the subset of `paths` that currently exist on disk (call off-main-thread).
    public static func existingPaths(from paths: [String]) -> Set<String> {
        let fm = FileManager.default
        return Set(paths.filter { fm.fileExists(atPath: $0) })
    }

    /// Validates that a user-selected folder is mounted, writable, a real directory, and not a symlink.
    public static func validateStorageRootCandidate(_ url: URL) throws {
        let fm = FileManager.default
        guard isRealNonSymlinkEntry(at: url, fileManager: fm) else {
            throw RuntimeConfigurationError.unsafePath("Storage location cannot be a symbolic link. Choose a real folder.")
        }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
            guard isDir.boolValue else {
                throw RuntimeConfigurationError.unsafePath("Storage location must be a folder, not a file.")
            }
        } else {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        }
        guard fm.isWritableFile(atPath: url.path) else {
            throw RuntimeConfigurationError.writeFailed("The selected folder isn't writable. Choose another location.")
        }
    }

    /// Abbreviates paths for clean UI presentation.
    public static func displayPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - Structured Config File Mergers (Preserve User Keys!)

/// Section-aware INI editor preserving existing comments, sections, and unrelated user keys.
/// Updates the first matching key in a section and strips any duplicate stale occurrences of managed keys.
public enum INIFileEditor: Sendable {
    public struct SectionUpdates: Sendable, Equatable {
        public let section: String
        public let values: [(key: String, value: String)]

        public init(section: String, values: [(key: String, value: String)]) {
            self.section = section
            self.values = values
        }

        public static func == (lhs: SectionUpdates, rhs: SectionUpdates) -> Bool {
            lhs.section == rhs.section
                && lhs.values.count == rhs.values.count
                && zip(lhs.values, rhs.values).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        }
    }

    public static func merge(
        existing: String?,
        updates: [SectionUpdates],
        spacesAroundEquals: Bool = true
    ) -> String {
        let sep = spacesAroundEquals ? " = " : "="
        var lines = (existing ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }

        for update in updates {
            let pendingKeys = update.values
            let targetHeader = "[\(update.section)]"

            var sectionStart: Int? = lines.firstIndex {
                $0.trimmingCharacters(in: .whitespaces) == targetHeader
            }
            if sectionStart == nil {
                sectionStart = lines.firstIndex {
                    $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(targetHeader) == .orderedSame
                }
            }

            if let start = sectionStart {
                var sectionEnd = lines.count
                for idx in (start + 1)..<lines.count {
                    let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                        sectionEnd = idx
                        break
                    }
                }

                // Update first matching key and remove any duplicate stale entries for the same key.
                var remaining: [(key: String, value: String)] = []
                for pair in pendingKeys {
                    var matched = false
                    var duplicateIndices: [Int] = []
                    for idx in (start + 1)..<sectionEnd {
                        let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix(";") { continue }
                        if let eq = trimmed.firstIndex(of: "=") {
                            let existingKey = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
                            if existingKey.caseInsensitiveCompare(pair.key) == .orderedSame {
                                if !matched {
                                    lines[idx] = "\(pair.key)\(sep)\(pair.value)"
                                    matched = true
                                } else {
                                    duplicateIndices.append(idx)
                                }
                            }
                        }
                    }
                    for dupIdx in duplicateIndices.reversed() {
                        lines.remove(at: dupIdx)
                        sectionEnd -= 1
                    }
                    if !matched {
                        remaining.append(pair)
                    }
                }

                if !remaining.isEmpty {
                    var insertAt = sectionEnd
                    while insertAt > start + 1 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                        insertAt -= 1
                    }
                    let newLines = remaining.map { "\($0.key)\(sep)\($0.value)" }
                    lines.insert(contentsOf: newLines, at: insertAt)
                }
            } else {
                if !lines.isEmpty && !lines.last!.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.append("")
                }
                lines.append(targetHeader)
                for pair in pendingKeys {
                    lines.append("\(pair.key)\(sep)\(pair.value)")
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }
}

/// RetroArch `key = "value"` merger that writes managed keys at the top (honoring RetroArch's
/// first-key-wins parser) while preserving all user-defined keys below.
public enum RetroArchKeyValueEditor: Sendable {
    public static func merge(
        existing: String?,
        managedPairs: [(key: String, value: String)]
    ) -> String {
        let managedKeySet = Set(managedPairs.map { $0.key.lowercased() })
        var headerLines = managedPairs.map { pair -> String in
            let escaped = pair.value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "")
                .replacingOccurrences(of: "\r", with: "")
            return "\(pair.key) = \"\(escaped)\""
        }

        var preservedLines: [String] = []
        if let existing, !existing.isEmpty {
            for rawLine in existing.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let eq = trimmed.firstIndex(of: "=") {
                    let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                    if managedKeySet.contains(key) {
                        continue
                    }
                }
                preservedLines.append(line)
            }
        }

        while preservedLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            preservedLines.removeFirst()
        }
        while preservedLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            preservedLines.removeLast()
        }

        if !preservedLines.isEmpty {
            headerLines.append("")
            headerLines.append(contentsOf: preservedLines)
        }
        return headerLines.joined(separator: "\n") + "\n"
    }
}

/// Top-level JSON object merger preserving all existing keys.
public enum JSONConfigEditor: Sendable {
    public static func merge(existingData: Data?, updates: [String: Any]) throws -> Data {
        var root: [String: Any] = [:]
        if let existingData, !existingData.isEmpty,
           let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            root = parsed
        }
        for (key, value) in updates {
            root[key] = value
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }
}

/// Lightweight top-level YAML key merger preserving comments and unrelated keys (used for Vita3K `config.yml`).
public enum YAMLKeyEditor: Sendable {
    public static func merge(existing: String?, updates: [(key: String, yamlValue: String)]) -> String {
        var lines = (existing ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }

        for (key, yamlValue) in updates {
            let prefix = "\(key):"
            if let idx = lines.firstIndex(where: { line in
                !line.hasPrefix(" ") && !line.hasPrefix("\t") && line.hasPrefix(prefix)
            }) {
                lines[idx] = "\(key): \(yamlValue)"
            } else {
                lines.append("\(key): \(yamlValue)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Lightweight BML key updater for ares `settings.bml` preserving existing blocks.
public enum BMLConfigEditor: Sendable {
    public static func merge(existing: String?, sections: [(section: String, entries: [(key: String, value: String)])]) -> String {
        var lines = (existing ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }

        for (section, entries) in sections {
            if let start = lines.firstIndex(where: { $0 == section }) {
                var end = lines.count
                for idx in (start + 1)..<lines.count {
                    if !lines[idx].isEmpty && !lines[idx].hasPrefix(" ") && !lines[idx].hasPrefix("\t") {
                        end = idx
                        break
                    }
                }
                var missing: [(key: String, value: String)] = []
                for entry in entries {
                    var found = false
                    for idx in (start + 1)..<end {
                        let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                        if trimmed.hasPrefix("\(entry.key):") || trimmed == entry.key {
                            lines[idx] = "  \(entry.key): \(entry.value)"
                            found = true
                            break
                        }
                    }
                    if !found { missing.append(entry) }
                }
                if !missing.isEmpty {
                    let insertLines = missing.map { "  \($0.key): \($0.value)" }
                    lines.insert(contentsOf: insertLines, at: end)
                }
            } else {
                lines.append(section)
                for entry in entries {
                    lines.append("  \(entry.key): \(entry.value)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Lightweight TOML section merger for xemu `xemu.toml`.
public enum TOMLSectionEditor: Sendable {
    public static func merge(existing: String?, sections: [INIFileEditor.SectionUpdates]) -> String {
        INIFileEditor.merge(existing: existing, updates: sections, spacesAroundEquals: true)
    }

    public static func quote(_ string: String) -> String {
        let escaped = string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
