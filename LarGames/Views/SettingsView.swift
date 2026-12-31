import AppKit
import LarGamesCore
import SwiftUI

enum SettingsTab: Hashable {
    case display
    case library
    case appearance
    case updates
}

struct SettingsView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: SettingsTab
    @State private var autoChecks: Bool = false

    init(appState: AppState, appDelegate: AppDelegate, initialTab: SettingsTab = .display) {
        self.appState = appState
        self.appDelegate = appDelegate
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            displayTab
                .tabItem { Label("Display", systemImage: "macwindow") }
                .tag(SettingsTab.display)

            libraryTab
                .tabItem { Label("Library", systemImage: "folder") }
                .tag(SettingsTab.library)

            appearanceTab
                .tabItem { Label("Appearance", systemImage: "square.grid.2x2") }
                .tag(SettingsTab.appearance)

            updatesTab
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.updates)
        }
        .frame(width: 690, height: 396)
        .onAppear {
            autoChecks = appDelegate.automaticallyChecksForUpdates
        }
    }

    private var displayTab: some View {
        VStack(alignment: .leading, spacing: 18) {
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
            .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                Text("When a runner cannot borderlessly fill the screen beneath the macOS menu bar, Lar Games clearly shows the closest supported display behavior before launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)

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
                    Text("No custom folders added yet. Click a button below to point Lar Games at your ROMs or standalone games.")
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
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await appState.removeFolder(id: folder.id) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove folder")
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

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
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library Grid Aspect Ratio")
                    .font(.headline)
                Text("Display all covers in a uniform 2:3 poster grid or preserve each console's native box proportions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 14) {
                ForEach(GridAspectMode.allCases) { mode in
                    aspectModeCard(mode)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.secondary)
                Text("Configurable artwork providers and custom per-game cover pickers are coming next.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(24)
    }

    private func aspectModeCard(_ mode: GridAspectMode) -> some View {
        let selected = appState.gridAspectMode == mode
        let accent = LarTheme.accent(for: colorScheme)
        return Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                appState.gridAspectMode = mode
            }
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                    HStack(alignment: .bottom, spacing: 8) {
                        if mode == .nativeBoxShape {
                            // Equal-row-height adaptive shelf preview: tall Switch, square GB, wide SNES — all exact same height!
                            miniCase(width: 28, height: 46, label: "NSW", fill: LarTheme.brandFill.opacity(0.92))
                            miniCase(width: 46, height: 46, label: "GB", fill: LarTheme.brandFill.opacity(0.74))
                            miniCase(width: 64, height: 46, label: "SNES", fill: LarTheme.brandFill.opacity(0.56))
                        } else {
                            miniCase(width: 31, height: 46, label: "2:3", fill: LarTheme.brandFill.opacity(0.92))
                            miniCase(width: 31, height: 46, label: "2:3", fill: LarTheme.brandFill.opacity(0.74))
                            miniCase(width: 31, height: 46, label: "2:3", fill: LarTheme.brandFill.opacity(0.56))
                        }
                    }
                    .padding(.vertical, 12)
                }
                .frame(height: 76)

                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : .secondary)
                    Text(mode.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                Text(mode.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        selected
                            ? accent.opacity(colorScheme == .dark ? 0.16 : 0.09)
                            : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.65 : 0.85)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? accent : Color.primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func miniCase(width: CGFloat, height: CGFloat, label: String, fill: Color) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(fill)
            .frame(width: width, height: height)
            .overlay {
                Text(label)
                    .font(.system(size: 7.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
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
