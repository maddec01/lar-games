import LarGamesCore
import SwiftUI

/// Unobtrusive power-user override sheet tucked cleanly behind Game Detail.
/// Preserves argument boundaries (one argument per line), validates environment syntax,
/// dynamically targets the installation matching the active build selection, and commits
/// override + local paths atomically.
struct GameOverridesSheet: View {
    let libraryGame: LibraryGame
    let defaultDisplayPolicy: DisplayPolicy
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
        defaultDisplayPolicy: DisplayPolicy,
        onSave: @escaping (GameOverride, String?, String?, String?) async -> String?,
        onReset: @escaping (String?) async -> String?
    ) {
        self.libraryGame = libraryGame
        self.defaultDisplayPolicy = defaultDisplayPolicy
        self.onSave = onSave
        self.onReset = onReset

        let ov = libraryGame.override
        let initialBuild = ov?.preferredBuild ?? libraryGame.game.preferredBuild
        let targetInst = libraryGame.installation(for: initialBuild)

        _preferredBuild = State(initialValue: initialBuild)
        _useCustomRunner = State(initialValue: ov?.runnerID != nil)
        _runnerID = State(initialValue: ov?.runnerID ?? .nativeMacOS)
        _useCustomDisplayPolicy = State(initialValue: ov?.displayPolicy != nil)
        _displayPolicy = State(initialValue: ov?.displayPolicy ?? defaultDisplayPolicy)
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
        LarSheet("Game Options", subtitle: libraryGame.game.title) {
            LarPlatformTile(system: libraryGame.game.platformSystem, size: 44)
        } content: {
            Form {
                if let saveError { LarNotice(.warning, saveError) }
                Section("How It Runs") {
                    if !libraryGame.game.platformSystem.isEmulated {
                        Picker("Preferred Version", selection: $preferredBuild) {
                            ForEach(PreferredBuild.allCases) { Text($0.title).tag($0) }
                        }
                        .onChange(of: preferredBuild) { _, newBuild in
                            let inst = libraryGame.installation(for: newBuild)
                            customExecutablePath = inst?.customExecutablePath ?? ""
                            winePrefixPath = inst?.winePrefixPath ?? ""
                        }
                    }
                    Picker("Runs With", selection: runnerChoice) {
                        Text("Automatic").tag(RunnerID?.none)
                        Divider()
                        if libraryGame.game.platformSystem.isEmulated {
                            let options = EmulatorSuggestionCatalog.options(for: libraryGame.game.platformSystem)
                            ForEach(options) { option in
                                Text(
                                    option.isRecommended
                                        ? "\(option.suggestion.displayName) (Recommended)"
                                        : option.suggestion.displayName
                                )
                                .tag(RunnerID?.some(option.suggestion.runnerID))
                            }
                        } else {
                            Text(RunnerID.nativeMacOS.displayName).tag(RunnerID?.some(.nativeMacOS))
                            Text(RunnerID.windowsProton.displayName).tag(RunnerID?.some(.windowsProton))
                        }
                    }
                    Picker("Display Mode", selection: displayChoice) {
                        Text("Default (\(defaultDisplayPolicy.title))").tag(DisplayPolicy?.none)
                        Divider()
                        ForEach(DisplayPolicy.allCases) { Text($0.title).tag(DisplayPolicy?.some($0)) }
                    }
                }
                editorSection(
                    "Save Folders", text: $customSavePathsText,
                    note: "One folder per line, for a game that saves somewhere Lar Games doesn’t know. Use folders only this game saves in, as restoring a snapshot can remove files added later."
                )
                editorSection("Launch Arguments", text: $launchArgsText, note: "One per line.")
                editorSection("Environment Variables", text: $envVarsText, note: "KEY=VALUE, one per line.")
                if let target = targetInstallation {
                    Section {
                        TextField("Program", text: $customExecutablePath, prompt: Text("Automatic"))
                        if target.buildVariant == .windows {
                            TextField("Wine Prefix", text: $winePrefixPath, prompt: Text("Automatic"))
                        }
                    } header: {
                        Text("Paths")
                    } footer: {
                        Text("These stay on this Mac.")
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        } footer: {
            Button("Reset to Defaults") { Task { await performReset() } }
                .disabled(isSaving)
            Spacer()
            if isSaving { ProgressView().controlSize(.small) }
            Button("Cancel") { dismiss() }
                .disabled(isSaving)
                .keyboardShortcut(.cancelAction)
            Button("Save") { Task { await performSave() } }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .disabled(isSaving)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 560, height: 640)
    }

    private var runnerChoice: Binding<RunnerID?> {
        Binding {
            useCustomRunner ? runnerID : nil
        } set: { choice in
            useCustomRunner = choice != nil
            if let choice { runnerID = choice }
        }
    }

    private var displayChoice: Binding<DisplayPolicy?> {
        Binding {
            useCustomDisplayPolicy ? displayPolicy : nil
        } set: { choice in
            useCustomDisplayPolicy = choice != nil
            if let choice { displayPolicy = choice }
        }
    }

    private func editorSection(_ title: String, text: Binding<String>, note: String) -> some View {
        Section {
            TextEditor(text: text)
                .font(.callout.monospaced())
                .scrollContentBackground(.hidden)
                .frame(height: 56)
                .accessibilityLabel(title)
        } header: {
            Text(title)
        } footer: {
            Text(note)
        }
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
