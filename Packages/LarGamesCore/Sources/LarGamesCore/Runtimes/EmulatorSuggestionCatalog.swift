import Foundation

/// Upstream release metadata for an Apple Silicon native emulator suggestion.
/// Used ONLY after the user explicitly chooses to install or update an emulator in-app.
public enum EmulatorUpstreamSource: Sendable, Equatable {
    case githubRelease(
        owner: String,
        repo: String,
        includePrereleases: Bool,
        assetNameSubstrings: [String],
        allowedExtensions: [String]
    )
    case retroArchStableMetal
    case dolphinStableTags
    case externalReleasesPage(URL)
}

/// How a standalone macOS `.app` emulator accepts a ROM path and display flags on launch.
public struct EmulatorLaunchSpec: Sendable, Equatable {
    public enum ROMArgumentStyle: Sendable, Equatable {
        /// Passes `<romPath>` as a positional argument.
        case positional
        /// Passes `<flag> <romPath>` (e.g. `-g <rom>`, `-dvd_path <rom>`, `--boot <rom>`).
        case flagged(String)
    }

    /// Passed in every display mode, such as the option to open the game without the emulator's own window.
    public let baseArguments: [String]
    public let fullscreenFlag: String?
    public let windowedFlag: String?
    public let romStyle: ROMArgumentStyle
    public let defaultSaveSubpathRelativeToHome: String?
    public let saveNote: String?

    public init(
        baseArguments: [String] = [],
        fullscreenFlag: String? = nil,
        windowedFlag: String? = nil,
        romStyle: ROMArgumentStyle = .positional,
        defaultSaveSubpathRelativeToHome: String? = nil,
        saveNote: String? = nil
    ) {
        self.baseArguments = baseArguments
        self.fullscreenFlag = fullscreenFlag
        self.windowedFlag = windowedFlag
        self.romStyle = romStyle
        self.defaultSaveSubpathRelativeToHome = defaultSaveSubpathRelativeToHome
        self.saveNote = saveNote
    }
}

/// Curated suggestion for a third-party, strictly Apple Silicon native (`arm64` / Universal) emulator.
/// Lar Games never bundles or auto-installs emulators; users pick from these suggestions per console or per game.
public struct EmulatorSuggestion: Sendable, Equatable, Identifiable {
    public var id: RunnerID { runnerID }
    public let runnerID: RunnerID
    public let displayName: String
    public let scopeSummary: String
    public let tagline: String
    public let supportedSystems: Set<PlatformSystem>
    public let appBundleNames: [String]
    public let managedRuntimeID: String
    public let officialWebsiteURL: URL
    public let releasesPageURL: URL
    public let upstreamSource: EmulatorUpstreamSource
    public let expectedTeamID: String?
    public let launchSpec: EmulatorLaunchSpec

    public init(
        runnerID: RunnerID,
        displayName: String,
        scopeSummary: String,
        tagline: String,
        supportedSystems: Set<PlatformSystem>,
        appBundleNames: [String],
        managedRuntimeID: String,
        officialWebsiteURL: URL,
        releasesPageURL: URL,
        upstreamSource: EmulatorUpstreamSource,
        expectedTeamID: String? = nil,
        launchSpec: EmulatorLaunchSpec = EmulatorLaunchSpec()
    ) {
        self.runnerID = runnerID
        self.displayName = displayName
        self.scopeSummary = scopeSummary
        self.tagline = tagline
        self.supportedSystems = supportedSystems
        self.appBundleNames = appBundleNames
        self.managedRuntimeID = managedRuntimeID
        self.officialWebsiteURL = officialWebsiteURL
        self.releasesPageURL = releasesPageURL
        self.upstreamSource = upstreamSource
        self.expectedTeamID = expectedTeamID
        self.launchSpec = launchSpec
    }
}

/// One suggested Apple Silicon native emulator option for a specific console.
public struct ConsoleEmulatorOption: Sendable, Equatable, Identifiable {
    public var id: RunnerID { suggestion.runnerID }
    public let suggestion: EmulatorSuggestion
    public let isRecommended: Bool
    public let note: String

    public init(suggestion: EmulatorSuggestion, isRecommended: Bool, note: String) {
        self.suggestion = suggestion
        self.isRecommended = isRecommended
        self.note = note
    }
}

/// Authoritative catalog of strictly Apple Silicon (`arm64` / Universal) native emulator suggestions.
/// Every console lists multiple choices where available with one clearly marked Recommended.
/// Rosetta 2 / x86-only emulators are intentionally excluded.
public enum EmulatorSuggestionCatalog: Sendable {
    public static let allSuggestions: [EmulatorSuggestion] = [
        // MARK: - Nintendo Switch 1 & 2
        EmulatorSuggestion(
            runnerID: .switchMetal,
            displayName: "MacGlantine",
            scopeSummary: "Switch 1 & 2",
            tagline: "Native SwiftUI + Metal (KosmicKrisp) emulator supporting both Switch 1 and Switch 2.",
            supportedSystems: [.nintendoSwitch, .nintendoSwitch2],
            appBundleNames: ["MacGlantine"],
            managedRuntimeID: "switch-metal",
            officialWebsiteURL: URL(string: "https://github.com/ScriptType/MacGlantine")!,
            releasesPageURL: URL(string: "https://github.com/ScriptType/MacGlantine/releases")!,
            upstreamSource: .githubRelease(
                owner: "ScriptType",
                repo: "MacGlantine",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "osx"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "--fullscreen",
                romStyle: .flagged("-g")
            )
        ),
        EmulatorSuggestion(
            runnerID: .ryubing,
            displayName: "Ryubing",
            scopeSummary: "Switch 1",
            tagline: "Dedicated Nintendo Switch 1 emulator (Ryujinx continuation) with native Apple Silicon support.",
            supportedSystems: [.nintendoSwitch],
            appBundleNames: ["Ryubing", "Ryujinx"],
            managedRuntimeID: "ryubing",
            officialWebsiteURL: URL(string: "https://ryujinx.app")!,
            releasesPageURL: URL(string: "https://git.ryujinx.app/ryubing/ryujinx/-/releases")!,
            upstreamSource: .externalReleasesPage(URL(string: "https://git.ryujinx.app/ryubing/ryujinx/-/releases")!),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "--fullscreen",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/Ryujinx/bis/user/save",
                saveNote: "Shared Ryubing / Ryujinx Switch save folder."
            )
        ),
        EmulatorSuggestion(
            runnerID: .lichii,
            displayName: "Lichii",
            scopeSummary: "Switch 1 & 2",
            tagline: "Native arm64 macOS emulator for Switch 1 and Switch 2 titles.",
            supportedSystems: [.nintendoSwitch, .nintendoSwitch2],
            appBundleNames: ["Lichii"],
            managedRuntimeID: "lichii",
            officialWebsiteURL: URL(string: "https://github.com/zortos293/Lichii")!,
            releasesPageURL: URL(string: "https://github.com/zortos293/Lichii/releases")!,
            upstreamSource: .githubRelease(
                owner: "zortos293",
                repo: "Lichii",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "arm64", "osx"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                romStyle: .flagged("-g")
            )
        ),
        EmulatorSuggestion(
            runnerID: .eglantine,
            displayName: "Eglantine",
            scopeSummary: "Switch 1 & 2",
            tagline: "Community Switch 1 & 2 emulator with native macOS arm64 builds.",
            supportedSystems: [.nintendoSwitch, .nintendoSwitch2],
            appBundleNames: ["Eglantine"],
            managedRuntimeID: "eglantine",
            officialWebsiteURL: URL(string: "https://github.com/Eglantine-Community/Eglantine")!,
            releasesPageURL: URL(string: "https://github.com/Eglantine-Community/Eglantine/releases")!,
            upstreamSource: .githubRelease(
                owner: "Eglantine-Community",
                repo: "Eglantine",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "arm64"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                romStyle: .flagged("-g")
            )
        ),

        // MARK: - Nintendo Wii U, Wii & GameCube
        EmulatorSuggestion(
            runnerID: .cemu,
            displayName: "Cemu",
            scopeSummary: "Wii U",
            tagline: "Native Apple Silicon Wii U emulator with Metal rendering.",
            supportedSystems: [.wiiU],
            appBundleNames: ["Cemu"],
            managedRuntimeID: "cemu",
            officialWebsiteURL: URL(string: "https://cemu.info")!,
            releasesPageURL: URL(string: "https://github.com/cemu-project/Cemu/releases")!,
            upstreamSource: .githubRelease(
                owner: "cemu-project",
                repo: "Cemu",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "arm64"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                romStyle: .flagged("-g"),
                defaultSaveSubpathRelativeToHome: "Library/Application Support/Cemu/mlc01/usr/save",
                saveNote: "Shared Cemu Wii U save container."
            )
        ),
        EmulatorSuggestion(
            runnerID: .dolphin,
            displayName: "Dolphin",
            scopeSummary: "GameCube & Wii",
            tagline: "Universal Apple Silicon emulator with native Metal graphics for GameCube and Wii.",
            supportedSystems: [.gameCube, .wii],
            appBundleNames: ["Dolphin"],
            managedRuntimeID: "dolphin",
            officialWebsiteURL: URL(string: "https://dolphin-emu.org")!,
            releasesPageURL: URL(string: "https://dolphin-emu.org/download/")!,
            upstreamSource: .dolphinStableTags,
            expectedTeamID: "97835T4369"
        ),

        // MARK: - Nintendo 3DS & DS
        EmulatorSuggestion(
            runnerID: .azahar,
            displayName: "Azahar",
            scopeSummary: "Nintendo 3DS",
            tagline: "Native Apple Silicon Nintendo 3DS emulator continuing Citra's legacy.",
            supportedSystems: [.n3ds],
            appBundleNames: ["Azahar", "azahar"],
            managedRuntimeID: "azahar",
            officialWebsiteURL: URL(string: "https://azahar-emu.org")!,
            releasesPageURL: URL(string: "https://github.com/azahar-emu/azahar/releases")!,
            upstreamSource: .githubRelease(
                owner: "azahar-emu",
                repo: "azahar",
                includePrereleases: false,
                assetNameSubstrings: ["macos-arm64", "macos-universal", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                windowedFlag: "-w",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/Azahar/sdmc",
                saveNote: "Shared Azahar 3DS SD card save container."
            )
        ),
        EmulatorSuggestion(
            runnerID: .panda3ds,
            displayName: "Panda3DS",
            scopeSummary: "Nintendo 3DS",
            tagline: "Lightweight Universal Apple Silicon 3DS emulator with a native Metal GPU backend.",
            supportedSystems: [.n3ds],
            appBundleNames: ["Panda3DS", "Alber"],
            managedRuntimeID: "panda3ds",
            officialWebsiteURL: URL(string: "https://panda3ds.com")!,
            releasesPageURL: URL(string: "https://github.com/wheremyfoodat/Panda3DS/releases")!,
            upstreamSource: .githubRelease(
                owner: "wheremyfoodat",
                repo: "Panda3DS",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "mac", "universal", "arm64"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                romStyle: .positional
            )
        ),
        EmulatorSuggestion(
            runnerID: .melonDS,
            displayName: "melonDS",
            scopeSummary: "Nintendo DS",
            tagline: "Standalone Apple Silicon Nintendo DS emulator with an arm64 JIT compiler.",
            supportedSystems: [.nds],
            appBundleNames: ["melonDS"],
            managedRuntimeID: "melonds",
            officialWebsiteURL: URL(string: "https://melonds.kuribo64.net")!,
            releasesPageURL: URL(string: "https://github.com/melonDS-emu/melonDS/releases")!,
            upstreamSource: .githubRelease(
                owner: "melonDS-emu",
                repo: "melonDS",
                includePrereleases: false,
                assetNameSubstrings: ["macos-arm64", "macos-universal", "macOS", "macos"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                romStyle: .positional
            )
        ),

        // MARK: - Nintendo Game Boy / GBC / GBA
        EmulatorSuggestion(
            runnerID: .mgba,
            displayName: "mGBA",
            scopeSummary: "GBA, GBC & GB",
            tagline: "Fast, accurate standalone Game Boy Advance, Color, and Game Boy emulator for Apple Silicon.",
            supportedSystems: [.gameBoyAdvance, .gameBoyColor, .gameBoy],
            appBundleNames: ["mGBA"],
            managedRuntimeID: "mgba",
            officialWebsiteURL: URL(string: "https://mgba.io")!,
            releasesPageURL: URL(string: "https://github.com/mgba-emu/mgba/releases")!,
            upstreamSource: .githubRelease(
                owner: "mgba-emu",
                repo: "mgba",
                includePrereleases: false,
                assetNameSubstrings: ["osx", "macos", "arm64", "universal"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-f",
                romStyle: .positional
            )
        ),
        EmulatorSuggestion(
            runnerID: .sameBoy,
            displayName: "SameBoy",
            scopeSummary: "Game Boy & GBC",
            tagline: "Native Cocoa Universal Game Boy & Game Boy Color emulator known for hardware accuracy.",
            supportedSystems: [.gameBoy, .gameBoyColor],
            appBundleNames: ["SameBoy"],
            managedRuntimeID: "sameboy",
            officialWebsiteURL: URL(string: "https://sameboy.github.io")!,
            releasesPageURL: URL(string: "https://github.com/LIJI32/SameBoy/releases")!,
            upstreamSource: .githubRelease(
                owner: "LIJI32",
                repo: "SameBoy",
                includePrereleases: false,
                assetNameSubstrings: ["cocoa", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                romStyle: .positional
            )
        ),

        // MARK: - PlayStation Family (PS1, PS2, PS3, PSP, PS Vita)
        EmulatorSuggestion(
            runnerID: .duckStation,
            displayName: "DuckStation",
            scopeSummary: "PlayStation",
            tagline: "Universal Apple Silicon PS1 emulator with native Metal upscaling and widescreen hacks.",
            supportedSystems: [.psx],
            appBundleNames: ["DuckStation"],
            managedRuntimeID: "duckstation",
            officialWebsiteURL: URL(string: "https://www.duckstation.org")!,
            releasesPageURL: URL(string: "https://github.com/stenzek/duckstation/releases")!,
            upstreamSource: .githubRelease(
                owner: "stenzek",
                repo: "duckstation",
                includePrereleases: true,
                assetNameSubstrings: ["mac", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-fullscreen",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/DuckStation/memcards",
                saveNote: "Shared DuckStation PlayStation memory cards."
            )
        ),
        EmulatorSuggestion(
            runnerID: .armsx2,
            displayName: "ARMSX2",
            scopeSummary: "PlayStation 2",
            tagline: "Native Apple Silicon arm64 PlayStation 2 emulator with ARM64 JIT and Metal support.",
            supportedSystems: [.ps2],
            appBundleNames: ["ARMSX2"],
            managedRuntimeID: "armsx2",
            officialWebsiteURL: URL(string: "https://github.com/ARMSX2/ARMSX2")!,
            releasesPageURL: URL(string: "https://github.com/ARMSX2/ARMSX2/releases")!,
            upstreamSource: .githubRelease(
                owner: "ARMSX2",
                repo: "ARMSX2",
                includePrereleases: true,
                assetNameSubstrings: ["macos-arm64", "macos"],
                allowedExtensions: ["tar.xz", "tar.gz", "zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-fullscreen",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/ARMSX2/memcards",
                saveNote: "Shared ARMSX2 PlayStation 2 memory cards."
            )
        ),
        EmulatorSuggestion(
            runnerID: .playPS2,
            displayName: "Play!",
            scopeSummary: "PlayStation 2",
            tagline: "Native Apple Silicon PlayStation 2 emulator with HLE (no external BIOS file needed).",
            supportedSystems: [.ps2],
            appBundleNames: ["Play"],
            managedRuntimeID: "play-ps2",
            officialWebsiteURL: URL(string: "https://purei.org")!,
            releasesPageURL: URL(string: "https://github.com/jpd002/Play-/releases")!,
            upstreamSource: .githubRelease(
                owner: "jpd002",
                repo: "Play-",
                includePrereleases: true,
                assetNameSubstrings: ["macos", "osx", "arm64"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                romStyle: .flagged("--disc")
            )
        ),
        EmulatorSuggestion(
            runnerID: .rpcs3,
            displayName: "RPCS3",
            scopeSummary: "PlayStation 3",
            tagline: "Official native Apple Silicon (arm64) PlayStation 3 emulator.",
            supportedSystems: [.ps3],
            appBundleNames: ["RPCS3"],
            managedRuntimeID: "rpcs3",
            officialWebsiteURL: URL(string: "https://rpcs3.net")!,
            releasesPageURL: URL(string: "https://github.com/RPCS3/rpcs3-binaries-mac-arm64/releases")!,
            upstreamSource: .githubRelease(
                owner: "RPCS3",
                repo: "rpcs3-binaries-mac-arm64",
                includePrereleases: true,
                assetNameSubstrings: ["macos_arm64", "arm64", "mac"],
                allowedExtensions: ["dmg", "zip", "tar.gz"]
            ),
            launchSpec: EmulatorLaunchSpec(
                baseArguments: ["--no-gui"],
                fullscreenFlag: "--fullscreen",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/rpcs3/dev_hdd0/home/00000001/savedata",
                saveNote: "Shared RPCS3 PlayStation 3 save container."
            )
        ),
        EmulatorSuggestion(
            runnerID: .ppsspp,
            displayName: "PPSSPP",
            scopeSummary: "PlayStation Portable",
            tagline: "Universal Apple Silicon PSP emulator with fast Metal rendering.",
            supportedSystems: [.psp],
            appBundleNames: ["PPSSPPSDL", "PPSSPP"],
            managedRuntimeID: "ppsspp",
            officialWebsiteURL: URL(string: "https://www.ppsspp.org")!,
            releasesPageURL: URL(string: "https://github.com/hrydgard/ppsspp/releases")!,
            upstreamSource: .githubRelease(
                owner: "hrydgard",
                repo: "ppsspp",
                includePrereleases: false,
                assetNameSubstrings: ["macos", "osx"],
                allowedExtensions: ["zip", "dmg"]
            )
        ),
        EmulatorSuggestion(
            runnerID: .vita3k,
            displayName: "Vita3K",
            scopeSummary: "PlayStation Vita",
            tagline: "Native Apple Silicon PlayStation Vita emulator.",
            supportedSystems: [.psVita],
            appBundleNames: ["Vita3K"],
            managedRuntimeID: "vita3k",
            officialWebsiteURL: URL(string: "https://vita3k.org")!,
            releasesPageURL: URL(string: "https://github.com/Vita3K/Vita3K-builds/releases")!,
            upstreamSource: .githubRelease(
                owner: "Vita3K",
                repo: "Vita3K-builds",
                includePrereleases: true,
                assetNameSubstrings: ["macos-arm64", "macos"],
                allowedExtensions: ["dmg", "zip"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "--fullscreen",
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/Vita3K/Vita3K/ux0/user/00/savedata",
                saveNote: "Shared Vita3K PlayStation Vita save container."
            )
        ),

        // MARK: - Xbox & Sega Dreamcast
        EmulatorSuggestion(
            runnerID: .xemu,
            displayName: "xemu",
            scopeSummary: "Xbox",
            tagline: "Universal Apple Silicon original Xbox emulator.",
            supportedSystems: [.xbox],
            appBundleNames: ["xemu"],
            managedRuntimeID: "xemu",
            officialWebsiteURL: URL(string: "https://xemu.app")!,
            releasesPageURL: URL(string: "https://github.com/xemu-project/xemu/releases")!,
            upstreamSource: .githubRelease(
                owner: "xemu-project",
                repo: "xemu",
                includePrereleases: false,
                assetNameSubstrings: ["macos-universal", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "-full-screen",
                romStyle: .flagged("-dvd_path")
            )
        ),
        EmulatorSuggestion(
            runnerID: .flycast,
            displayName: "Flycast",
            scopeSummary: "Dreamcast",
            tagline: "Native Apple Silicon Dreamcast emulator with Metal and MetalFX upscaling.",
            supportedSystems: [.dreamcast],
            appBundleNames: ["Flycast"],
            managedRuntimeID: "flycast",
            officialWebsiteURL: URL(string: "https://github.com/flyinghead/flycast")!,
            releasesPageURL: URL(string: "https://github.com/flyinghead/flycast/releases")!,
            upstreamSource: .githubRelease(
                owner: "flyinghead",
                repo: "flycast",
                includePrereleases: false,
                assetNameSubstrings: ["macos", "mac"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                romStyle: .positional,
                defaultSaveSubpathRelativeToHome: "Library/Application Support/Flycast/data",
                saveNote: "Shared Flycast Dreamcast VMU save data."
            )
        ),

        // MARK: - Multi-System Emulators (RetroArch, ares, Mesen)
        EmulatorSuggestion(
            runnerID: .retroArch,
            displayName: "RetroArch",
            scopeSummary: "Multi-System",
            tagline: "Universal Metal frontend with native arm64 cores and built-in RetroAchievements support.",
            supportedSystems: [
                .nes, .snes, .n64, .gameCube, .wii,
                .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .virtualBoy,
                .psx, .psp,
                .masterSystem, .genesis, .segaCD, .sega32X, .saturn, .dreamcast, .gameGear,
                .pcEngine, .atari2600, .atari7800, .atariLynx,
                .neoGeo, .neoGeoPocket, .wonderSwan, .arcade,
            ],
            appBundleNames: ["RetroArch"],
            managedRuntimeID: "retroarch",
            officialWebsiteURL: URL(string: "https://www.retroarch.com")!,
            releasesPageURL: URL(string: "https://github.com/libretro/RetroArch/releases")!,
            upstreamSource: .retroArchStableMetal,
            expectedTeamID: "UK699V5ZS8"
        ),
        EmulatorSuggestion(
            runnerID: .ares,
            displayName: "ares",
            scopeSummary: "Multi-System",
            tagline: "Accuracy-focused Universal Apple Silicon multi-system emulator with a native Metal driver.",
            supportedSystems: [
                .nes, .snes, .n64,
                .gameBoy, .gameBoyColor, .gameBoyAdvance,
                .psx,
                .masterSystem, .genesis, .segaCD, .sega32X, .saturn, .gameGear,
                .pcEngine, .atari2600,
                .neoGeo, .neoGeoPocket, .wonderSwan,
            ],
            appBundleNames: ["ares"],
            managedRuntimeID: "ares",
            officialWebsiteURL: URL(string: "https://ares-emu.net")!,
            releasesPageURL: URL(string: "https://github.com/ares-emulator/ares/releases")!,
            upstreamSource: .githubRelease(
                owner: "ares-emulator",
                repo: "ares",
                includePrereleases: false,
                assetNameSubstrings: ["macos-universal", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "--fullscreen",
                romStyle: .positional
            )
        ),
        EmulatorSuggestion(
            runnerID: .mesen,
            displayName: "Mesen",
            scopeSummary: "Multi-System",
            tagline: "High-accuracy native Apple Silicon emulator for NES, SNES, Game Boy, GBA, PC Engine, and more.",
            supportedSystems: [
                .nes, .snes, .gameBoy, .gameBoyColor, .gameBoyAdvance,
                .pcEngine, .masterSystem, .gameGear, .wonderSwan,
            ],
            appBundleNames: ["Mesen"],
            managedRuntimeID: "mesen",
            officialWebsiteURL: URL(string: "https://www.mesen.ca")!,
            releasesPageURL: URL(string: "https://github.com/SourMesen/Mesen2/releases")!,
            upstreamSource: .githubRelease(
                owner: "SourMesen",
                repo: "Mesen2",
                includePrereleases: true,
                assetNameSubstrings: ["macos-arm64", "osx-arm64", "apple-silicon", "macos"],
                allowedExtensions: ["zip", "dmg"]
            ),
            launchSpec: EmulatorLaunchSpec(
                fullscreenFlag: "--fullscreen",
                romStyle: .positional
            )
        ),
    ]

    public static let suggestionsByID: [RunnerID: EmulatorSuggestion] = Dictionary(
        uniqueKeysWithValues: allSuggestions.map { ($0.runnerID, $0) }
    )

    public static func suggestion(for runnerID: RunnerID) -> EmulatorSuggestion? {
        suggestionsByID[runnerID]
    }

    /// Returns all Apple Silicon native emulator options for `system`, with the Recommended choice first.
    public static func options(for system: PlatformSystem) -> [ConsoleEmulatorOption] {
        guard system.isEmulated, system != .other else { return [] }

        let orderedSpecs: [(RunnerID, String)] = switch system {
        case .nintendoSwitch:
            [
                (.switchMetal, "Recommended · Runs both Switch 1 & 2 natively on Apple Silicon with Metal."),
                (.ryubing, "Switch 1 only · Mature compatibility (Ryujinx continuation)."),
                (.lichii, "Switch 1 & 2 · Native arm64 alternative."),
                (.eglantine, "Switch 1 & 2 · Community native arm64 build."),
            ]
        case .nintendoSwitch2:
            [
                (.switchMetal, "Recommended · Runs both Switch 1 & 2 natively on Apple Silicon with Metal."),
                (.lichii, "Switch 1 & 2 · Native arm64 alternative."),
                (.eglantine, "Switch 1 & 2 · Community native arm64 build."),
            ]
        case .wiiU:
            [
                (.cemu, "Recommended · Official native Apple Silicon Wii U emulator with Metal."),
            ]
        case .gameCube, .wii:
            [
                (.dolphin, "Recommended · Official Universal Apple Silicon Metal emulator."),
                (.retroArch, "Multi-system · Uses the Dolphin arm64 libretro core."),
            ]
        case .n3ds:
            [
                (.azahar, "Recommended · Native Apple Silicon 3DS emulator."),
                (.panda3ds, "Standalone · Lightweight Universal Metal 3DS emulator."),
                (.retroArch, "Multi-system · Uses the Azahar arm64 libretro core."),
            ]
        case .nds:
            [
                (.melonDS, "Recommended · Standalone arm64 JIT Nintendo DS emulator."),
                (.retroArch, "Multi-system · melonDS DS core with RetroAchievements support."),
            ]
        case .gameBoy, .gameBoyColor:
            [
                (.sameBoy, "Recommended · Native Cocoa accuracy-focused emulator."),
                (.mgba, "Standalone · Fast native Apple Silicon handheld emulator."),
                (.retroArch, "Multi-system · Gambatte core with automatic RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
                (.mesen, "Multi-system · High-accuracy native arm64 emulator."),
            ]
        case .gameBoyAdvance:
            [
                (.mgba, "Recommended · Dedicated native Apple Silicon GBA emulator."),
                (.retroArch, "Multi-system · mGBA core with automatic RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
                (.mesen, "Multi-system · High-accuracy native arm64 emulator."),
            ]
        case .nes:
            [
                (.retroArch, "Recommended · Mesen core with automatic RetroAchievements."),
                (.mesen, "Standalone · High-accuracy native Apple Silicon emulator."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
            ]
        case .snes:
            [
                (.retroArch, "Recommended · Snes9x core with automatic RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
                (.mesen, "Multi-system · High-accuracy native Apple Silicon emulator."),
            ]
        case .n64:
            [
                (.retroArch, "Recommended · Mupen64Plus-Next core with automatic RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal N64 emulator."),
            ]
        case .psx:
            [
                (.duckStation, "Recommended · Standalone Universal Metal PS1 emulator."),
                (.retroArch, "Multi-system · SwanStation core with automatic RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
            ]
        case .ps2:
            [
                (.armsx2, "Recommended · Native arm64 JIT PlayStation 2 emulator with Metal."),
                (.playPS2, "Standalone · Native Apple Silicon HLE emulator (no BIOS required)."),
            ]
        case .ps3:
            [
                (.rpcs3, "Recommended · Official native Apple Silicon PS3 emulator."),
            ]
        case .psp:
            [
                (.ppsspp, "Recommended · Official Universal Metal PSP emulator."),
                (.retroArch, "Multi-system · Uses the PPSSPP arm64 libretro core."),
            ]
        case .psVita:
            [
                (.vita3k, "Recommended · Official native Apple Silicon PS Vita emulator."),
            ]
        case .xbox:
            [
                (.xemu, "Recommended · Official Universal Apple Silicon Xbox emulator."),
            ]
        case .dreamcast:
            [
                (.flycast, "Recommended · Standalone Apple Silicon MetalFX emulator."),
                (.retroArch, "Multi-system · Flycast core with RetroAchievements."),
            ]
        case .saturn, .genesis, .segaCD, .sega32X, .atari2600, .neoGeo, .neoGeoPocket:
            [
                (.retroArch, "Recommended · Native arm64 libretro core with RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
            ]
        case .masterSystem, .gameGear, .pcEngine, .wonderSwan:
            [
                (.retroArch, "Recommended · Native arm64 libretro core with RetroAchievements."),
                (.ares, "Multi-system · Accuracy-focused Universal Metal emulator."),
                (.mesen, "Multi-system · High-accuracy native Apple Silicon emulator."),
            ]
        case .atari7800, .atariLynx, .virtualBoy, .arcade:
            [
                (.retroArch, "Recommended · Native arm64 libretro core with RetroAchievements."),
            ]
        case .macOS, .windows, .other:
            []
        }

        return orderedSpecs.enumerated().compactMap { index, pair in
            guard let suggestion = suggestionsByID[pair.0] else { return nil }
            return ConsoleEmulatorOption(
                suggestion: suggestion,
                isRecommended: index == 0,
                note: pair.1
            )
        }
    }

    public static func recommendedRunnerID(for system: PlatformSystem) -> RunnerID {
        switch system {
        case .macOS: return .nativeMacOS
        case .windows: return .windowsProton
        default: return options(for: system).first?.suggestion.runnerID ?? .retroArch
        }
    }

    public static func isSupported(_ runnerID: RunnerID, for system: PlatformSystem) -> Bool {
        switch system {
        case .macOS: return runnerID == .nativeMacOS
        case .windows: return runnerID == .windowsProton
        case .other: return runnerID.isEmulator
        default: return options(for: system).contains { $0.suggestion.runnerID == runnerID }
        }
    }
}
