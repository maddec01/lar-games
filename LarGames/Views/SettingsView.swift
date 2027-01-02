import AppKit
import LarGamesCore
import SwiftUI

enum SettingsTab: String, Hashable, CaseIterable, Identifiable {
    case accounts
    case display
    case appearance
    case library
    case artwork
    case updates
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accounts: return "Accounts"
        case .display: return "Display"
        case .appearance: return "Appearance"
        case .library: return "Folders"
        case .artwork: return "Artwork"
        case .updates: return "Runtimes & Updates"
        case .about: return "About"
        }
    }

    var systemImage: String {
        switch self {
        case .accounts: return "person.crop.circle"
        case .display: return "macwindow"
        case .appearance: return "square.grid.2x2"
        case .library: return "folder"
        case .artwork: return "photo.stack"
        case .updates: return "arrow.triangle.2.circlepath"
        case .about: return "info.circle"
        }
    }

    var searchTerms: [String] {
        switch self {
        case .accounts:
            return ["steam", "qr", "sign in", "login", "retroachievements", "screenscraper", "steamgriddb", "igdb", "keychain", "password"]
        case .display:
            return ["display", "display mode", "window", "fullscreen", "menu bar", "couch", "borderless", "screen", "notch", "camera", "accessibility", "permission", "steam", "start"]
        case .appearance:
            return ["appearance", "shelf", "grid", "poster", "aspect", "layout", "cards"]
        case .library:
            return ["library", "folders", "roms", "steam", "scan", "rescan", "setup", "setup assistant", "standalone"]
        case .artwork:
            return ["artwork", "covers", "providers", "priority", "cache", "console", "icons", "screenscraper", "libretro"]
        case .updates:
            return ["updates", "runtimes", "location", "runtime location", "custom location", "auto install", "cores", "retroarch", "dolphin", "ppsspp", "macglantine", "windows steam downloader", "protium"]
        case .about:
            return ["about", "version", "release", "license", "lar games"]
        }
    }
}

/// Settings in panes with a searchable sidebar, as the other Lar apps have them.
struct SettingsView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.openWindow) private var openWindow
    @State private var selectedTab: SettingsTab?
    @State private var searchQuery: String = ""
    @State private var autoChecks: Bool = false

    // Account sign-in states
    @State private var showingSteamQR = false
    @State private var steamAccountFeedback: String?
    @State private var showingRASignIn = false
    @State private var ssUsername: String = ""
    @State private var ssPassword: String = ""
    @State private var isSigningInSS = false
    @State private var ssFeedback: String?

    // Inline provider key editors (SteamGridDB / IGDB)
    @State private var editingProvider: ArtworkProviderID?
    @State private var credentialFieldA: String = ""
    @State private var credentialFieldB: String = ""
    @State private var credentialFeedback: String?

    @State private var confirmingClearCache = false
    @State private var cacheActionMessage: String?
    @State private var runtimeStorageFeedback: String?

    init(
        appState: AppState,
        appDelegate: AppDelegate,
        initialTab: SettingsTab = .accounts,
        initialEditingProvider: ArtworkProviderID? = nil
    ) {
        self.appState = appState
        self.appDelegate = appDelegate
        _selectedTab = State(initialValue: initialTab)
        _editingProvider = State(initialValue: initialEditingProvider)
    }

    /// The pane stays when a click on the sidebar's empty part clears the list's selection.
    private var selection: Binding<SettingsTab?> {
        Binding { selectedTab } set: { if let tab = $0 { selectedTab = tab } }
    }

    private func matchesSearch(_ tab: SettingsTab) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if tab.title.localizedStandardContains(q) { return true }
        return tab.searchTerms.contains { $0.localizedStandardContains(q) }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(spacing: LarSpacing.related) {
                LarPaneSearchField(text: $searchQuery, prompt: "Search Settings")
                    .padding(.horizontal, LarSpacing.related)
                    .padding(.top, LarSpacing.related)
                List(selection: selection) {
                    if matchesSearch(.accounts) {
                        Section { sidebarAccountRow.tag(SettingsTab.accounts) }
                    }
                    tabs([.display, .appearance], title: "Games")
                    tabs([.library, .artwork, .updates], title: "Library")
                    tabs([.about])
                }
                .larSidebarList()
            }
            .larSidebarPane()
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(220)
        } detail: {
            NavigationStack { detailPane }
                // Gives the title bar its full height, which a pane without toolbar items would leave short.
                .toolbar { ToolbarSpacer(.flexible, placement: .primaryAction) }
        }
        .larSettingsWindow()
        .environment(\.consoleArtPackPath, appState.customConsoleArtFolderPath)
        .onAppear {
            autoChecks = appDelegate.automaticallyChecksForUpdates
            if let existing = appState.screenScraperUsername {
                ssUsername = existing
            }
        }
        .onChange(of: searchQuery) { _, _ in
            let visible = SettingsTab.allCases.filter(matchesSearch)
            if let active = selectedTab, visible.contains(active) { return }
            selectedTab = visible.first
        }
        .task(id: selectedTab) {
            if selectedTab == .artwork {
                await appState.refreshArtworkCacheUsage()
            } else if selectedTab == .updates && appState.lastRuntimeUpdateCheckAt == nil && !appState.isCheckingRuntimeUpdates {
                await appState.checkAllRuntimeAndAppUpdates()
            }
        }
        .sheet(isPresented: $showingSteamQR) {
            SteamQRSignInSheet(appState: appState) {
                showingSteamQR = false
            }
        }
        .sheet(isPresented: $showingRASignIn) {
            RetroAchievementsSignInSheet(appState: appState) {
                showingRASignIn = false
            }
        }
    }

    @ViewBuilder
    private func tabs(_ tabs: [SettingsTab], title: String? = nil) -> some View {
        let shown = tabs.filter(matchesSearch)
        if !shown.isEmpty {
            Section {
                ForEach(shown) { tab in
                    Label(tab.title, systemImage: tab.systemImage)
                        .larSidebarRow(isSelected: tab == selectedTab)
                        .tag(tab)
                }
            } header: {
                if let title { Text(title).larSidebarHeader() }
            }
        }
    }

    @ViewBuilder
    private var sidebarAccountRow: some View {
        if let name = appState.accountName {
            HStack(spacing: LarSpacing.related) {
                LarAccountAvatar(name: name, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).font(.headline).foregroundStyle(Color.primary)
                    Text("Accounts").font(.caption).foregroundStyle(.secondary)
                }
                .larSingleLine()
            }
            .padding(.vertical, LarSpacing.hairline)
            .larSidebarRow(isSelected: selectedTab == .accounts)
        } else {
            Label(SettingsTab.accounts.title, systemImage: SettingsTab.accounts.systemImage)
                .larSidebarRow(isSelected: selectedTab == .accounts)
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selectedTab {
        case .accounts:
            accountsPane
                .navigationTitle("Accounts")
        case .display:
            displayPane
                .navigationTitle("Display")
        case .appearance:
            appearancePane
                .navigationTitle("Appearance")
        case .library:
            libraryPane
                .navigationTitle(SettingsTab.library.title)
        case .artwork:
            artworkPane
                .navigationTitle("Artwork")
        case .updates:
            updatesPane
                .navigationTitle(SettingsTab.updates.title)
        case .about:
            aboutPane
                .navigationTitle("About")
        case nil:
            ContentUnavailableView.search(text: searchQuery)
                .navigationTitle("Settings")
        }
    }

    // MARK: - Accounts

    private var showsScreenScraper: Bool {
        appState.hasBundledScreenScraperDevCreds || appState.screenScraperUsername != nil
    }

    private var accountsPane: some View {
        Form {
            Section {
                steamAccount
                if let steamAccountFeedback { feedback(steamAccountFeedback) }
            }
            Section {
                retroAchievementsAccount
                if appState.raSession != nil {
                    Toggle(isOn: $appState.retroAchievementsHardcore) {
                        Text("Hardcore Mode")
                        Text("Turns off save states and cheats while you play in RetroArch.")
                    }
                }
            }
            if showsScreenScraper { Section { screenScraperAccount } }
            Section {} footer: {
                Text("Sign-ins and keys are kept encrypted on this Mac.")
            }
        }
    }

    private var steamAccount: some View {
        LarActionRow(
            "Steam",
            detail: appState.steamSessionExpired
                ? "Your session expired. Sign in again to keep syncing."
                : appState.isSteamConnected
                    ? "Signed in as \(appState.steamAccountName ?? appState.steamID64)"
                    : "Syncs the games you own with their playtime and achievements.",
            systemImage: "cloud.fill",
            tag: appState.steamSessionExpired ? LarTag("Session Expired", tint: LarColor.warning) : nil
        ) {
            if appState.isSteamConnected {
                Button(appState.isSyncingSteamOwned ? "Syncing…" : "Sync") {
                    Task { steamAccountFeedback = await appState.syncOwnedSteamGames() }
                }
                .disabled(appState.isSyncingSteamOwned)
            } else {
                Button("Sign In…") {
                    steamAccountFeedback = nil
                    showingSteamQR = true
                }
            }
            if appState.isSteamConnected || appState.steamSessionExpired {
                Button("Sign Out") { steamAccountFeedback = appState.signOutSteam() }
            }
        }
    }

    private var retroAchievementsAccount: some View {
        LarActionRow(
            "RetroAchievements",
            detail: appState.raSession.map {
                $0.hasToken
                    ? "Signed in as \($0.username)"
                    : "Connected with an API key for \($0.username). Sign in to earn achievements while you play."
            } ?? "Earns achievements in classic games.",
            systemImage: "trophy.fill"
        ) {
            if appState.raSession?.hasToken != true {
                Button("Sign In…") { showingRASignIn = true }
            } else {
                Button("Manage…") { showingRASignIn = true }
            }
            if appState.raSession != nil {
                Button("Sign Out") { appState.signOutRetroAchievements() }
            }
        }
    }

    @ViewBuilder
    private var screenScraperAccount: some View {
        LarActionRow(
            "ScreenScraper",
            detail: appState.screenScraperUsername.map { "Signed in as \($0)" } ?? "Finds box art and fan art for classic games.",
            systemImage: "photo.stack.fill"
        ) {
            if appState.screenScraperUsername != nil {
                Button("Sign Out") {
                    _ = appState.deleteSecrets(forAccounts: [
                        KeychainAccount.screenScraperUsername,
                        KeychainAccount.screenScraperPassword,
                        KeychainAccount.screenScraperDevID,
                        KeychainAccount.screenScraperDevPassword,
                    ])
                    ssUsername = ""
                    ssPassword = ""
                    ssFeedback = "Signed out of ScreenScraper."
                }
            }
        }
        if appState.hasBundledScreenScraperDevCreds {
            TextField("Username", text: $ssUsername)
                .autocorrectionDisabled(true)
                .textContentType(.username)
            SecureField("Password", text: $ssPassword)
                .textContentType(.password)
            HStack {
                if let ssFeedback { feedback(ssFeedback) }
                Spacer()
                Button(isSigningInSS ? "Signing In…" : "Sign In") {
                    Task {
                        isSigningInSS = true
                        let error = await appState.signInScreenScraper(username: ssUsername, password: ssPassword)
                        isSigningInSS = false
                        if error == nil { ssPassword = "" }
                        ssFeedback = error ?? "Signed in to ScreenScraper."
                    }
                }
                .disabled(isSigningInSS || ssUsername.trimmingCharacters(in: .whitespaces).isEmpty || ssPassword.isEmpty)
            }
        } else if let ssFeedback {
            feedback(ssFeedback)
        }
    }

    private func feedback(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Display

    private var displayPane: some View {
        Form {
            Section {
                DisplayPolicyPicker(selection: $appState.globalDisplayPolicy)
            } header: {
                Text("Games Open In")
            } footer: {
                Text("Change it for one game on its page. Some games manage their own window.")
            }
            PresentationSettingsSections(settings: appState.presentationSettings)
        }
    }

    // MARK: - Appearance

    private var appearancePane: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: LarSpacing.standard) {
                    ForEach(GridAspectMode.allCases) { mode in
                        LarChoiceCard(
                            title: mode.title, detail: mode.subtitle, isSelected: appState.gridAspectMode == mode
                        ) {
                            appState.gridAspectMode = mode
                        } preview: {
                            aspectPreview(mode)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Covers")
            }
        }
    }

    private func aspectPreview(_ mode: GridAspectMode) -> some View {
        HStack(alignment: .bottom, spacing: LarSpacing.related) {
            ForEach(Array((mode == .nativeBoxShape ? [30, 48, 68] : [32, 32, 32]).enumerated()), id: \.offset) { index, width in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(LarTheme.brandFill.opacity(0.95 - Double(index) * 0.2))
                    .frame(width: CGFloat(width), height: 48)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 84)
        .background(LarColor.surface)
        .accessibilityHidden(true)
    }

    // MARK: - Library

    private var libraryPane: some View {
        Form {
            Section {
                ForEach(appState.folders) { folder in
                    LarActionRow(
                        folder.kind.displayName, detail: (folder.path as NSString).abbreviatingWithTildeInPath,
                        systemImage: "folder.fill"
                    ) {
                        Button("Remove", role: .destructive) { Task { await appState.removeFolder(id: folder.id) } }
                            .help("Removes the folder from Lar Games. Its files stay where they are.")
                    }
                }
                HStack {
                    Menu("Add Folder") {
                        Button("Console Games…") { pickFolder(kind: .roms) }
                        Button("Steam Library…") { pickFolder(kind: .steam) }
                        Button("Mac Games…") { pickFolder(kind: .standaloneApps) }
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    Spacer()
                    Button(appState.isScanning ? "Rescanning…" : "Rescan Library") {
                        Task { await appState.scanLibrary() }
                    }
                    .disabled(appState.isScanning)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } header: {
                Text("Folders")
            } footer: {
                Text("Steam’s own library is found by itself. Folders named for a console, like gba, snes or psx, are recognized.")
            }
            Section {
                LarActionRow("Setup Assistant", detail: "Goes through your systems, accounts and folders again.") {
                    Button("Open…") {
                        appState.showingSetupAssistant = true
                        showMainWindow()
                    }
                }
            }
        }
    }

    private func showMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Artwork

    private var artworkPane: some View {
        let configs = appState.artworkProviderConfigs.filter { $0.providerID != .screenScraper || showsScreenScraper }
        return Form {
            Section {
                ForEach(Array(configs.enumerated()), id: \.element.id) { index, config in
                    artworkProviderRow(config: config, index: index, total: configs.count)
                }
            } header: {
                Text("Sources")
            } footer: {
                Text("Searched from the top until one has the art.")
            }

            Section("Console Icons") {
                LarActionRow(
                    appState.customConsoleArtFolderPath == nil ? "Built In" : "Your Folder",
                    detail: appState.customConsoleArtFolderPath.map { ($0 as NSString).abbreviatingWithTildeInPath }
                        ?? "Use your own with a folder of PNGs named by system, such as snes.png."
                ) {
                    if appState.customConsoleArtFolderPath != nil {
                        Button("Use Built In") { appState.customConsoleArtFolderPath = nil }
                    }
                    Button("Choose Folder…") { pickCustomConsoleArtFolder() }
                }
            }

            Section {
                LabeledContent("Downloaded") { Text(AppState.formatByteCount(appState.artworkAutomatedCacheBytes)) }
                LabeledContent("Yours") { Text(AppState.formatByteCount(appState.artworkCustomOverrideBytes)) }
                HStack {
                    if let cacheActionMessage { feedback(cacheActionMessage) }
                    Spacer()
                    if appState.unhydratedRemoteArtworkCount > 0 {
                        Button(
                            appState.isHydratingArtwork
                                ? "Downloading…" : "Download Again (\(appState.unhydratedRemoteArtworkCount))"
                        ) {
                            Task {
                                let count = await appState.hydrateClearedRemoteArtwork()
                                cacheActionMessage = count > 0
                                    ? "Downloaded \(count) image\(count == 1 ? "" : "s")."
                                    : "Nothing could be downloaded right now."
                            }
                        }
                        .disabled(appState.isHydratingArtwork)
                    }
                    Button("Clear Downloaded…") { confirmingClearCache = true }
                        .disabled(appState.artworkAutomatedCacheBytes == 0)
                }
            } header: {
                Text("Storage")
            }
        }
        .confirmationDialog("Clear Downloaded Artwork?", isPresented: $confirmingClearCache, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                Task {
                    let cleared = await appState.clearArtworkCache()
                    cacheActionMessage = cleared
                        ? "Downloaded artwork cleared."
                        : "Couldn’t clear the artwork. Try again."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes \(AppState.formatByteCount(appState.artworkAutomatedCacheBytes)) from this Mac. Artwork you chose yourself is kept.")
        }
    }

    @ViewBuilder
    private func artworkProviderRow(config: ArtworkProviderConfig, index: Int, total: Int) -> some View {
        let provider = config.providerID
        let hasCredentials = appState.hasCredentials(for: provider)
        let usesAccount = provider == .retroAchievements || provider == .screenScraper
        let isEditing = editingProvider == provider
        HStack(spacing: LarSpacing.standard) {
            Toggle(isOn: Binding {
                config.isEnabled
            } set: {
                appState.toggleArtworkProvider(provider, enabled: $0)
            }) {
                HStack(spacing: LarSpacing.related) {
                    Text(provider.displayName)
                    if (usesAccount || provider.requiresCredentials) && !hasCredentials {
                        LarTag(usesAccount ? "Needs Sign-In" : "Needs Key", tint: LarColor.warning)
                    }
                }
                Text(provider.subtitle)
            }
            .toggleStyle(.checkbox)
            Spacer(minLength: LarSpacing.related)
            HStack(spacing: LarSpacing.related) {
                if usesAccount {
                    if !hasCredentials { Button("Sign In…") { selectedTab = .accounts } }
                } else if provider.requiresCredentials {
                    Button(isEditing ? "Close" : hasCredentials ? "Change Key…" : "Add Key…") {
                        if isEditing {
                            closeCredentialEditor()
                        } else {
                            closeCredentialEditor()
                            editingProvider = provider
                        }
                    }
                }
                ControlGroup {
                    Button("Move Up", systemImage: "chevron.up") { move(provider, by: -1) }.disabled(index == 0)
                    Button("Move Down", systemImage: "chevron.down") { move(provider, by: 1) }.disabled(index == total - 1)
                }
                .labelStyle(.iconOnly)
                .fixedSize()
            }
            .controlSize(.small)
        }
        if isEditing { credentialEditor(provider, hasCredentials: hasCredentials) }
    }

    private func move(_ provider: ArtworkProviderID, by offset: Int) {
        withAnimation(LarMotion.quick) { appState.moveArtworkProvider(provider, offset: offset) }
    }

    @ViewBuilder
    private func credentialEditor(_ provider: ArtworkProviderID, hasCredentials: Bool) -> some View {
        if provider == .steamGridDB {
            SecureField("SteamGridDB API Key", text: $credentialFieldA)
        } else if provider == .igdb {
            TextField("Twitch Client ID", text: $credentialFieldA).autocorrectionDisabled(true)
            SecureField("Twitch Client Secret", text: $credentialFieldB)
        }
        HStack {
            if let credentialFeedback {
                Text(credentialFeedback).font(.caption).foregroundStyle(LarColor.warning)
            }
            Spacer()
            if hasCredentials {
                Button("Remove Key", role: .destructive) {
                    _ = appState.deleteSecrets(
                        forAccounts: provider == .steamGridDB
                            ? [KeychainAccount.steamGridDBAPIKey]
                            : [KeychainAccount.igdbClientID, KeychainAccount.igdbClientSecret]
                    )
                    closeCredentialEditor()
                }
            }
            Button("Save Key") {
                let pairs: [(account: String, value: String)] = provider == .steamGridDB
                    ? [(KeychainAccount.steamGridDBAPIKey, credentialFieldA)]
                    : [(KeychainAccount.igdbClientID, credentialFieldA), (KeychainAccount.igdbClientSecret, credentialFieldB)]
                if let error = appState.saveSecrets(pairs) {
                    credentialFeedback = error
                } else {
                    appState.toggleArtworkProvider(provider, enabled: true)
                    appState.startBackgroundArtworkHydrationIfNeeded(forceRetryAttempted: true)
                    closeCredentialEditor()
                }
            }
        }
    }

    private func closeCredentialEditor() {
        editingProvider = nil
        credentialFieldA = ""
        credentialFieldB = ""
        credentialFeedback = nil
    }

    // MARK: - Runtimes and updates

    private var updatesPane: some View {
        Form {
            Section("Runtimes") {
                LarActionRow(
                    "Emulators",
                    detail: "All emulators are optional Apple Silicon native suggestions chosen per console or game."
                ) {
                    Button("Browse Suggestions…") {
                        appState.open(.runtimes)
                        showMainWindow()
                    }
                }
                LarActionRow(
                    "Keep Runtimes On",
                    detail: appState.customRuntimesPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "This Mac"
                ) {
                    if appState.paths.isUsingCustomRuntimesRoot {
                        Button("Use This Mac") {
                            Task { runtimeStorageFeedback = await appState.setCustomRuntimesRoot(nil) }
                        }
                        .disabled(!appState.canChangeRuntimeLocation)
                    }
                    Button("Choose Location…", action: pickRuntimesFolder)
                        .disabled(!appState.canChangeRuntimeLocation)
                        .help(
                            appState.canChangeRuntimeLocation
                                ? "New runtimes and cores are installed there. Ones in the previous location aren’t moved or used."
                                : "Finish or cancel active runtime downloads before changing location."
                        )
                }
                if let runtimeStorageFeedback {
                    Text(runtimeStorageFeedback)
                        .font(.caption)
                        .foregroundStyle(LarColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LarActionRow("Installed Runtimes", detail: "Versions, updates and reinstalling.") {
                    Button("Show…") {
                        appState.open(.runtimes)
                        showMainWindow()
                    }
                }
            }
            Section("App Updates") {
                Toggle("Check Automatically", isOn: $autoChecks)
                    .disabled(!appDelegate.hasConfiguredUpdaterKey)
                    .onChange(of: autoChecks) { _, newValue in appDelegate.automaticallyChecksForUpdates = newValue }
                LarActionRow("Lar Games \(appState.appVersionString)", detail: appUpdateDetail) {
                    Button(appState.isCheckingRuntimeUpdates ? "Checking…" : "Check Now") {
                        Task { await appState.checkAllRuntimeAndAppUpdates() }
                        if appDelegate.hasConfiguredUpdaterKey { appDelegate.checkForUpdates() }
                    }
                    .disabled(appState.isCheckingRuntimeUpdates)
                }
            }
        }
    }

    private var appUpdateDetail: String? {
        switch appState.runtimeUpdatesByID["lar-games-app"]?.state {
        case .upToDate: "Up to date"
        case let .updateAvailable(version, _, _, _): "Version \(version) is available"
        case let .checkFailed(reason): reason
        default: appDelegate.hasConfiguredUpdaterKey ? nil : "Development build"
        }
    }

    private func pickRuntimesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Location"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { runtimeStorageFeedback = await appState.setCustomRuntimesRoot(url.path) }
    }

    // MARK: - About

    private var aboutPane: some View {
        Form {
            Section {
                VStack(spacing: LarSpacing.related) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 88, height: 88)
                        .accessibilityHidden(true)
                    LarLockupView(fontSize: 22)
                    Text("All your games, native on Mac.").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, LarSpacing.standard)
            }
            Section {
                LabeledContent("Version") {
                    Text("\(appState.appVersionString) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))")
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                LabeledContent("Releases") {
                    Button("Open on GitHub…") { NSWorkspace.shared.open(RuntimeUpdateService.larGamesReleasesURL) }
                        .buttonStyle(.link)
                }
            }
        }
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
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url {
            appState.customConsoleArtFolderPath = url.path
        }
    }
}

/// Settings → Display: how games take over the screen, and how Couch Mode opens.
private struct PresentationSettingsSections: View {
    @Bindable var settings: PresentationSettings

    var body: some View {
        Section {
            Toggle(isOn: $settings.windowControl) {
                Text("Arrange game windows")
                Text("Brings Mac games, Windows games, and emulators to your display mode when they open.")
            }
            if settings.windowControl {
                LabeledContent {
                    if settings.isWindowControlGranted {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(LarColor.success)
                    } else {
                        Button("Allow…") {
                            settings.hasAskedForWindowControl = true
                            WindowControlPermission.request()
                        }
                    }
                } label: {
                    Text("Accessibility permission")
                    Text("Used only to move, resize, and fullscreen windows of games you start here.")
                }
            }
            Toggle(isOn: $settings.seamlessLaunch) {
                Text("Show a launch screen")
                Text("Shows the game’s artwork here until it opens, keeps Steam in the background, and returns here when you quit.")
            }
        } header: {
            Text("Opening Games")
        }

        Section {
            Toggle("Open in Couch Mode", isOn: $settings.startsInCouchMode)
            Toggle("Use fullscreen in Couch Mode", isOn: $settings.couchModeEntersFullScreen)
        } header: {
            Text("Couch Mode")
        }
    }
}
