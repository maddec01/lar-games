import Foundation

/// Global or per-game display and windowing policy translated per runner.
public enum DisplayPolicy: String, Codable, CaseIterable, Sendable, Identifiable {
    case desktopWindow = "desktop_window"
    case fullscreenWithMenuBar = "fullscreen_with_menu_bar"
    case couchFullscreen = "couch_fullscreen"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .desktopWindow:
            return "Desktop Window"
        case .fullscreenWithMenuBar:
            return "Fullscreen + Menu Bar"
        case .couchFullscreen:
            return "Couch Fullscreen"
        }
    }

    public var subtitle: String {
        switch self {
        case .desktopWindow:
            return "Standard resizable macOS window with native title bar and controls."
        case .fullscreenWithMenuBar:
            return "Borderless or maximized frame below the macOS menu bar so system menus stay reachable."
        case .couchFullscreen:
            return "Edge-to-edge fullscreen designed for controllers and living-room displays."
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
    case psp = "psp"
    case gameBoy = "gb"
    case gameBoyColor = "gbc"
    case gameBoyAdvance = "gba"
    case gameCube = "gc"
    case wii = "wii"
    case snes = "snes"
    case nes = "nes"
    case n64 = "n64"
    case nds = "nds"
    case n3ds = "n3ds"
    case psx = "psx"
    case saturn = "saturn"
    case dreamcast = "dreamcast"
    case genesis = "genesis"
    case masterSystem = "mastersystem"
    case gameGear = "gamegear"
    case pcEngine = "pcengine"
    case atari2600 = "atari2600"
    case neoGeo = "neogeo"
    case neoGeoPocket = "ngp"
    case arcade = "arcade"
    case other = "other"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .macOS: return "macOS"
        case .windows: return "Windows"
        case .nintendoSwitch: return "Nintendo Switch"
        case .psp: return "PlayStation Portable"
        case .gameBoy: return "Game Boy"
        case .gameBoyColor: return "Game Boy Color"
        case .gameBoyAdvance: return "Game Boy Advance"
        case .gameCube: return "GameCube"
        case .wii: return "Wii"
        case .snes: return "Super Nintendo"
        case .nes: return "NES"
        case .n64: return "Nintendo 64"
        case .nds: return "Nintendo DS"
        case .n3ds: return "Nintendo 3DS"
        case .psx: return "PlayStation"
        case .saturn: return "Sega Saturn"
        case .dreamcast: return "Dreamcast"
        case .genesis: return "Sega Genesis"
        case .masterSystem: return "Master System"
        case .gameGear: return "Game Gear"
        case .pcEngine: return "PC Engine"
        case .atari2600: return "Atari 2600"
        case .neoGeo: return "Neo Geo"
        case .neoGeoPocket: return "Neo Geo Pocket"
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
