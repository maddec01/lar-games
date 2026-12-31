import AppKit
import LarGamesCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @State private var autoChecks: Bool = false

    var body: some View {
        TabView {
            displayTab
                .tabItem { Label("Display", systemImage: "macwindow") }

            libraryTab
                .tabItem { Label("Library", systemImage: "folder") }

            appearanceTab
                .tabItem { Label("Appearance", systemImage: "square.grid.2x2") }

            updatesTab
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 680, height: 470)
        .onAppear {
            autoChecks = appDelegate.automaticallyChecksForUpdates
        }
    }

    private var displayTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Default Display Policy")
                    .font(.headline)
                Text("Choose how games and emulators open across Lar Games. Individual titles can override this in Game Options.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 12) {
                ForEach(DisplayPolicy.allCases) { policy in
                    DisplayPolicyPreviewCard(
                        policy: policy,
                        isSelected: appState.globalDisplayPolicy == policy
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            appState.globalDisplayPolicy = policy
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("Runners that cannot hide window chrome without entering a macOS fullscreen Space clearly display an Approximate badge before launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)

            Spacer()
        }
        .padding(24)
    }

    private var libraryTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library Folders")
                        .font(.headline)
                    Text("Existing Steam libraries are auto-detected read-only. Add ROM folders or standalone macOS game folders below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Rescan Now") {
                    Task { await appState.scanLibrary() }
                }
                .disabled(appState.isScanning)
            }

            List {
                if appState.folders.isEmpty {
                    Text("No custom folders added yet. Click Add Folder below to point Lar Games at your ROMs or standalone games.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(appState.folders) { folder in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.kind.displayName)
                                    .font(.subheadline.weight(.medium))
                                Text(folder.path)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await appState.removeFolder(id: folder.id) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 10) {
                Button("Add ROMs Folder…") {
                    pickFolder(kind: .roms)
                }
                Button("Add Steam Library…") {
                    pickFolder(kind: .steam)
                }
                Button("Add macOS Games Folder…") {
                    pickFolder(kind: .standaloneApps)
                }
                Spacer()
            }
        }
        .padding(24)
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library Grid Aspect Ratio")
                    .font(.headline)
                Text("Display all covers in a uniform 2:3 poster grid or preserve each console's native box proportions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 14) {
                ForEach(GridAspectMode.allCases) { mode in
                    aspectModeCard(mode)
                }
            }

            Text("Artwork providers, custom overrides, and console art packs will appear in Settings → Artwork (PR 3).")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(24)
    }

    private func aspectModeCard(_ mode: GridAspectMode) -> some View {
        let selected = appState.gridAspectMode == mode
        let accent = Color(
            red: LarBrandGeometry.accentSRGB.r,
            green: LarBrandGeometry.accentSRGB.g,
            blue: LarBrandGeometry.accentSRGB.b
        )
        return Button {
            appState.gridAspectMode = mode
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 8) {
                    if mode == .uniformPoster {
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.65)).frame(width: 34, height: 51)
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.50)).frame(width: 34, height: 51)
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.35)).frame(width: 34, height: 51)
                    } else {
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.65)).frame(width: 30, height: 50) // Switch
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.50)).frame(width: 40, height: 40) // GB/PS1
                        RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.35)).frame(width: 48, height: 34) // SNES
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 64)

                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : .secondary)
                    Text(mode.title)
                        .font(.subheadline.weight(.semibold))
                }
                Text(mode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(selected ? accent.opacity(0.09) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? accent : Color.primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var updatesTab: some View {
        Form {
            Section("Application Updates (Sparkle 2)") {
                Toggle("Automatically check for updates", isOn: $autoChecks)
                    .disabled(!appDelegate.hasConfiguredUpdaterKey)
                    .onChange(of: autoChecks) { _, newValue in
                        appDelegate.automaticallyChecksForUpdates = newValue
                    }

                HStack {
                    Text(appDelegate.hasConfiguredUpdaterKey ? "Signed release build" : "Unsigned local development build")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") {
                        appDelegate.checkForUpdates()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private func pickFolder(kind: LibraryFolderKind) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await appState.addFolder(url: url, kind: kind) }
        }
    }
}
