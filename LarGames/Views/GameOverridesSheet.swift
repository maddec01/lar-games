import LarGamesCore
import SwiftUI

/// Unobtrusive power-user override sheet tucked cleanly behind Game Detail.
struct GameOverridesSheet: View {
    let libraryGame: LibraryGame
    let globalDisplayPolicy: DisplayPolicy
    let onSave: (GameOverride, String?, String?, String?) -> Void
    let onReset: () -> Void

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

    init(
        libraryGame: LibraryGame,
        globalDisplayPolicy: DisplayPolicy,
        onSave: @escaping (GameOverride, String?, String?, String?) -> Void,
        onReset: @escaping () -> Void
    ) {
        self.libraryGame = libraryGame
        self.globalDisplayPolicy = globalDisplayPolicy
        self.onSave = onSave
        self.onReset = onReset

        let ov = libraryGame.override
        let primary = libraryGame.primaryInstallation

        _preferredBuild = State(initialValue: ov?.preferredBuild ?? libraryGame.game.preferredBuild)
        _useCustomRunner = State(initialValue: ov?.runnerID != nil)
        _runnerID = State(initialValue: ov?.runnerID ?? .nativeMacOS)
        _useCustomDisplayPolicy = State(initialValue: ov?.displayPolicy != nil)
        _displayPolicy = State(initialValue: ov?.displayPolicy ?? globalDisplayPolicy)
        _launchArgsText = State(initialValue: (ov?.launchArgs ?? []).joined(separator: " "))
        _envVarsText = State(
            initialValue: (ov?.envVars ?? [:])
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "\n")
        )
        _customSavePathsText = State(initialValue: (ov?.customSavePaths ?? []).joined(separator: "\n"))
        _customExecutablePath = State(initialValue: primary?.customExecutablePath ?? "")
        _winePrefixPath = State(initialValue: primary?.winePrefixPath ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Game Options")
                        .font(.headline)
                    Text(libraryGame.game.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset to Defaults") {
                    onReset()
                    dismiss()
                }
                .controlSize(.small)
            }
            .padding(16)

            Divider()

            Form {
                Section("Build & Runner") {
                    if !libraryGame.game.platformSystem.isEmulated {
                        Picker("Build Preference", selection: $preferredBuild) {
                            ForEach(PreferredBuild.allCases) { build in
                                Text(build.title).tag(build)
                            }
                        }
                    }

                    Toggle("Override Runner", isOn: $useCustomRunner)
                    if useCustomRunner {
                        Picker("Runner", selection: $runnerID) {
                            ForEach(RunnerID.allCases) { runner in
                                Text(runner.displayName).tag(runner)
                            }
                        }
                    }
                }

                Section("Display Policy") {
                    Toggle("Override Global Display Mode (\(globalDisplayPolicy.title))", isOn: $useCustomDisplayPolicy)
                    if useCustomDisplayPolicy {
                        Picker("Display Mode", selection: $displayPolicy) {
                            ForEach(DisplayPolicy.allCases) { policy in
                                Text(policy.title).tag(policy)
                            }
                        }
                    }
                }

                Section("Launch Arguments & Environment") {
                    TextField("Arguments (space-separated)", text: $launchArgsText)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Allowlisted Environment Variables (KEY=VALUE per line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $envVarsText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(height: 68)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                    }
                }

                Section("Save Vault Paths") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Custom Save Paths (one per line)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextEditor(text: $customSavePathsText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(height: 56)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                    }
                }

                if libraryGame.primaryInstallation != nil {
                    Section("Local Paths (This Mac Only)") {
                        TextField("Custom Executable Path", text: $customExecutablePath)
                        if libraryGame.primaryInstallation?.buildVariant == .windows {
                            TextField("Custom Wine Prefix Path", text: $winePrefixPath)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Options") {
                    let args = launchArgsText
                        .split(whereSeparator: \.isWhitespace)
                        .map(String.init)
                    var env: [String: String] = [:]
                    for line in envVarsText.split(whereSeparator: \.isNewline) {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard let eq = trimmed.firstIndex(of: "=") else { continue }
                        let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                        let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                        if !key.isEmpty { env[key] = val }
                    }
                    let savePaths = customSavePathsText
                        .split(whereSeparator: \.isNewline)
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
                    onSave(
                        updated,
                        libraryGame.primaryInstallation?.id,
                        customExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines),
                        winePrefixPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(16)
        }
        .frame(width: 540, height: 610)
    }
}
