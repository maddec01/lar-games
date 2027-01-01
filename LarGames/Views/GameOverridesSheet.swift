import LarGamesCore
import SwiftUI

/// Unobtrusive power-user override sheet tucked cleanly behind Game Detail.
/// Preserves argument boundaries (one argument per line), validates environment syntax,
/// dynamically targets the installation matching the active build selection, and commits
/// override + local paths atomically.
struct GameOverridesSheet: View {
    let libraryGame: LibraryGame
    let globalDisplayPolicy: DisplayPolicy
    let onSave: (GameOverride, String?, String?, String?) async -> String?
    let onReset: (String?) async -> String?

    @Environment(\.dismiss) private var dismiss

    @State private var preferredBuild: PreferredBuild
    @State private var useCustomRunner: Bool
    @State private var runnerID: RunnerID
    @State private var useCustomDisplayPolicy: Bool
    @State private var displayPolicy: DisplayPolicy
    @State private var launchArgsText: String
    @State private var envVarsText: String
    @State private var customSavePathsText: String
    @State private var customExecutablePath: String
    @State private var winePrefixPath: String
    @State private var isSaving = false
    @State private var saveError: String?

    init(
        libraryGame: LibraryGame,
        globalDisplayPolicy: DisplayPolicy,
        onSave: @escaping (GameOverride, String?, String?, String?) async -> String?,
        onReset: @escaping (String?) async -> String?
    ) {
        self.libraryGame = libraryGame
        self.globalDisplayPolicy = globalDisplayPolicy
        self.onSave = onSave
        self.onReset = onReset

        let ov = libraryGame.override
        let initialBuild = ov?.preferredBuild ?? libraryGame.game.preferredBuild
        let targetInst = libraryGame.installation(for: initialBuild)

        _preferredBuild = State(initialValue: initialBuild)
        _useCustomRunner = State(initialValue: ov?.runnerID != nil)
        _runnerID = State(initialValue: ov?.runnerID ?? .nativeMacOS)
        _useCustomDisplayPolicy = State(initialValue: ov?.displayPolicy != nil)
        _displayPolicy = State(initialValue: ov?.displayPolicy ?? globalDisplayPolicy)
        _launchArgsText = State(initialValue: (ov?.launchArgs ?? []).joined(separator: "\n"))
        _envVarsText = State(
            initialValue: (ov?.envVars ?? [:])
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "\n")
        )
        _customSavePathsText = State(initialValue: (ov?.customSavePaths ?? []).joined(separator: "\n"))
        _customExecutablePath = State(initialValue: targetInst?.customExecutablePath ?? "")
        _winePrefixPath = State(initialValue: targetInst?.winePrefixPath ?? "")
    }

    private var targetInstallation: GameInstallation? {
        libraryGame.installation(for: preferredBuild)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                PlatformGlyphView(system: libraryGame.game.platformSystem, size: 18)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(libraryGame.game.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(libraryGame.game.platformSystem.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset to Defaults") {
                    Task { await performReset() }
                }
                .disabled(isSaving)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            if let saveError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(saveError)
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }

            Form {
                Section("Version & Runner") {
                    if !libraryGame.game.platformSystem.isEmulated {
                        Picker("Preferred Version", selection: $preferredBuild) {
                            ForEach(PreferredBuild.allCases) { build in
                                Text(build.title).tag(build)
                            }
                        }
                        .onChange(of: preferredBuild) { _, newBuild in
                            let inst = libraryGame.installation(for: newBuild)
                            customExecutablePath = inst?.customExecutablePath ?? ""
                            winePrefixPath = inst?.winePrefixPath ?? ""
                        }
                    }

                    Toggle("Use Custom Runner", isOn: $useCustomRunner)
                    if useCustomRunner {
                        Picker("Runner", selection: $runnerID) {
                            ForEach(RunnerID.allCases) { runner in
                                Text(runner.displayName).tag(runner)
                            }
                        }
                    }
                }

                Section("Display Mode") {
                    Toggle(isOn: $useCustomDisplayPolicy) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use Custom Display Mode")
                            Text("Default: \(globalDisplayPolicy.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if useCustomDisplayPolicy {
                        Picker("Display Mode", selection: $displayPolicy) {
                            ForEach(DisplayPolicy.allCases) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                    }
                }

                Section("Launch Arguments & Environment") {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Launch Arguments — one per line")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $launchArgsText)
                            .font(.system(.caption, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(5)
                            .frame(height: 58)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Environment Variables — KEY=VALUE per line")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $envVarsText)
                            .font(.system(.caption, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(5)
                            .frame(height: 64)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                    }
                }

                Section("Save Locations") {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Custom Save Locations — one folder per line. Use folders dedicated to this game; restoring a snapshot can remove files added later.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextEditor(text: $customSavePathsText)
                            .font(.system(.caption, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .padding(5)
                            .frame(height: 56)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                    }
                }

                if let target = targetInstallation {
                    Section("Local Paths (This Mac Only)") {
                        TextField("Custom Executable Path", text: $customExecutablePath)
                        if target.buildVariant == .windows {
                            TextField("Custom Wine Prefix Path", text: $winePrefixPath)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack(spacing: 10) {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .disabled(isSaving)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { await performSave() }
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .disabled(isSaving)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 640)
    }

    private func performSave() async {
        saveError = nil

        let args = launchArgsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var env: [String: String] = [:]
        for line in envVarsText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard let eq = trimmed.firstIndex(of: "=") else {
                saveError = "Invalid environment variable line \"\(trimmed)\" — expected KEY=VALUE."
                return
            }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(where: \.isWhitespace) else {
                saveError = "Invalid environment variable key in \"\(trimmed)\"."
                return
            }
            do {
                try EnvironmentAllowlist.validate(key: key, value: val)
            } catch {
                saveError = error.localizedDescription
                return
            }
            env[key] = val
        }

        isSaving = true
        defer { isSaving = false }

        let savePaths = customSavePathsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        let existing = libraryGame.override
        let updated = GameOverride(
            id: existing?.id ?? UUID().uuidString.lowercased(),
            syncID: existing?.syncID ?? UUID().uuidString.lowercased(),
            gameID: libraryGame.game.id,
            preferredBuild: preferredBuild == .auto ? nil : preferredBuild,
            runnerID: useCustomRunner ? runnerID : nil,
            displayPolicy: useCustomDisplayPolicy ? displayPolicy : nil,
            launchArgs: args,
            envVars: env,
            customSavePaths: savePaths
        )

        let error = await onSave(
            updated,
            targetInstallation?.id,
            customExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines),
            winePrefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if let error {
            saveError = error
        } else {
            dismiss()
        }
    }

    private func performReset() async {
        isSaving = true
        saveError = nil
        defer { isSaving = false }

        // Pass `nil` so Reset to Defaults clears machine-local custom paths across all builds of this game.
        let error = await onReset(nil)
        if let error {
            saveError = error
        } else {
            dismiss()
        }
    }
}
