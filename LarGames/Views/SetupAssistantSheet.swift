import AppKit
import LarGamesCore
import SwiftUI

enum SetupPlayCategory: String, CaseIterable, Identifiable {
    case steam
    case retroConsoles
    case gameCubeWii
    case psp
    case nintendoSwitch
    case standaloneMac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steam: return "Steam Games"
        case .retroConsoles: return "Retro Consoles & Handhelds"
        case .gameCubeWii: return "GameCube & Wii"
        case .psp: return "PlayStation Portable"
        case .nintendoSwitch: return "Nintendo Switch (1 & 2)"
        case .standaloneMac: return "Standalone macOS Games"
        }
    }

    var subtitle: String {
        switch self {
        case .steam: return "Mac and Windows Steam games via QR sign-in."
        case .retroConsoles: return "NES, SNES, N64, Game Boy, GBA, DS, PlayStation, Sega, and Arcade."
        case .gameCubeWii: return "Play GameCube and Wii games with Dolphin."
        case .psp: return "Play PSP games with PPSSPP."
        case .nintendoSwitch: return "Works with MacGlantine, Ryujinx, Eden, or Sudachi."
        case .standaloneMac: return "Mac .app games outside Steam."
        }
    }

    var icon: String {
        switch self {
        case .steam: return "cloud.fill"
        case .retroConsoles: return "gamecontroller.fill"
        case .gameCubeWii: return "opticaldisc.fill"
        case .psp: return "dpad.fill"
        case .nintendoSwitch: return "rectangle.on.rectangle.angled"
        case .standaloneMac: return "desktopcomputer"
        }
    }

    var targetSystems: Set<PlatformSystem> {
        switch self {
        case .steam: return [.macOS, .windows]
        case .retroConsoles: return [.nes, .snes, .n64, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .psx, .genesis, .arcade]
        case .gameCubeWii: return [.gameCube, .wii]
        case .psp: return [.psp]
        case .nintendoSwitch: return [.nintendoSwitch]
        case .standaloneMac: return [.macOS]
        }
    }
}

/// Tailored 3-step Setup Assistant that adapts strictly to the games & systems the user wants to play:
/// 1. Pick what you play
/// 2. Connect accounts & folders (Steam QR, ROM folders, optional RetroAchievements & ScreenScraper)
/// 3. Pick Display Policy & auto-install missing managed runtimes in the background (MacGlantine suggested for Switch)
struct SetupAssistantSheet: View {
    @Bindable var appState: AppState
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var step: Int = 0
    @State private var selectedCategories: Set<SetupPlayCategory> = [.steam, .retroConsoles]
    @State private var showingSteamSheet = false
    @State private var showingRASheet = false
    @State private var ssUsername = ""
    @State private var ssPassword = ""
    @State private var ssFeedback: String?
    @State private var isSavingSS = false
    @State private var alsoMoveSaveVaultToPortable = true
    @State private var pendingCustomRuntimesPath: String?
    @State private var hasInitializedStorageChoice = false
    @State private var portableScanSummary: String?
    @State private var portableVolumeWarning: String?

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var wantsROMs: Bool {
        !selectedCategories.intersection([.retroConsoles, .gameCubeWii, .psp, .nintendoSwitch]).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top bar with step indicator
            HStack(spacing: 14) {
                LarMarkView(size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stepTitle)
                        .font(.title3.weight(.bold))
                    Text(stepSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { idx in
                        Capsule()
                            .fill(idx <= step ? accent : Color.primary.opacity(0.14))
                            .frame(width: idx == step ? 24 : 8, height: 6)
                    }
                }
            }
            .padding(22)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if step == 0 {
                        chooseSystemsStep
                    } else if step == 1 {
                        connectAndLocateStep
                    } else {
                        displayAndFinishStep
                    }
                }
                .padding(24)
            }

            Divider()

            HStack {
                if step > 0 {
                    Button("Back") {
                        withAnimation(.easeInOut(duration: 0.16)) { step -= 1 }
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("Skip for Now") {
                        appState.hasCompletedOnboarding = true
                        onDismiss()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if step < 2 {
                    Button("Continue") {
                        withAnimation(.easeInOut(duration: 0.16)) { step += 1 }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedCategories.isEmpty)
                } else {
                    Button(appState.autoInstallMissingRuntimes ? "Finish & Install Runtimes" : "Finish") {
                        finishSetup()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 720, height: 660)
        .sheet(isPresented: $showingSteamSheet) {
            SteamQRSignInSheet(appState: appState) {
                showingSteamSheet = false
            }
        }
        .sheet(isPresented: $showingRASheet) {
            RetroAchievementsSignInSheet(appState: appState) {
                showingRASheet = false
            }
        }
    }

    private var stepTitle: String {
        switch step {
        case 0: return "What do you want to play?"
        case 1: return "Connect Your Libraries"
        default: return "Display & Storage"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case 0: return "Select the platforms you play so Lar Games only sets up what you need."
        case 1: return "Sign in to your accounts and add any local game folders."
        default: return "Choose your default display mode and where managed emulators are stored."
        }
    }

    // MARK: - Step 0: Choose Game Types & Systems

    private var chooseSystemsStep: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(SetupPlayCategory.allCases) { category in
                let isSelected = selectedCategories.contains(category)
                Button {
                    if isSelected {
                        selectedCategories.remove(category)
                    } else {
                        selectedCategories.insert(category)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? LarTheme.brandFill : Color.primary.opacity(0.08))
                                .frame(width: 40, height: 40)
                            Image(systemName: category.icon)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : .secondary)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(category.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? accent : .secondary)
                            }
                            Text(category.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isSelected
                                  ? accent.opacity(colorScheme == .dark ? 0.16 : 0.09)
                                  : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isSelected ? accent : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Step 1: Tailored Connect & Folders

    private var connectAndLocateStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            if selectedCategories.contains(.steam) {
                setupCard(
                    icon: "qrcode.viewfinder",
                    title: "Steam Library & Achievements",
                    badge: appState.isSteamConnected ? "Connected (\(appState.steamAccountName ?? "Steam"))" : nil,
                    description: "Scan a QR code with the Steam Mobile App to browse your games, sync playtime, and track achievements."
                ) {
                    if appState.isSteamConnected {
                        Button("Sync Now") {
                            Task { _ = await appState.syncOwnedSteamGames() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("Sign In with Steam QR…") {
                            showingSteamSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    }
                }
            }

            if wantsROMs {
                let romFolders = appState.folders.filter { $0.kind == .roms }
                setupCard(
                    icon: "folder.badge.plus",
                    title: "ROMs Folder",
                    badge: romFolders.isEmpty ? nil : "\(romFolders.count) folder\(romFolders.count == 1 ? "" : "s") added",
                    description: "Choose your ROMs folder. Console subfolders like gba, snes, psx, gc, psp, and switch are detected automatically."
                ) {
                    Button("Add ROMs Folder…") {
                        pickFolder(kind: .roms)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .controlSize(.small)
                }

                setupCard(
                    icon: "trophy.fill",
                    title: "RetroAchievements (Optional)",
                    badge: appState.raSession.map { $0.hasToken ? "Signed in as \($0.username)" : "API key connected (\($0.username))" },
                    description: "Sign in to earn and track classic console achievements."
                ) {
                    Button(appState.raSession == nil ? "Sign In…" : "Manage…") {
                        showingRASheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if appState.hasBundledScreenScraperDevCreds {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: "photo.stack")
                                .foregroundStyle(accent)
                            Text("ScreenScraper Box Art (Optional)")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            if let user = appState.screenScraperUsername {
                                Text("Signed in as \(user)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                        Text("Sign in with your ScreenScraper account for retro box art and fanart.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField("Username", text: $ssUsername)
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled(true)
                                .textContentType(.username)
                            SecureField("Password", text: $ssPassword)
                                .textFieldStyle(.roundedBorder)
                                .textContentType(.password)
                            Button(isSavingSS ? "Signing In…" : "Sign In") {
                                Task {
                                    isSavingSS = true
                                    let err = await appState.signInScreenScraper(
                                        username: ssUsername,
                                        password: ssPassword
                                    )
                                    isSavingSS = false
                                    if let err {
                                        ssFeedback = err
                                    } else {
                                        ssPassword = ""
                                        ssFeedback = "Signed in to ScreenScraper."
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isSavingSS || ssUsername.trimmingCharacters(in: .whitespaces).isEmpty || ssPassword.isEmpty)
                        }
                        if let ssFeedback {
                            Text(ssFeedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .background(cardBackground)
                    .overlay(cardBorder)
                }
            }

            if selectedCategories.contains(.nintendoSwitch) {
                let switchSummary = appState.runtimeSummaries.first(where: { $0.runnerID == .switchMetal })
                let switchReady = switchSummary?.status.isReady ?? false
                let detectedName: String? = switchSummary?.status.resolvedPath.map {
                    URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
                }
                let activeSwitchProg = appState.activeRuntimeInstalls[RunnerID.switchMetal.rawValue]
                VStack(alignment: .leading, spacing: 10) {
                    setupCard(
                        icon: "rectangle.on.rectangle.angled",
                        title: "Nintendo Switch (1 & 2)",
                        badge: switchReady ? "Ready" : "Installs Automatically",
                        description: switchReady
                            ? "\(detectedName ?? "MacGlantine") is ready to launch Switch games."
                            : "Lar Games will install MacGlantine automatically into your chosen runtime location when you finish setup, or use Ryujinx, Eden, or Sudachi if installed."
                    ) {
                        EmptyView()
                    }
                    if let activeSwitchProg {
                        RuntimeProgressInlineView(
                            progress: activeSwitchProg,
                            compact: true,
                            onCancel: {
                                appState.cancelRuntimeInstall(id: RunnerID.switchMetal.rawValue)
                            }
                        )
                    }
                }
            }

            if selectedCategories.contains(.standaloneMac) {
                setupCard(
                    icon: "desktopcomputer",
                    title: "Standalone macOS Games",
                    badge: nil,
                    description: "Add a folder containing macOS .app games."
                ) {
                    Button("Add Folder…") {
                        pickFolder(kind: .standaloneApps)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - Step 2: Display Policy & Automatic Background Runtime Setup

    private var displayAndFinishStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Default Display Mode")
                    .font(.headline)
                Text("You can change this anytime in Settings or per game.")
                    .font(.caption)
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

            VStack(alignment: .leading, spacing: 10) {
                let isCustomLocation = pendingCustomRuntimesPath != nil && !(pendingCustomRuntimesPath?.isEmpty ?? true)
                HStack {
                    Image(systemName: isCustomLocation ? "folder.fill" : "internaldrive.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Runtime Location")
                            .font(.subheadline.weight(.semibold))
                        Text("Store managed emulators and cores on this Mac, or choose another folder such as an external drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    if !isCustomLocation {
                        Button {
                            pendingCustomRuntimesPath = nil
                            portableScanSummary = nil
                            portableVolumeWarning = nil
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("This Mac (Default)")
                            }
                            .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)

                        Button {
                            pickPortableRuntimesFolder()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.plus")
                                Text("Choose Location…")
                            }
                            .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            pendingCustomRuntimesPath = nil
                            portableScanSummary = nil
                            portableVolumeWarning = nil
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "internaldrive")
                                Text("This Mac (Default)")
                            }
                            .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.bordered)

                        Button {
                            pickPortableRuntimesFolder()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("Change Location…")
                            }
                            .font(.callout.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                    }
                }

                if let customPath = pendingCustomRuntimesPath, !customPath.isEmpty {
                    Text(customPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Toggle("Also store Save Vault in this location", isOn: $alsoMoveSaveVaultToPortable)
                        .font(.caption)
                }
                if let portableScanSummary {
                    Text(portableScanSummary)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(accent)
                }
                if let portableVolumeWarning {
                    Text(portableVolumeWarning)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(cardBackground)
            .overlay(cardBorder)
            .onAppear {
                if !hasInitializedStorageChoice {
                    hasInitializedStorageChoice = true
                    pendingCustomRuntimesPath = appState.customRuntimesPath
                    if let existingPath = appState.customRuntimesPath, !existingPath.isEmpty {
                        let inspection = appState.inspectPortableFolder(at: URL(fileURLWithPath: existingPath, isDirectory: true))
                        portableScanSummary = inspection.summaryText
                        if let vaultPath = appState.customSaveVaultPath {
                            alsoMoveSaveVaultToPortable = vaultPath.hasPrefix(existingPath)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Automatically install missing emulators and cores", isOn: $appState.autoInstallMissingRuntimes)
                    .toggleStyle(.switch)
                Text("Downloads only what's needed for the systems you selected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(cardBackground)
            .overlay(cardBorder)
        }
    }

    private func setupCard<Trailing: View>(
        icon: String,
        title: String,
        badge: String?,
        description: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.12)))
                    }
                }
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            trailing()
        }
        .padding(14)
        .background(cardBackground)
        .overlay(cardBorder)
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

    private func pickPortableRuntimesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Location"
        if panel.runModal() == .OK, let url = panel.url {
            pendingCustomRuntimesPath = url.path
            let inspection = appState.inspectPortableFolder(at: url)
            portableScanSummary = inspection.summaryText
            let supportsSymlinks = (try? url.resourceValues(forKeys: [.volumeSupportsSymbolicLinksKey]).volumeSupportsSymbolicLinks) ?? true
            portableVolumeWarning = supportsSymlinks
                ? nil
                : "Some emulators may not work on this drive. For best results, choose a folder on your Mac or an APFS-formatted drive."
        }
    }

    private func finishSetup() {
        appState.hasCompletedOnboarding = true
        let wantedSystems = selectedCategories.reduce(into: Set<PlatformSystem>()) { acc, cat in
            acc.formUnion(cat.targetSystems)
        }
        let wantsSteam = selectedCategories.contains(.steam)
        let chosenPortablePath = pendingCustomRuntimesPath
        let shouldMoveVault = (chosenPortablePath != nil && !(chosenPortablePath?.isEmpty ?? true)) && alsoMoveSaveVaultToPortable
        let vaultCurrentlyInChosenRoot: Bool = {
            guard let existingRoot = appState.customRuntimesPath, !existingRoot.isEmpty,
                  let existingVault = appState.customSaveVaultPath, !existingVault.isEmpty
            else { return false }
            let normRoot = URL(fileURLWithPath: existingRoot, isDirectory: true).standardizedFileURL.path
            let normVault = URL(fileURLWithPath: existingVault, isDirectory: true).standardizedFileURL.path
            let prefix = normRoot.hasSuffix("/") ? normRoot : normRoot + "/"
            return normVault == normRoot || normVault.hasPrefix(prefix)
        }()
        let needsStorageUpdate = (chosenPortablePath != appState.customRuntimesPath)
            || shouldMoveVault
            || (vaultCurrentlyInChosenRoot && !alsoMoveSaveVaultToPortable)
        let shouldAutoInstall = appState.autoInstallMissingRuntimes

        Task {
            var storageFailed = false
            if needsStorageUpdate {
                if await appState.setCustomRuntimesRoot(chosenPortablePath, alsoMoveSaveVault: shouldMoveVault) != nil {
                    storageFailed = true
                }
            }
            if shouldAutoInstall && !storageFailed {
                await appState.autoInstallMissingDependenciesInBackground(
                    for: wantedSystems,
                    includeWindowsSteam: wantsSteam
                )
            }
        }
        onDismiss()
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
}
