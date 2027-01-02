import AppKit
import LarGamesCore
import SwiftUI

enum SetupPlayCategory: String, CaseIterable, Identifiable {
    case steam
    case nintendoSwitch
    case nintendoConsoles
    case playStation
    case segaXboxRetro
    case standaloneMac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steam: return "Steam Games"
        case .nintendoSwitch: return "Nintendo Switch (1 & 2)"
        case .nintendoConsoles: return "Nintendo Consoles & Handhelds"
        case .playStation: return "PlayStation & Handhelds"
        case .segaXboxRetro: return "Sega, Xbox, Atari & Arcade"
        case .standaloneMac: return "Standalone macOS Games"
        }
    }

    var subtitle: String {
        switch self {
        case .steam: return "Mac and Windows Steam games via QR sign-in."
        case .nintendoSwitch: return "Choose from MacGlantine (Switch 1 & 2), Ryubing, Lichii, or Eglantine."
        case .nintendoConsoles: return "NES, SNES, N64, GameCube, Wii, Wii U, GB/GBC/GBA, DS, 3DS, and Virtual Boy."
        case .playStation: return "PS1, PS2, PS3, PSP, and PS Vita with Apple Silicon native emulators."
        case .segaXboxRetro: return "Genesis, Sega CD, 32X, Saturn, Dreamcast, Xbox, PC Engine, Atari, Neo Geo, and Arcade."
        case .standaloneMac: return "Mac .app games outside Steam."
        }
    }

    var icon: String {
        switch self {
        case .steam: return "cloud.fill"
        case .nintendoSwitch: return "rectangle.on.rectangle.angled"
        case .nintendoConsoles: return "gamecontroller.fill"
        case .playStation: return "dpad.fill"
        case .segaXboxRetro: return "opticaldisc.fill"
        case .standaloneMac: return "desktopcomputer"
        }
    }

    var targetSystems: Set<PlatformSystem> {
        switch self {
        case .steam: return [.macOS, .windows]
        case .nintendoSwitch: return [.nintendoSwitch, .nintendoSwitch2]
        case .nintendoConsoles: return [.nes, .snes, .n64, .gameCube, .wii, .wiiU, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .virtualBoy]
        case .playStation: return [.psx, .ps2, .ps3, .psp, .psVita]
        case .segaXboxRetro: return [.genesis, .segaCD, .sega32X, .saturn, .dreamcast, .masterSystem, .gameGear, .xbox, .pcEngine, .atari2600, .atari7800, .atariLynx, .neoGeo, .neoGeoPocket, .wonderSwan, .arcade]
        case .standaloneMac: return [.macOS]
        }
    }
}

/// First-run setup in three steps: what the user plays, the accounts and folders it comes from, then how games open
/// and where emulators are kept.
struct SetupAssistantSheet: View {
    @Bindable var appState: AppState
    let onDismiss: () -> Void

    @State private var step: Int = 0
    @State private var selectedCategories: Set<SetupPlayCategory> = [.steam, .nintendoConsoles]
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

    private var wantsROMs: Bool {
        !selectedCategories.intersection([.nintendoSwitch, .nintendoConsoles, .playStation, .segaXboxRetro]).isEmpty
    }

    var body: some View {
        LarSheet(stepTitle, subtitle: stepSubtitle) {
            LarMarkView(size: 40)
        } content: {
            ScrollView {
                Group {
                    switch step {
                    case 0: chooseSystemsStep
                    case 1: connectAndLocateStep
                    default: displayAndFinishStep
                    }
                }
                .padding(.horizontal, LarSpacing.spacious)
                .padding(.bottom, LarSpacing.spacious)
            }
            .id(step)
            .transition(.opacity)
        } footer: {
            if step > 0 {
                Button("Back") { withAnimation(LarMotion.reveal) { step -= 1 } }
            } else {
                Button("Set Up Later") {
                    appState.hasCompletedOnboarding = true
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            Spacer()
            HStack(spacing: LarSpacing.related) {
                ForEach(0..<3, id: \.self) { index in
                    Circle().fill(index == step ? LarColor.accent : LarColor.track).frame(width: 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(step + 1) of 3")
            Spacer()
            Button(step < 2 ? "Continue" : "Done") {
                if step < 2 { withAnimation(LarMotion.reveal) { step += 1 } } else { finishSetup() }
            }
            .buttonStyle(.borderedProminent)
            .tint(LarTheme.brandFill)
            .keyboardShortcut(.defaultAction)
            .disabled(step == 0 && selectedCategories.isEmpty)
        }
        .frame(width: 720, height: 600)
        .sheet(isPresented: $showingSteamSheet) {
            SteamQRSignInSheet(appState: appState) { showingSteamSheet = false }
        }
        .sheet(isPresented: $showingRASheet) {
            RetroAchievementsSignInSheet(appState: appState) { showingRASheet = false }
        }
        .onAppear(perform: readStorageChoice)
    }

    private var stepTitle: String {
        switch step {
        case 0: "What do you play?"
        case 1: "Bring in Your Games"
        default: "How Games Open"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case 0: "Lar Games sets up only what these need."
        case 1: "Sign in to your accounts and add your game folders. You can do this later too."
        default: "Everything here can be changed in Settings."
        }
    }

    // MARK: - What to play

    private var chooseSystemsStep: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: LarSpacing.standard), count: 2),
            spacing: LarSpacing.standard
        ) {
            ForEach(SetupPlayCategory.allCases) { category in
                let isSelected = selectedCategories.contains(category)
                Button {
                    if isSelected { selectedCategories.remove(category) } else { selectedCategories.insert(category) }
                } label: {
                    HStack(spacing: LarSpacing.standard) {
                        LarIconTile(systemImage: category.icon, tint: isSelected ? LarColor.accent : .secondary, size: 44)
                        VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                            Text(category.title).font(.callout.weight(.semibold))
                            Text(category.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? LarColor.accent : .secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .larCard(isSelected: isSelected)
                    .contentShape(.rect(cornerRadius: LarMetrics.cardCornerRadius))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: - Accounts and folders

    private var connectAndLocateStep: some View {
        LarRowGroup(dividerInset: 64) {
            if selectedCategories.contains(.steam) {
                LarActionRow(
                    "Steam", detail: "Your games with their playtime and achievements. Scan a code with the Steam app.",
                    systemImage: "qrcode",
                    tag: appState.isSteamConnected
                        ? LarTag(appState.steamAccountName ?? "Signed In", systemImage: "checkmark", tint: LarColor.success)
                        : nil
                ) {
                    if appState.isSteamConnected {
                        Button("Sync") { Task { _ = await appState.syncOwnedSteamGames() } }
                    } else {
                        Button("Sign In…") { showingSteamSheet = true }
                    }
                }
            }
            if wantsROMs {
                let count = appState.folders.count(where: { $0.kind == .roms })
                LarActionRow(
                    "Game Folder", detail: "Folders inside it named for a console, like gba, snes, ps2, switch, switch2, or wiiu, are recognized.",
                    systemImage: "folder.fill",
                    tag: count == 0
                        ? nil : LarTag(count == 1 ? "1 added" : "\(count) added", systemImage: "checkmark", tint: LarColor.success)
                ) {
                    Button("Add Folder…") { pickFolder(kind: .roms) }
                }
                LarActionRow(
                    "Apple Silicon Emulators",
                    detail: "Emulators are optional suggestions, never bundled or auto-installed. When you play a console game, you choose which native emulator to use.",
                    systemImage: "gamecontroller.fill",
                    tag: LarTag("On Demand", tint: LarColor.accent)
                ) {
                    EmptyView()
                }
                LarActionRow(
                    "RetroAchievements", detail: "Optional. Earn achievements in classic games.", systemImage: "trophy.fill",
                    tag: appState.raSession.map { LarTag($0.username, systemImage: "checkmark", tint: LarColor.success) }
                ) {
                    Button(appState.raSession == nil ? "Sign In…" : "Manage…") { showingRASheet = true }
                }
                if appState.hasBundledScreenScraperDevCreds { screenScraper }
            }
            if selectedCategories.contains(.standaloneMac) {
                LarActionRow("Mac Games", detail: "A folder of games that aren’t from Steam.", systemImage: "desktopcomputer") {
                    Button("Add Folder…") { pickFolder(kind: .standaloneApps) }
                }
            }
        }
    }

    private var screenScraper: some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarActionRow(
                "ScreenScraper", detail: ssFeedback ?? "Optional. Finds box art for classic games.",
                systemImage: "photo.stack.fill",
                tag: appState.screenScraperUsername.map { LarTag($0, systemImage: "checkmark", tint: LarColor.success) }
            ) {
                EmptyView()
            }
            HStack(spacing: LarSpacing.related) {
                TextField("Username", text: $ssUsername).autocorrectionDisabled(true).textContentType(.username)
                SecureField("Password", text: $ssPassword).textContentType(.password)
                Button(isSavingSS ? "Signing In…" : "Sign In") {
                    Task {
                        isSavingSS = true
                        let error = await appState.signInScreenScraper(username: ssUsername, password: ssPassword)
                        isSavingSS = false
                        if error == nil { ssPassword = "" }
                        ssFeedback = error ?? "Signed in to ScreenScraper."
                    }
                }
                .disabled(isSavingSS || ssUsername.trimmingCharacters(in: .whitespaces).isEmpty || ssPassword.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .padding(.leading, 48)
        }
    }

    // MARK: - Display and storage

    private var displayAndFinishStep: some View {
        VStack(alignment: .leading, spacing: LarSpacing.spacious) {
            DisplayPolicyPicker(selection: $appState.globalDisplayPolicy)
            LarRowGroup(dividerInset: 64) {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    let path = pendingCustomRuntimesPath.flatMap { $0.isEmpty ? nil : $0 }
                    LarActionRow(
                        "Keep Runtimes On", detail: path ?? "This Mac",
                        systemImage: path == nil ? "internaldrive.fill" : "externaldrive.fill"
                    ) {
                        if path != nil {
                            Button("Use This Mac") {
                                pendingCustomRuntimesPath = nil
                                portableScanSummary = nil
                                portableVolumeWarning = nil
                            }
                        }
                        Button("Choose Location…") { pickPortableRuntimesFolder() }
                    }
                    if path != nil {
                        VStack(alignment: .leading, spacing: LarSpacing.related) {
                            Toggle("Keep the Save Vault there too", isOn: $alsoMoveSaveVaultToPortable)
                            if let portableScanSummary { Text(portableScanSummary).foregroundStyle(.secondary) }
                            if let portableVolumeWarning {
                                Text(portableVolumeWarning).foregroundStyle(LarColor.warning)
                            }
                        }
                        .font(.caption)
                        .padding(.leading, 48)
                    }
                }
            }
        }
    }

    private func readStorageChoice() {
        guard !hasInitializedStorageChoice else { return }
        hasInitializedStorageChoice = true
        pendingCustomRuntimesPath = appState.customRuntimesPath
        guard let existingPath = appState.customRuntimesPath, !existingPath.isEmpty else { return }
        portableScanSummary = appState
            .inspectPortableFolder(at: URL(fileURLWithPath: existingPath, isDirectory: true)).summaryText
        if let vaultPath = appState.customSaveVaultPath {
            alsoMoveSaveVaultToPortable = vaultPath.hasPrefix(existingPath)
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

        Task {
            var storageFailed = false
            if needsStorageUpdate {
                if await appState.setCustomRuntimesRoot(chosenPortablePath, alsoMoveSaveVault: shouldMoveVault) != nil {
                    storageFailed = true
                }
            }
            // Prepare Windows Steam tooling when Steam was selected; emulators are never auto-installed.
            if wantsSteam && !storageFailed {
                await appState.autoInstallMissingDependenciesInBackground(
                    for: wantedSystems.intersection([.macOS, .windows]),
                    includeWindowsSteam: true
                )
            }
        }
        onDismiss()
    }
}
