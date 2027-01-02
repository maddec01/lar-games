import LarGamesCore
import SwiftUI

struct AmbiguousExecutablePrompt: Identifiable, Sendable {
    let id = UUID()
    let game: LibraryGame
    let installation: GameInstallation
    let candidates: [String]
}

/// First-launch binary picker shown when a game directory contains multiple candidate executables.
/// Persists the chosen binary to `game_installations.custom_executable_path` so future launches are instant.
struct ExecutablePickerSheet: View {
    let prompt: AmbiguousExecutablePrompt
    let onSelect: (String) -> Void
    let onCancel: () -> Void

    @State private var selectedPath: String

    init(
        prompt: AmbiguousExecutablePrompt,
        onSelect: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.onSelect = onSelect
        self.onCancel = onCancel
        _selectedPath = State(initialValue: prompt.candidates.first ?? "")
    }

    var body: some View {
        LarSheet(
            "Choose What to Launch",
            subtitle: "\(prompt.game.game.title) has more than one program. Lar Games remembers the one you choose."
        ) {
            List(prompt.candidates, id: \.self, selection: Binding { selectedPath } set: { selectedPath = $0 ?? selectedPath }) { path in
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(verbatim: URL(fileURLWithPath: path).lastPathComponent).fontWeight(.medium)
                    Text(verbatim: relativeDisplayPath(for: path))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                }
                .lineLimit(1)
                .padding(.vertical, LarSpacing.compact)
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        } footer: {
            Spacer()
            Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
            Button("Play") { onSelect(selectedPath) }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedPath.isEmpty)
        }
        .frame(width: 520, height: 390)
    }

    private func relativeDisplayPath(for fullPath: String) -> String {
        let base = prompt.installation.installPath.hasSuffix("/")
            ? prompt.installation.installPath
            : prompt.installation.installPath + "/"
        if fullPath.hasPrefix(base) {
            return String(fullPath.dropFirst(base.count))
        }
        return fullPath
    }
}
