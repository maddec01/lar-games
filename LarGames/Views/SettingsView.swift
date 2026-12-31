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
    @State private var credentialFieldC: String = ""
    @State private var credentialFieldD: String = ""
    @State private var credentialFeedback: String?
    @State private var confirmingClearCache = false
    @State private var cacheActionMessage: String?
    @State private var steamAPIKeyInput: String = ""
    @State private var steamSyncFeedback: String?

    init(
        appState: AppState,
        appDelegate: AppDelegate,
        initialTab: SettingsTab = .display,
        initialEditingProvider: ArtworkProviderID? = nil
    ) {
        self.appState = appState
        self.appDelegate = appDelegate
        _selectedTab = State(initialValue: initialTab)
        _editingProvider = State(initialValue: initialEditingProvider)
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
        .frame(width: 710, height: 620)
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
            .frame(minHeight: 110, maxHeight: 210)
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

            Divider()
                .padding(.vertical, 6)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Steam Account (Optional Owned Games Sync)")
                        .font(.headline)
                    if appState.hasSteamWebAPIKey {
                        Text("API Key Saved")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? .green : Color(red: 0.06, green: 0.44, blue: 0.18))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill((colorScheme == .dark ? Color.green : Color(red: 0.06, green: 0.44, blue: 0.18)).opacity(colorScheme == .dark ? 0.18 : 0.11))
                            )
                        Spacer()
                        Button("Remove Key", role: .destructive) {
                            if let err = appState.deleteSecrets(forAccounts: [KeychainAccount.steamWebAPIKey]) {
                                steamSyncFeedback = err
                            } else {
                                steamAPIKeyInput = ""
                                steamSyncFeedback = "Steam Web API key removed from Keychain."
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Text("Uses Valve's official read-only Steam Web API to list owned uninstalled games. Never modifies Steam config.vdf.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Text("SteamID64")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .leading)
                    TextField("e.g. 76561198012345678", text: $appState.steamID64)
                        .textFieldStyle(.roundedBorder)
                }

                HStack(spacing: 10) {
                    Text("Web API Key")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .leading)
                    SecureField(appState.hasSteamWebAPIKey ? "Enter new key to replace saved Keychain item" : "Steam Web API Key", text: $steamAPIKeyInput)
                        .textFieldStyle(.roundedBorder)
                    Button("Save Key") {
                        if let err = appState.saveSecret(steamAPIKeyInput, forAccount: KeychainAccount.steamWebAPIKey) {
                            steamSyncFeedback = err
                        } else {
                            steamAPIKeyInput = ""
                            steamSyncFeedback = "Steam Web API key saved to Keychain."
                        }
                    }
                    .disabled(steamAPIKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(appState.isSyncingSteamOwned ? "Syncing…" : "Sync Owned") {
                        Task {
                            steamSyncFeedback = await appState.syncOwnedSteamGames()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .disabled(appState.isSyncingSteamOwned || !appState.hasSteamWebAPIKey || appState.steamID64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let steamSyncFeedback {
                    Text(steamSyncFeedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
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
                Text("Providers are queried top-to-bottom when fetching or refreshing artwork. API keys and logins are stored strictly in your macOS Keychain.")
            }

            Section("Custom Console Art Pack") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.customConsoleArtFolderPath == nil ? "Built-in Lar Hardware Silhouettes" : "Custom Folder Active")
                            .font(.subheadline.weight(.medium))
                        Text(appState.customConsoleArtFolderPath ?? "Optional local folder containing <system>.png console icons (e.g. gba.png, snes.png).")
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
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Automated Cache: \(AppState.formatByteCount(appState.artworkAutomatedCacheBytes)) · Custom Overrides: \(AppState.formatByteCount(appState.artworkCustomOverrideBytes))")
                                .font(.subheadline.weight(.medium))
                            Text("Downsampled images stay strictly local (never synced to iCloud). Clearing removes automated cache while preserving custom overrides.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if appState.unhydratedRemoteArtworkCount > 0 {
                            Button(appState.isHydratingArtwork ? "Downloading…" : "Re-download Missing (\(appState.unhydratedRemoteArtworkCount))") {
                                Task {
                                    let count = await appState.hydrateClearedRemoteArtwork()
                                    cacheActionMessage = count > 0
                                        ? "Re-downloaded \(count) cached artwork image\(count == 1 ? "" : "s")."
                                        : "No remote artwork could be re-downloaded right now."
                                }
                            }
                            .controlSize(.small)
                            .disabled(appState.isHydratingArtwork)
                        }
                        Button("Clear Automated Cache…") {
                            confirmingClearCache = true
                        }
                        .controlSize(.small)
                        .disabled(appState.artworkAutomatedCacheBytes == 0)
                    }

                    if let cacheActionMessage {
                        Text(cacheActionMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Clear Automated Artwork Cache?",
            isPresented: $confirmingClearCache,
            titleVisibility: .visible
        ) {
            Button("Clear Automated Cache", role: .destructive) {
                Task {
                    await appState.clearArtworkCache()
                    cacheActionMessage = "Automated artwork cache cleared. Custom overrides were kept."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes downsampled automated artwork from disk (\(AppState.formatByteCount(appState.artworkAutomatedCacheBytes))). Your custom overrides remain intact, and cleared remote artwork can be re-downloaded anytime.")
        }
    }

    @ViewBuilder
    private func artworkProviderRow(config: ArtworkProviderConfig, index: Int, total: Int) -> some View {
        let providerID = config.providerID
        let hasCreds = appState.hasCredentials(for: providerID)
        let isEditing = editingProvider == providerID
        let savedTextColor: Color = colorScheme == .dark ? .green : Color(red: 0.06, green: 0.44, blue: 0.18)
        let requiredTextColor: Color = colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)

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
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(hasCreds ? savedTextColor : .secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill((hasCreds ? savedTextColor : Color.primary).opacity(colorScheme == .dark ? 0.18 : 0.09))
                                    )
                            } else if providerID.requiresCredentials {
                                Text(hasCreds ? "Keychain Saved" : "Key Required")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(hasCreds ? savedTextColor : requiredTextColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill((hasCreds ? savedTextColor : requiredTextColor).opacity(colorScheme == .dark ? 0.20 : 0.12))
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
                            closeCredentialEditor()
                        } else {
                            editingProvider = providerID
                            credentialFieldA = ""
                            credentialFieldB = ""
                            credentialFieldC = ""
                            credentialFieldD = ""
                            credentialFeedback = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                HStack(spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: -1)
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption.weight(.semibold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(index == 0)
                    .help("Move up in priority")

                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: 1)
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(index == total - 1)
                    .help("Move down in priority")
                }
            }

            if isEditing {
                credentialEditor(for: providerID, hasCreds: hasCreds)
            }
        }
        .padding(.vertical, 1)
    }

    private func closeCredentialEditor() {
        editingProvider = nil
        credentialFieldA = ""
        credentialFieldB = ""
        credentialFieldC = ""
        credentialFieldD = ""
        credentialFeedback = nil
    }

    private func credentialEditor(for providerID: ArtworkProviderID, hasCreds: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch providerID {
            case .steamGridDB:
                SecureField("SteamGridDB API Key", text: $credentialFieldA)
                    .textFieldStyle(.roundedBorder)
            case .screenScraper:
                TextField("ScreenScraper Developer ID", text: $credentialFieldA)
                    .textFieldStyle(.roundedBorder)
                SecureField("ScreenScraper Developer Password", text: $credentialFieldB)
                    .textFieldStyle(.roundedBorder)
                TextField("ScreenScraper Username", text: $credentialFieldC)
                    .textFieldStyle(.roundedBorder)
                SecureField("ScreenScraper Password", text: $credentialFieldD)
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
                    .font(.caption.weight(.medium))
                    .foregroundStyle(colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0))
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
        let pairs: [(account: String, value: String)] = switch providerID {
        case .steamGridDB:
            [(KeychainAccount.steamGridDBAPIKey, credentialFieldA)]
        case .screenScraper:
            [
                (KeychainAccount.screenScraperDevID, credentialFieldA),
                (KeychainAccount.screenScraperDevPassword, credentialFieldB),
                (KeychainAccount.screenScraperUsername, credentialFieldC),
                (KeychainAccount.screenScraperPassword, credentialFieldD),
            ]
        case .igdb:
            [
                (KeychainAccount.igdbClientID, credentialFieldA),
                (KeychainAccount.igdbClientSecret, credentialFieldB),
            ]
        default:
            []
        }

        if let err = appState.saveSecrets(pairs) {
            credentialFeedback = err
            return
        }
        appState.toggleArtworkProvider(providerID, enabled: true)
        closeCredentialEditor()
    }

    private func clearCredentials(for providerID: ArtworkProviderID) {
        let accounts: [String] = switch providerID {
        case .steamGridDB: [KeychainAccount.steamGridDBAPIKey]
        case .screenScraper: [
            KeychainAccount.screenScraperDevID,
            KeychainAccount.screenScraperDevPassword,
            KeychainAccount.screenScraperUsername,
            KeychainAccount.screenScraperPassword,
        ]
        case .igdb: [KeychainAccount.igdbClientID, KeychainAccount.igdbClientSecret]
        default: []
        }
        if let err = appState.deleteSecrets(forAccounts: accounts) {
            credentialFeedback = err
        } else {
            closeCredentialEditor()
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
