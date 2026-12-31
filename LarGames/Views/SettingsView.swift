import AppKit
import LarGamesCore
import SwiftUI

enum SettingsTab: Hashable {
    case display
    case library
    case appearance
    case artwork
    case updates
}

struct SettingsView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedTab: SettingsTab
    @State private var autoChecks: Bool = false

    // Inline credential editors (never persisted outside macOS Keychain!)
    @State private var editingProvider: ArtworkProviderID?
    @State private var credentialFieldA: String = ""
    @State private var credentialFieldB: String = ""
    @State private var credentialFeedback: String?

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

            artworkTab
                .tabItem { Label("Artwork", systemImage: "photo.stack") }
                .tag(SettingsTab.artwork)

            updatesTab
                .tabItem { Label("Updates", systemImage: "arrow.triangle.2.circlepath") }
                .tag(SettingsTab.updates)
        }
        .frame(width: 710, height: 560)
        .environment(\.consoleArtPackPath, appState.customConsoleArtFolderPath)
        .onAppear {
            autoChecks = appDelegate.automaticallyChecksForUpdates
        }
        .task(id: selectedTab) {
            if selectedTab == .artwork {
                await appState.refreshArtworkCacheUsage()
            }
        }
    }

    // MARK: - Display Tab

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

    // MARK: - Library Tab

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

    // MARK: - Appearance Tab

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Library Shelf Layout")
                    .font(.headline)
                Text("Preserve each console's authentic box proportions in equal-height rows, or present every title in uniform 2:3 posters.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 14) {
                ForEach(GridAspectMode.allCases) { mode in
                    aspectModeCard(mode)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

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

    // MARK: - Artwork Tab (Providers, Keychain Credentials, Custom Console Art Pack, Local Cache)

    private var artworkTab: some View {
        let configs = appState.artworkProviderConfigs
        return Form {
            Section {
                ForEach(Array(configs.enumerated()), id: \.element.id) { index, config in
                    artworkProviderRow(config: config, index: index, total: configs.count)
                }
            } header: {
                Text("Artwork Providers & Fallback Priority")
            } footer: {
                Text("Providers are queried top-to-bottom when fetching or re-scraping artwork. API keys and logins are stored strictly in your macOS Keychain.")
            }

            Section("Custom Console Art Pack") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.customConsoleArtFolderPath == nil ? "Built-in Lar Hardware Silhouettes" : "Custom Folder Active")
                            .font(.subheadline.weight(.medium))
                        Text(appState.customConsoleArtFolderPath ?? "Optional local folder containing <system>.png icons (e.g. gba.png, snes.png) and banners/.")
                            .font(appState.customConsoleArtFolderPath == nil ? .caption : .caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if appState.customConsoleArtFolderPath != nil {
                        Button("Reset") {
                            appState.customConsoleArtFolderPath = nil
                        }
                        .controlSize(.small)
                    }
                    Button("Choose Folder…") {
                        pickCustomConsoleArtFolder()
                    }
                    .controlSize(.small)
                }
            }

            Section("Local Artwork Cache") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Disk Usage: \(AppState.formatByteCount(appState.artworkCacheBytes))")
                            .font(.subheadline.weight(.medium))
                        Text("Downsampled images stay strictly local (never synced to iCloud). Clearing preserves custom overrides.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Cache") {
                        Task { await appState.clearArtworkCache() }
                    }
                    .controlSize(.small)
                    .disabled(appState.artworkCacheBytes == 0)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func artworkProviderRow(config: ArtworkProviderConfig, index: Int, total: Int) -> some View {
        let providerID = config.providerID
        let hasCreds = appState.hasCredentials(for: providerID)
        let isEditing = editingProvider == providerID

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { config.isEnabled },
                    set: { appState.toggleArtworkProvider(providerID, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(providerID.displayName)
                                .font(.subheadline.weight(.medium))
                            if providerID == .retroAchievements {
                                Text(hasCreds ? "Connected" : "Connect in Achievements")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(hasCreds ? Color.green : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule().fill((hasCreds ? Color.green : Color.primary).opacity(colorScheme == .dark ? 0.16 : 0.08))
                                    )
                            } else if providerID.requiresCredentials {
                                Text(hasCreds ? "Keychain Saved" : "Key Required")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(hasCreds ? Color.green : Color.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule().fill((hasCreds ? Color.green : Color.orange).opacity(colorScheme == .dark ? 0.20 : 0.12))
                                    )
                            }
                        }
                        Text(providerID.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .toggleStyle(.checkbox)

                Spacer(minLength: 8)

                if providerID.requiresCredentials && providerID != .retroAchievements {
                    Button(isEditing ? "Close" : (hasCreds ? "Manage Key" : "Sign In…")) {
                        if isEditing {
                            editingProvider = nil
                            credentialFieldA = ""
                            credentialFieldB = ""
                            credentialFeedback = nil
                        } else {
                            editingProvider = providerID
                            credentialFieldA = ""
                            credentialFieldB = ""
                            credentialFeedback = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(spacing: 2) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: -1)
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(index == 0)
                    .help("Move up in priority")

                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: 1)
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(index == total - 1)
                    .help("Move down in priority")
                }
            }

            if isEditing {
                credentialEditor(for: providerID, hasCreds: hasCreds)
            }
        }
        .padding(.vertical, 0)
    }

    private func credentialEditor(for providerID: ArtworkProviderID, hasCreds: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch providerID {
            case .steamGridDB:
                SecureField("SteamGridDB API Key", text: $credentialFieldA)
                    .textFieldStyle(.roundedBorder)
            case .screenScraper:
                TextField("ScreenScraper Username", text: $credentialFieldA)
                    .textFieldStyle(.roundedBorder)
                SecureField("ScreenScraper Password", text: $credentialFieldB)
                    .textFieldStyle(.roundedBorder)
            case .igdb:
                TextField("Twitch Client ID", text: $credentialFieldA)
                    .textFieldStyle(.roundedBorder)
                SecureField("Twitch Client Secret", text: $credentialFieldB)
                    .textFieldStyle(.roundedBorder)
            default:
                EmptyView()
            }

            if let credentialFeedback {
                Text(credentialFeedback)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button("Save to Keychain") {
                    saveCredentials(for: providerID)
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .controlSize(.small)

                if hasCreds {
                    Button("Remove Saved Key", role: .destructive) {
                        clearCredentials(for: providerID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func saveCredentials(for providerID: ArtworkProviderID) {
        credentialFeedback = nil
        switch providerID {
        case .steamGridDB:
            if let err = appState.saveSecret(credentialFieldA, forAccount: KeychainAccount.steamGridDBAPIKey) {
                credentialFeedback = err
                return
            }
            appState.toggleArtworkProvider(.steamGridDB, enabled: true)
        case .screenScraper:
            if let err = appState.saveSecret(credentialFieldA, forAccount: KeychainAccount.screenScraperUsername)
                ?? appState.saveSecret(credentialFieldB, forAccount: KeychainAccount.screenScraperPassword) {
                credentialFeedback = err
                return
            }
            appState.toggleArtworkProvider(.screenScraper, enabled: true)
        case .igdb:
            if let err = appState.saveSecret(credentialFieldA, forAccount: KeychainAccount.igdbClientID)
                ?? appState.saveSecret(credentialFieldB, forAccount: KeychainAccount.igdbClientSecret) {
                credentialFeedback = err
                return
            }
            appState.toggleArtworkProvider(.igdb, enabled: true)
        default:
            break
        }
        credentialFieldA = ""
        credentialFieldB = ""
        editingProvider = nil
    }

    private func clearCredentials(for providerID: ArtworkProviderID) {
        let accounts: [String] = switch providerID {
        case .steamGridDB: [KeychainAccount.steamGridDBAPIKey]
        case .screenScraper: [KeychainAccount.screenScraperUsername, KeychainAccount.screenScraperPassword]
        case .igdb: [KeychainAccount.igdbClientID, KeychainAccount.igdbClientSecret]
        default: []
        }
        if let err = appState.deleteSecrets(forAccounts: accounts) {
            credentialFeedback = err
        } else {
            editingProvider = nil
        }
    }

    // MARK: - Updates Tab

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

    private func pickCustomConsoleArtFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Art Pack Folder"
        if panel.runModal() == .OK, let url = panel.url {
            appState.customConsoleArtFolderPath = url.path
        }
    }
}
