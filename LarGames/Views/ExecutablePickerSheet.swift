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

    @Environment(\.colorScheme) private var colorScheme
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

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Choose Game Executable")
                    .font(.title3.weight(.semibold))
                Text("Multiple launchable binaries were found for \(prompt.game.game.title). Pick the primary game executable — Lar Games will remember your choice for future launches.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Divider()

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(prompt.candidates, id: \.self) { path in
                        let isSelected = selectedPath == path
                        let url = URL(fileURLWithPath: path)
                        let relPath = relativeDisplayPath(for: path)

                        Button {
                            selectedPath = path
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(isSelected ? accent : .secondary)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.lastPathComponent)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(relPath)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(
                                        isSelected
                                            ? accent.opacity(colorScheme == .dark ? 0.18 : 0.10)
                                            : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.6 : 0.85)
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? accent : Color.primary.opacity(0.08),
                                        lineWidth: isSelected ? 1.5 : 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save & Launch") {
                    onSelect(selectedPath)
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedPath.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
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
