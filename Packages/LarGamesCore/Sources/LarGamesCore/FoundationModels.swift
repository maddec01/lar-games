import Foundation

/// Global or per-game display and windowing policy translated per runner.
public enum DisplayPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case desktopWindow = "desktop_window"
    case fullscreenWithMenuBar = "fullscreen_with_menu_bar"
    case couchFullscreen = "couch_fullscreen"
    case entireScreen = "entire_screen"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .desktopWindow:
            return "Desktop Window"
        case .fullscreenWithMenuBar:
            return "Fullscreen + Menu Bar"
        case .couchFullscreen:
            return "Couch Fullscreen"
        case .entireScreen:
            return "Entire Screen"
        }
    }

    public var subtitle: String {
        switch self {
        case .desktopWindow:
            return "Standard resizable macOS window with title bar and window controls."
        case .fullscreenWithMenuBar:
            return "Fills the screen below the macOS menu bar so system menus stay reachable."
        case .couchFullscreen:
            return "Fullscreen with no menu bar. On a MacBook, the picture sits below the camera."
        case .entireScreen:
            return "Covers the whole display, including beside the camera, in games that support it."
        }
    }
}

public enum DisplayPolicySupport: String, Codable, Sendable, Equatable {
    case supported
    case approximate
    case unsupported
}

/// Supported game platforms and console/handheld systems.
public enum PlatformSystem: String, Codable, CaseIterable, Sendable, Identifiable {
    case macOS = "macos"
    case windows = "windows"
    case nintendoSwitch = "switch"
    case nintendoSwitch2 = "switch2"
    case wiiU = "wiiu"
    case wii = "wii"
    case gameCube = "gc"
    case n3ds = "n3ds"
    case nds = "nds"
    case n64 = "n64"
    case snes = "snes"
    case nes = "nes"
    case gameBoyAdvance = "gba"
    case gameBoyColor = "gbc"
    case gameBoy = "gb"
    case virtualBoy = "virtualboy"
    case ps3 = "ps3"
    case ps2 = "ps2"
    case psx = "psx"
    case psVita = "psvita"
    case psp = "psp"
    case xbox = "xbox"
    case dreamcast = "dreamcast"
    case saturn = "saturn"
    case genesis = "genesis"
    case segaCD = "segacd"
    case sega32X = "sega32x"
    case masterSystem = "mastersystem"
    case gameGear = "gamegear"
    case pcEngine = "pcengine"
    case atari2600 = "atari2600"
    case atari7800 = "atari7800"
    case atariLynx = "atarilynx"
    case neoGeo = "neogeo"
    case neoGeoPocket = "ngp"
    case wonderSwan = "wonderswan"
    case arcade = "arcade"
    case other = "other"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .macOS: return "macOS"
        case .windows: return "Windows"
        case .nintendoSwitch: return "Nintendo Switch"
        case .nintendoSwitch2: return "Nintendo Switch 2"
        case .wiiU: return "Wii U"
        case .wii: return "Wii"
        case .gameCube: return "GameCube"
        case .n3ds: return "Nintendo 3DS"
        case .nds: return "Nintendo DS"
        case .n64: return "Nintendo 64"
        case .snes: return "Super Nintendo"
        case .nes: return "NES"
        case .gameBoyAdvance: return "Game Boy Advance"
        case .gameBoyColor: return "Game Boy Color"
        case .gameBoy: return "Game Boy"
        case .virtualBoy: return "Virtual Boy"
        case .ps3: return "PlayStation 3"
        case .ps2: return "PlayStation 2"
        case .psx: return "PlayStation"
        case .psVita: return "PlayStation Vita"
        case .psp: return "PlayStation Portable"
        case .xbox: return "Xbox"
        case .dreamcast: return "Dreamcast"
        case .saturn: return "Sega Saturn"
        case .genesis: return "Sega Genesis"
        case .segaCD: return "Sega CD"
        case .sega32X: return "Sega 32X"
        case .masterSystem: return "Master System"
        case .gameGear: return "Game Gear"
        case .pcEngine: return "PC Engine"
        case .atari2600: return "Atari 2600"
        case .atari7800: return "Atari 7800"
        case .atariLynx: return "Atari Lynx"
        case .neoGeo: return "Neo Geo"
        case .neoGeoPocket: return "Neo Geo Pocket"
        case .wonderSwan: return "WonderSwan"
        case .arcade: return "Arcade"
        case .other: return "Other"
        }
    }

    public var isEmulated: Bool {
        self != .macOS && self != .windows
    }
}

public enum BuildVariant: String, Codable, CaseIterable, Sendable {
    case macOS = "macos"
    case windows = "windows"
    case rom = "rom"
}

public enum InstallOwner: String, Codable, CaseIterable, Sendable {
    case steam
    case lar
    case user
}
