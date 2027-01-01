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
        case .library: return "Library"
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
            return ["display", "policy", "window", "fullscreen", "menu bar", "couch", "borderless", "screen"]
        case .appearance:
            return ["appearance", "shelf", "grid", "poster", "aspect", "layout", "cards"]
        case .library:
            return ["library", "folders", "roms", "steam", "scan", "setup", "wizard", "standalone"]
        case .artwork:
            return ["artwork", "covers", "providers", "priority", "cache", "console", "icons", "screenscraper", "libretro"]
        case .updates:
            return ["updates", "runtimes", "sparkle", "auto install", "cores", "retroarch", "dolphin", "ppsspp", "macglantine", "depotdownloader"]
        case .about:
            return ["about", "version", "release", "license", "lar games"]
        }
    }
}

/// Modern macOS System Settings–style split window modeled directly after `lar-apple`'s `LarSettings` & `LarSettingsWindow`:
/// searchable floating sidebar + grouped detail forms + unified zero-friction account sign-in.
struct SettingsView: View {
    @Bindable var appState: AppState
    let appDelegate: AppDelegate

    @Environment(\.colorScheme) private var colorScheme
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

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var successTint: Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
    }

    private var warningTint: Color {
        colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)
    }

    private func matchesSearch(_ tab: SettingsTab) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        if tab.title.localizedStandardContains(q) { return true }
        return tab.searchTerms.contains { $0.localizedStandardContains(q) }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextField("Search Settings", text: $searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06))
                )
                .padding(.horizontal, 10)
                .padding(.top, 10)

                List(selection: $selectedTab) {
                    if matchesSearch(.accounts) {
                        Section {
                            sidebarAccountRow
                                .tag(SettingsTab.accounts)
                        }
                    }

                    let generalTabs: [SettingsTab] = [.display, .appearance].filter(matchesSearch)
                    if !generalTabs.isEmpty {
                        Section("Experience") {
                            ForEach(generalTabs) { tab in
                                Label(tab.title, systemImage: tab.systemImage)
                                    .tag(tab)
                            }
                        }
                    }

                    let libraryTabs: [SettingsTab] = [.library, .artwork, .updates].filter(matchesSearch)
                    if !libraryTabs.isEmpty {
                        Section("Library & System") {
                            ForEach(libraryTabs) { tab in
                                Label(tab.title, systemImage: tab.systemImage)
                                    .tag(tab)
                            }
                        }
                    }

                    if matchesSearch(.about) {
                        Section {
                            Label(SettingsTab.about.title, systemImage: SettingsTab.about.systemImage)
                                .tag(SettingsTab.about)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(218)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .formStyle(.grouped)
        .frame(minWidth: 740, idealWidth: 800, minHeight: 540, idealHeight: 620)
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

    private var sidebarAccountRow: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.30 : 0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(appState.steamAccountName ?? appState.raSession?.username ?? "Accounts")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(accountsSummarySubtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private var accountsSummarySubtitle: String {
        var connected: [String] = []
        if appState.isSteamConnected { connected.append("Steam") }
        if appState.raSession != nil { connected.append("RA") }
        if appState.screenScraperUsername != nil { connected.append("ScreenScraper") }
        return connected.isEmpty ? "Steam, RA & Scrapers" : connected.joined(separator: " · ")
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
                .navigationTitle("Library")
        case .artwork:
            artworkPane
                .navigationTitle("Artwork")
        case .updates:
            updatesPane
                .navigationTitle("Runtimes & Updates")
        case .about:
            aboutPane
                .navigationTitle("About")
        case nil:
            ContentUnavailableView.search(text: searchQuery)
                .navigationTitle("Settings")
        }
    }

    // MARK: - Accounts Pane (Steam QR, RetroAchievements, ScreenScraper)

    private var accountsPane: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.24 : 0.14))
                            .frame(width: 38, height: 38)
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("Steam")
                                .font(.headline)
                            statusPill(
                                appState.steamSessionExpired
                                    ? "Session Expired"
                                    : (appState.isSteamConnected ? "Connected" : "Not Connected"),
                                tint: appState.steamSessionExpired
                                    ? warningTint
                                    : (appState.isSteamConnected ? successTint : .secondary)
                            )
                        }
                        if appState.steamSessionExpired {
                            Text("Your Steam QR session expired. Sign in again with the Steam Mobile App.")
                                .font(.caption)
                                .foregroundStyle(warningTint)
                        } else if appState.isSteamConnected {
                            Text("Signed in as \(appState.steamAccountName ?? appState.steamID64) · Browsing library, playtimes & achievements.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Scan a QR code with the Steam Mobile App — no API key needed.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if appState.isSteamConnected {
                        Button(appState.isSyncingSteamOwned ? "Syncing…" : "Sync") {
                            Task { _ = await appState.syncOwnedSteamGames() }
                        }
                        .controlSize(.small)
                        .disabled(appState.isSyncingSteamOwned)

                        Button("Sign Out", role: .destructive) {
                            steamAccountFeedback = appState.signOutSteam()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Sign In with QR…") {
                            steamAccountFeedback = nil
                            showingSteamQR = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)

                        if appState.steamSessionExpired {
                            Button("Sign Out", role: .destructive) {
                                steamAccountFeedback = appState.signOutSteam()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                if let steamAccountFeedback {
                    Text(steamAccountFeedback)
                        .font(.caption)
                        .foregroundStyle(warningTint)
                }
            } header: {
                Text("Steam Account")
            } footer: {
                Text("Lar Games only reads your library, playtime, and achievements without modifying Steam configuration. Signing out removes the local token from Keychain; you can also revoke sessions in Steam Guard.")
            }

            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.12))
                            .frame(width: 38, height: 38)
                        Image(systemName: "trophy.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(warningTint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text("RetroAchievements")
                                .font(.headline)
                            statusPill(
                                appState.raSession != nil ? "Signed In" : "Not Connected",
                                tint: appState.raSession != nil ? successTint : .secondary
                            )
                        }
                        Text(appState.raSession.map { "Signed in as \($0.username) · Password discarded after token exchange." }
                             ?? "Sign in with just your username and password to track retro achievements.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if appState.raSession != nil {
                        Button("Sign Out", role: .destructive) {
                            appState.signOutRetroAchievements()
                        }
                        .controlSize(.small)
                    } else {
                        Button("Sign In…") {
                            showingRASignIn = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    }
                }

                if appState.raSession != nil {
                    Toggle("Hardcore Mode", isOn: $appState.retroAchievementsHardcore)
                }
            } header: {
                Text("RetroAchievements")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text("ScreenScraper")
                                    .font(.headline)
                                statusPill(
                                    appState.screenScraperUsername != nil ? "Signed In" : "Optional",
                                    tint: appState.screenScraperUsername != nil ? successTint : .secondary
                                )
                            }
                            Text(
                                appState.screenScraperUsername.map { "Signed in as \($0) for retro box art & fanart." }
                                ?? (appState.hasBundledScreenScraperDevCreds
                                    ? "Sign in with just your ScreenScraper username and password."
                                    : "Optional retro artwork service.")
                            )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if appState.screenScraperUsername != nil {
                            Button("Sign Out", role: .destructive) {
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
                            .controlSize(.small)
                        }
                    }

                    if appState.hasBundledScreenScraperDevCreds {
                        HStack(spacing: 8) {
                            TextField("", text: $ssUsername, prompt: Text("Username"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            SecureField("", text: $ssPassword, prompt: Text("Password"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                            Button(isSigningInSS ? "Signing In…" : "Sign In") {
                                Task {
                                    isSigningInSS = true
                                    let err = await appState.signInScreenScraper(
                                        username: ssUsername,
                                        password: ssPassword
                                    )
                                    isSigningInSS = false
                                    if let err {
                                        ssFeedback = err
                                    } else {
                                        ssPassword = ""
                                        ssFeedback = "Signed in to ScreenScraper."
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LarTheme.brandFill)
                            .controlSize(.small)
                            .disabled(isSigningInSS || ssUsername.trimmingCharacters(in: .whitespaces).isEmpty || ssPassword.isEmpty)
                        }
                    } else {
                        Text("ScreenScraper sign-in is enabled automatically in official signed Lar Games releases. Libretro Thumbnails and local artwork are already active.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let ssFeedback {
                        Text(ssFeedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("ScreenScraper Artwork")
            } footer: {
                Text("All tokens and credentials live strictly in your macOS Keychain (works.lar.games).")
            }
        }
    }

    // MARK: - Display Pane

    private var displayPane: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Choose how games and emulators open across Lar Games. Individual titles can override this in Game Options.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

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
                }
                .padding(.vertical, 4)
            } header: {
                Text("Default Display Policy")
            } footer: {
                Text("RetroArch renders borderless directly beneath the macOS menu bar using isolated per-session settings. Dolphin applies per-launch window sizing, and PPSSPP applies display geometry on launch.")
            }
        }
    }

    // MARK: - Appearance Pane

    private var appearancePane: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Preserve each console's authentic box proportions in equal-height rows, or present every title in uniform 2:3 posters.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    HStack(alignment: .top, spacing: 14) {
                        ForEach(GridAspectMode.allCases) { mode in
                            aspectModeCard(mode)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Library Shelf Layout")
            }
        }
    }

    private func aspectModeCard(_ mode: GridAspectMode) -> some View {
        let selected = appState.gridAspectMode == mode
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
    }

    // MARK: - Library Pane

    private var libraryPane: some View {
        Form {
            Section {
                if appState.folders.isEmpty {
                    Text("No custom folders added yet. Steam libraries are detected automatically read-only.")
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

                HStack(spacing: 8) {
                    Button("Add ROMs Folder…") { pickFolder(kind: .roms) }
                    Button("Add Steam Library…") { pickFolder(kind: .steam) }
                    Button("Add macOS Games…") { pickFolder(kind: .standaloneApps) }
                    Spacer()
                    Button(appState.isScanning ? "Scanning…" : "Rescan") {
                        Task { await appState.scanLibrary() }
                    }
                    .disabled(appState.isScanning)
                }
            } header: {
                Text("Library Folders")
            } footer: {
                Text("ROM folders automatically classify console subfolders (gba, snes, psx, gc, psp, switch, etc.).")
            }

            Section("Guided Setup") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Setup Assistant")
                            .font(.subheadline.weight(.medium))
                        Text("Pick the systems you want to play and let Lar Games configure accounts and runtimes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Setup Guide…") {
                        appState.showingSetupAssistant = true
                        NSApp.activate(ignoringOtherApps: true)
                        if let mainWin = NSApp.windows.first(where: { $0.title == "Lar Games" || $0.isVisible && !$0.title.localizedCaseInsensitiveContains("Settings") }) {
                            mainWin.makeKeyAndOrderFront(nil)
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Artwork Pane

    private var artworkPane: some View {
        let configs = appState.artworkProviderConfigs
        return Form {
            Section {
                ForEach(Array(configs.enumerated()), id: \.element.id) { index, config in
                    artworkProviderRow(config: config, index: index, total: configs.count)
                }
            } header: {
                Text("Artwork Providers & Fallback Priority")
            } footer: {
                Text("Providers are queried top-to-bottom. Configure Steam, RetroAchievements, and ScreenScraper under Accounts.")
            }

            Section("Custom Console Art Pack") {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.customConsoleArtFolderPath == nil ? "Built-in Lar Hardware Silhouettes" : "Custom Folder Active")
                            .font(.subheadline.weight(.medium))
                        Text(appState.customConsoleArtFolderPath ?? "Optional local folder containing <system>.png console icons.")
                            .font(appState.customConsoleArtFolderPath == nil ? .caption : .caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if appState.customConsoleArtFolderPath != nil {
                        Button("Reset") { appState.customConsoleArtFolderPath = nil }
                            .controlSize(.small)
                    }
                    Button("Choose Folder…") { pickCustomConsoleArtFolder() }
                        .controlSize(.small)
                }
            }

            Section("Local Artwork Cache") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Automated Cache: \(AppState.formatByteCount(appState.artworkAutomatedCacheBytes)) · Custom: \(AppState.formatByteCount(appState.artworkCustomOverrideBytes))")
                                .font(.subheadline.weight(.medium))
                            Text("Strictly local downsampled cache. Clearing preserves all custom overrides.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if appState.unhydratedRemoteArtworkCount > 0 {
                            Button(appState.isHydratingArtwork ? "Downloading…" : "Re-download (\(appState.unhydratedRemoteArtworkCount))") {
                                Task {
                                    let count = await appState.hydrateClearedRemoteArtwork()
                                    cacheActionMessage = count > 0
                                        ? "Re-downloaded \(count) artwork image\(count == 1 ? "" : "s")."
                                        : "No remote artwork could be re-downloaded right now."
                                }
                            }
                            .controlSize(.small)
                            .disabled(appState.isHydratingArtwork)
                        }
                        Button("Clear Cache…") { confirmingClearCache = true }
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
        .confirmationDialog("Clear Automated Artwork Cache?", isPresented: $confirmingClearCache, titleVisibility: .visible) {
            Button("Clear Automated Cache", role: .destructive) {
                Task {
                    await appState.clearArtworkCache()
                    cacheActionMessage = "Automated artwork cache cleared."
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes \(AppState.formatByteCount(appState.artworkAutomatedCacheBytes)) of cached automated artwork while keeping custom overrides intact.")
        }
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
                            if providerID == .retroAchievements || providerID == .screenScraper {
                                statusPill(hasCreds ? "Connected" : "Sign In in Accounts", tint: hasCreds ? successTint : .secondary)
                            } else if providerID.requiresCredentials {
                                statusPill(hasCreds ? "Keychain Saved" : "Key Required", tint: hasCreds ? successTint : warningTint)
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

                if providerID == .retroAchievements || providerID == .screenScraper {
                    Button("Accounts") {
                        selectedTab = .accounts
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if providerID.requiresCredentials {
                    Button(isEditing ? "Close" : (hasCreds ? "Manage Key" : "Add Key…")) {
                        if isEditing {
                            closeCredentialEditor()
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

                HStack(spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: -1)
                        }
                    } label: {
                        Image(systemName: "chevron.up").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(index == 0)

                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            appState.moveArtworkProvider(providerID, offset: 1)
                        }
                    } label: {
                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(index == total - 1)
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    if providerID == .steamGridDB {
                        SecureField("SteamGridDB API Key", text: $credentialFieldA)
                            .textFieldStyle(.roundedBorder)
                    } else if providerID == .igdb {
                        TextField("Twitch Client ID", text: $credentialFieldA)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Twitch Client Secret", text: $credentialFieldB)
                            .textFieldStyle(.roundedBorder)
                    }
                    if let credentialFeedback {
                        Text(credentialFeedback).font(.caption).foregroundStyle(warningTint)
                    }
                    HStack {
                        Button("Save to Keychain") {
                            let pairs: [(account: String, value: String)] = providerID == .steamGridDB
                                ? [(KeychainAccount.steamGridDBAPIKey, credentialFieldA)]
                                : [(KeychainAccount.igdbClientID, credentialFieldA), (KeychainAccount.igdbClientSecret, credentialFieldB)]
                            if let err = appState.saveSecrets(pairs) {
                                credentialFeedback = err
                            } else {
                                appState.toggleArtworkProvider(providerID, enabled: true)
                                appState.startBackgroundArtworkHydrationIfNeeded(forceRetryAttempted: true)
                                closeCredentialEditor()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)

                        if hasCreds {
                            Button("Remove", role: .destructive) {
                                let accts = providerID == .steamGridDB
                                    ? [KeychainAccount.steamGridDBAPIKey]
                                    : [KeychainAccount.igdbClientID, KeychainAccount.igdbClientSecret]
                                _ = appState.deleteSecrets(forAccounts: accts)
                                closeCredentialEditor()
                            }
                            .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    private func closeCredentialEditor() {
        editingProvider = nil
        credentialFieldA = ""
        credentialFieldB = ""
        credentialFeedback = nil
    }

    // MARK: - Runtimes & Updates Pane

    private var updatesPane: some View {
        let appUpdate = appState.runtimeUpdatesByID["lar-games-app"]
        return Form {
            Section {
                Toggle("Automatically install missing runtimes & cores", isOn: $appState.autoInstallMissingRuntimes)
                Text("Quietly downloads RetroArch, cores, PPSSPP, Dolphin, and Windows game tools in the background with zero popups. Switch emulators are never auto-downloaded (MacGlantine is suggested).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Runtime & Core Storage Folder")
                            .font(.subheadline.weight(.medium))
                        Text(appState.customRuntimesPath ?? "This Mac (Application Support)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(appState.paths.isUsingCustomRuntimesRoot ? "Change…" : "Choose Portable Drive…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        panel.prompt = "Use Folder"
                        if panel.runModal() == .OK, let url = panel.url {
                            Task {
                                runtimeStorageFeedback = await appState.setCustomRuntimesRoot(url.path)
                            }
                        }
                    }
                    .controlSize(.small)
                    if appState.paths.isUsingCustomRuntimesRoot {
                        Button("Use This Mac") {
                            Task {
                                runtimeStorageFeedback = await appState.setCustomRuntimesRoot(nil)
                            }
                        }
                        .controlSize(.small)
                    }
                }

                if let runtimeStorageFeedback {
                    Text(runtimeStorageFeedback)
                        .font(.caption)
                        .foregroundStyle(warningTint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Installed Runtimes & Emulators")
                            .font(.subheadline.weight(.medium))
                        Text("Check versions, install updates, or uninstall & reinstall managed runtimes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Open Runtimes & Updates…") {
                        appState.selectedSection = .runtimes
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Background Runtime Management")
            }

            Section("Application Updates") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lar Games v\(appState.appVersionString)")
                            .font(.subheadline.weight(.semibold))
                        if let appUpdate {
                            switch appUpdate.state {
                            case let .upToDate(ver):
                                Text("Up to date (latest: \(ver))")
                                    .font(.caption)
                                    .foregroundStyle(successTint)
                            case let .updateAvailable(ver, _, _, _):
                                Text("Version \(ver) is available!")
                                    .font(.caption)
                                    .foregroundStyle(accent)
                            case let .checkFailed(err):
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            default:
                                EmptyView()
                            }
                        } else {
                            Text(appDelegate.hasConfiguredUpdaterKey ? "Signed release build (Sparkle 2)" : "Development build")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(appState.isCheckingRuntimeUpdates ? "Checking…" : "Check Now") {
                        Task { await appState.checkAllRuntimeAndAppUpdates() }
                        if appDelegate.hasConfiguredUpdaterKey {
                            appDelegate.checkForUpdates()
                        }
                    }
                    .disabled(appState.isCheckingRuntimeUpdates)
                }

                Toggle("Automatically check for app updates (Sparkle 2)", isOn: $autoChecks)
                    .disabled(!appDelegate.hasConfiguredUpdaterKey)
                    .onChange(of: autoChecks) { _, newValue in
                        appDelegate.automaticallyChecksForUpdates = newValue
                    }
            }
        }
    }

    // MARK: - About Pane (Lar Video `LarSettingsAppHeader` Craft)

    private var aboutPane: some View {
        Form {
            Section {
                HStack {
                    Text("Version")
                    Spacer()
                    Text("\(appState.appVersionString) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("Architecture")
                    Spacer()
                    Text(appState.hostCapabilities.isAppleSilicon ? "Apple Silicon (arm64)" : "Unsupported")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("Updates & Releases")
                    Spacer()
                    Button("Open GitHub Releases…") {
                        NSWorkspace.shared.open(RuntimeUpdateService.larGamesReleasesURL)
                    }
                    .buttonStyle(.link)
                }
            } header: {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    LarLockupView(fontSize: 20)
                    Text("All your games, native on Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        }
    }

    private func statusPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.12)))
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
