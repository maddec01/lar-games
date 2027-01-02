import AppKit
import LarGamesCore
import SwiftUI

private struct ConsoleArtPackPathKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var consoleArtPackPath: String? {
        get { self[ConsoleArtPackPathKey.self] }
        set { self[ConsoleArtPackPathKey.self] = newValue }
    }
}

/// Bespoke, public-repo-safe minimalist geometric hardware silhouettes for every supported `PlatformSystem`.
/// Built from pure SwiftUI `Shape` layers so every glyph natively inherits `.foregroundStyle` — including
/// macOS sidebar tinting, automatic white selection inversion inside `List(.sidebar)`, and Light/Dark contrast.
/// When a user configures an optional local Custom Console Art Pack in Settings → Artwork, renders the custom
/// icon cleanly with seamless fallback to the built-in vector silhouette.
struct PlatformGlyphView: View {
    let system: PlatformSystem
    var size: CGFloat = 15
    var color: Color? = nil
    var allowCustomPack: Bool = true

    @Environment(\.consoleArtPackPath) private var customPackPath
    @State private var customImage: NSImage?

    var body: some View {
        Group {
            if allowCustomPack, let customImage {
                Image(nsImage: customImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                vectorGlyph
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: customPack) { await loadCustomImage() }
    }

    private var customPack: String? {
        guard allowCustomPack, let customPackPath, !customPackPath.isEmpty else { return nil }
        return "\(system.rawValue)|\(customPackPath)|\(Int(size))"
    }

    private func loadCustomImage() async {
        guard customPack != nil, let packRoot = customPackPath else {
            if customImage != nil { customImage = nil }
            return
        }
        let targetSystem = system
        let resolvedPath = await Task.detached(priority: .utility) {
            ConsoleArtPackResolver.iconPath(for: targetSystem, in: packRoot)
        }.value
        guard !Task.isCancelled else { return }
        guard let path = resolvedPath else {
            customImage = nil
            return
        }
        let image = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: max(48, Int(size * 2.5)))
        guard !Task.isCancelled else { return }
        customImage = image
    }

    /// Every layer in one drawing, in whatever foreground style surrounds it.
    @ViewBuilder
    private var vectorGlyph: some View {
        let glyph = Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            let stroke = StrokeStyle(lineWidth: max(1.1, size * 0.082), lineCap: .round, lineJoin: .round)
            func layer(_ layer: PlatformGlyphLayer, opacity: Double) -> (Path, GraphicsContext) {
                var copy = context
                copy.opacity = opacity
                return (PlatformGlyphShape(system: system, layer: layer).path(in: rect), copy)
            }
            for (kind, opacity) in [(PlatformGlyphLayer.softFill, 0.22), (.mediumFill, 0.68), (.solidFill, 1)] {
                let (path, target) = layer(kind, opacity: opacity)
                target.fill(path, with: .foreground)
            }
            for (kind, opacity) in [(PlatformGlyphLayer.softStroke, 0.60), (.stroke, 1)] {
                let (path, target) = layer(kind, opacity: opacity)
                target.stroke(path, with: .foreground, style: stroke)
            }
        }
        if let color {
            glyph.foregroundStyle(color)
        } else {
            glyph
        }
    }
}

private enum PlatformGlyphLayer {
    case stroke
    case softStroke
    case solidFill
    case mediumFill
    case softFill
}

private struct PlatformGlyphShape: Shape {
    let system: PlatformSystem
    let layer: PlatformGlyphLayer

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height)
        let ox = rect.minX + (rect.width - s) / 2
        let oy = rect.minY + (rect.height - s) / 2

        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: ox + x * s, y: oy + y * s, width: w * s, height: h * s)
        }
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * s, y: oy + y * s)
        }

        var path = Path()

        switch (system, layer) {
        // MARK: - macOS (Studio Display)
        case (.macOS, .stroke):
            path.addRoundedRect(in: r(0.10, 0.14, 0.80, 0.54), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
            path.move(to: p(0.42, 0.68)); path.addLine(to: p(0.38, 0.86))
            path.move(to: p(0.58, 0.68)); path.addLine(to: p(0.62, 0.86))
            path.move(to: p(0.30, 0.86)); path.addLine(to: p(0.70, 0.86))
        case (.macOS, .softFill):
            path.addRoundedRect(in: r(0.17, 0.21, 0.66, 0.40), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        // MARK: - Windows (4-pane architectural grid)
        case (.windows, .solidFill):
            let gap = 0.09
            let cell = (0.76 - gap) / 2
            let cr = CGSize(width: s * 0.06, height: s * 0.06)
            path.addRoundedRect(in: r(0.12, 0.12, cell, cell), cornerSize: cr)
            path.addRoundedRect(in: r(0.12 + cell + gap, 0.12 + cell + gap, cell, cell), cornerSize: cr)
        case (.windows, .mediumFill):
            let gap = 0.09
            let cell = (0.76 - gap) / 2
            let cr = CGSize(width: s * 0.06, height: s * 0.06)
            path.addRoundedRect(in: r(0.12 + cell + gap, 0.12, cell, cell), cornerSize: cr)
            path.addRoundedRect(in: r(0.12, 0.12 + cell + gap, cell, cell), cornerSize: cr)

        // MARK: - Nintendo Switch (distinct detached-rail Joy-Con silhouette + tall tablet center)
        case (.nintendoSwitch, .stroke):
            // Center tablet body
            path.addRoundedRect(in: r(0.28, 0.20, 0.44, 0.60), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
            // Left Joy-Con rail
            path.addRoundedRect(in: r(0.06, 0.20, 0.18, 0.60), cornerSize: CGSize(width: s * 0.09, height: s * 0.09))
            // Right Joy-Con rail
            path.addRoundedRect(in: r(0.76, 0.20, 0.18, 0.60), cornerSize: CGSize(width: s * 0.09, height: s * 0.09))
        case (.nintendoSwitch, .softFill):
            path.addRoundedRect(in: r(0.33, 0.26, 0.34, 0.48), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
        case (.nintendoSwitch, .solidFill):
            // Signature offset analog sticks (upper-left, lower-right)
            path.addEllipse(in: r(0.11, 0.32, 0.08, 0.08))
            path.addEllipse(in: r(0.81, 0.56, 0.08, 0.08))

        // MARK: - PSP (ultra-slim wide capsule with wide 16:9 screen)
        case (.psp, .stroke):
            path.addRoundedRect(in: r(0.05, 0.30, 0.90, 0.40), cornerSize: CGSize(width: s * 0.20, height: s * 0.20))
            path.addRoundedRect(in: r(0.27, 0.37, 0.46, 0.26), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.psp, .softFill):
            path.addRoundedRect(in: r(0.27, 0.37, 0.46, 0.26), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.psp, .solidFill):
            path.addEllipse(in: r(0.125, 0.455, 0.085, 0.085))
            path.addEllipse(in: r(0.79, 0.455, 0.085, 0.085))

        // MARK: - Game Boy (classic tall vertical DMG brick)
        case (.gameBoy, .stroke):
            path.addRoundedRect(in: r(0.20, 0.08, 0.60, 0.84), cornerSize: CGSize(width: s * 0.09, height: s * 0.09))
            path.addRoundedRect(in: r(0.28, 0.16, 0.44, 0.30), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
            path.move(to: p(0.35, 0.56)); path.addLine(to: p(0.35, 0.72))
            path.move(to: p(0.27, 0.64)); path.addLine(to: p(0.43, 0.64))
        case (.gameBoy, .softFill):
            path.addRoundedRect(in: r(0.28, 0.16, 0.44, 0.30), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.gameBoy, .solidFill):
            path.addEllipse(in: r(0.56, 0.63, 0.075, 0.075))
            path.addEllipse(in: r(0.66, 0.57, 0.075, 0.075))

        // MARK: - Game Boy Color (compact curved vertical handheld)
        case (.gameBoyColor, .stroke):
            path.addRoundedRect(in: r(0.22, 0.10, 0.56, 0.80), cornerSize: CGSize(width: s * 0.14, height: s * 0.14))
            path.addRoundedRect(in: r(0.30, 0.18, 0.40, 0.29), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.gameBoyColor, .softStroke):
            path.move(to: p(0.41, 0.79)); path.addLine(to: p(0.59, 0.79))
        case (.gameBoyColor, .softFill):
            path.addRoundedRect(in: r(0.30, 0.18, 0.40, 0.29), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.gameBoyColor, .solidFill):
            path.addEllipse(in: r(0.31, 0.57, 0.11, 0.11))
            path.addEllipse(in: r(0.58, 0.55, 0.075, 0.075))
            path.addEllipse(in: r(0.65, 0.64, 0.075, 0.075))

        // MARK: - Game Boy Advance (contoured ergonomic handheld with dipped center & generous D-pad clearance)
        case (.gameBoyAdvance, .stroke):
            // Contoured GBA hull (distinct curved top shoulders + lower palm curve)
            path.move(to: p(0.22, 0.24))
            path.addLine(to: p(0.78, 0.24))
            path.addQuadCurve(to: p(0.93, 0.46), control: p(0.93, 0.25))
            path.addQuadCurve(to: p(0.78, 0.76), control: p(0.93, 0.74))
            path.addQuadCurve(to: p(0.50, 0.71), control: p(0.64, 0.76))
            path.addQuadCurve(to: p(0.22, 0.76), control: p(0.36, 0.76))
            path.addQuadCurve(to: p(0.07, 0.46), control: p(0.07, 0.74))
            path.addQuadCurve(to: p(0.22, 0.24), control: p(0.07, 0.25))
            path.closeSubpath()
            // Recessed center screen with clear side margins
            path.addRoundedRect(in: r(0.33, 0.31, 0.34, 0.31), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
            // Crisp D-pad centered cleanly in left wing
            path.move(to: p(0.20, 0.41)); path.addLine(to: p(0.20, 0.53))
            path.move(to: p(0.14, 0.47)); path.addLine(to: p(0.26, 0.47))
        case (.gameBoyAdvance, .softFill):
            path.addRoundedRect(in: r(0.33, 0.31, 0.34, 0.31), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.gameBoyAdvance, .solidFill):
            path.addEllipse(in: r(0.74, 0.49, 0.07, 0.07))
            path.addEllipse(in: r(0.81, 0.40, 0.07, 0.07))

        // MARK: - GameCube (isometric cube)
        case (.gameCube, .stroke):
            path.move(to: p(0.50, 0.10))
            path.addLine(to: p(0.86, 0.30))
            path.addLine(to: p(0.86, 0.70))
            path.addLine(to: p(0.50, 0.90))
            path.addLine(to: p(0.14, 0.70))
            path.addLine(to: p(0.14, 0.30))
            path.closeSubpath()
            path.move(to: p(0.14, 0.30)); path.addLine(to: p(0.50, 0.50)); path.addLine(to: p(0.86, 0.30))
            path.move(to: p(0.50, 0.50)); path.addLine(to: p(0.50, 0.90))
        case (.gameCube, .softFill):
            path.move(to: p(0.50, 0.10))
            path.addLine(to: p(0.86, 0.30))
            path.addLine(to: p(0.50, 0.50))
            path.addLine(to: p(0.14, 0.30))
            path.closeSubpath()

        // MARK: - Wii (sleek vertical console tower)
        case (.wii, .stroke):
            path.addRoundedRect(in: r(0.30, 0.10, 0.40, 0.80), cornerSize: CGSize(width: s * 0.06, height: s * 0.06))
            path.move(to: p(0.57, 0.22)); path.addLine(to: p(0.57, 0.62))
        case (.wii, .solidFill):
            path.addEllipse(in: r(0.38, 0.24, 0.07, 0.07))
        case (.wii, .softFill):
            path.addRoundedRect(in: r(0.37, 0.72, 0.26, 0.08), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - SNES (twin-lobe rounded controller)
        case (.snes, .stroke):
            path.addRoundedRect(in: r(0.08, 0.28, 0.84, 0.44), cornerSize: CGSize(width: s * 0.22, height: s * 0.22))
            path.move(to: p(0.26, 0.42)); path.addLine(to: p(0.26, 0.58))
            path.move(to: p(0.18, 0.50)); path.addLine(to: p(0.34, 0.50))
        case (.snes, .solidFill):
            path.addEllipse(in: r(0.69, 0.38, 0.07, 0.07))
            path.addEllipse(in: r(0.76, 0.46, 0.07, 0.07))
            path.addEllipse(in: r(0.62, 0.46, 0.07, 0.07))
            path.addEllipse(in: r(0.69, 0.54, 0.07, 0.07))

        // MARK: - NES (rectangular brick controller)
        case (.nes, .stroke):
            path.addRoundedRect(in: r(0.08, 0.28, 0.84, 0.44), cornerSize: CGSize(width: s * 0.05, height: s * 0.05))
            path.move(to: p(0.24, 0.42)); path.addLine(to: p(0.24, 0.58))
            path.move(to: p(0.16, 0.50)); path.addLine(to: p(0.32, 0.50))
        case (.nes, .mediumFill):
            path.addRoundedRect(in: r(0.41, 0.53, 0.18, 0.07), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
        case (.nes, .solidFill):
            path.addEllipse(in: r(0.65, 0.48, 0.085, 0.085))
            path.addEllipse(in: r(0.77, 0.48, 0.085, 0.085))

        // MARK: - N64 (3-prong trident controller)
        case (.n64, .stroke):
            path.move(to: p(0.14, 0.24))
            path.addLine(to: p(0.86, 0.24))
            path.addQuadCurve(to: p(0.86, 0.72), control: p(0.94, 0.48))
            path.addLine(to: p(0.74, 0.72))
            path.addLine(to: p(0.66, 0.52))
            path.addLine(to: p(0.58, 0.84))
            path.addLine(to: p(0.42, 0.84))
            path.addLine(to: p(0.34, 0.52))
            path.addLine(to: p(0.26, 0.72))
            path.addLine(to: p(0.14, 0.72))
            path.addQuadCurve(to: p(0.14, 0.24), control: p(0.06, 0.48))
            path.closeSubpath()
        case (.n64, .solidFill):
            path.addEllipse(in: r(0.45, 0.42, 0.10, 0.10))

        // MARK: - Nintendo DS (clamshell dual equal screens)
        case (.nds, .stroke):
            path.addRoundedRect(in: r(0.18, 0.10, 0.64, 0.36), cornerSize: CGSize(width: s * 0.06, height: s * 0.06))
            path.addRoundedRect(in: r(0.18, 0.54, 0.64, 0.36), cornerSize: CGSize(width: s * 0.06, height: s * 0.06))
        case (.nds, .softStroke):
            path.move(to: p(0.22, 0.50)); path.addLine(to: p(0.78, 0.50))
        case (.nds, .softFill):
            path.addRoundedRect(in: r(0.30, 0.16, 0.40, 0.24), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
            path.addRoundedRect(in: r(0.30, 0.60, 0.40, 0.24), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - Nintendo 3DS (wide-top clamshell)
        case (.n3ds, .stroke):
            path.addRoundedRect(in: r(0.12, 0.10, 0.76, 0.36), cornerSize: CGSize(width: s * 0.07, height: s * 0.07))
            path.addRoundedRect(in: r(0.16, 0.54, 0.68, 0.36), cornerSize: CGSize(width: s * 0.07, height: s * 0.07))
        case (.n3ds, .softStroke):
            path.move(to: p(0.18, 0.50)); path.addLine(to: p(0.82, 0.50))
        case (.n3ds, .softFill):
            path.addRoundedRect(in: r(0.20, 0.16, 0.60, 0.24), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
            path.addRoundedRect(in: r(0.34, 0.60, 0.32, 0.24), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - PlayStation (dual-grip controller with twin analog rings)
        case (.psx, .stroke):
            path.move(to: p(0.24, 0.26))
            path.addLine(to: p(0.76, 0.26))
            path.addQuadCurve(to: p(0.88, 0.76), control: p(0.94, 0.44))
            path.addQuadCurve(to: p(0.66, 0.64), control: p(0.76, 0.82))
            path.addLine(to: p(0.34, 0.64))
            path.addQuadCurve(to: p(0.12, 0.76), control: p(0.24, 0.82))
            path.addQuadCurve(to: p(0.24, 0.26), control: p(0.06, 0.44))
            path.closeSubpath()
            path.addEllipse(in: r(0.33, 0.46, 0.12, 0.12))
            path.addEllipse(in: r(0.55, 0.46, 0.12, 0.12))

        // MARK: - Sega Saturn (wide oval 6-button pad)
        case (.saturn, .stroke):
            path.addEllipse(in: r(0.08, 0.24, 0.84, 0.52))
            path.addEllipse(in: r(0.22, 0.42, 0.16, 0.16))
        case (.saturn, .softFill):
            path.addEllipse(in: r(0.22, 0.42, 0.16, 0.16))
        case (.saturn, .solidFill):
            for (bx, by) in [(0.58, 0.40), (0.67, 0.37), (0.76, 0.39), (0.56, 0.52), (0.65, 0.49), (0.74, 0.51)] {
                path.addEllipse(in: r(bx, by, 0.055, 0.055))
            }

        // MARK: - Dreamcast (curved shell + top VMU window)
        case (.dreamcast, .stroke):
            path.move(to: p(0.22, 0.18))
            path.addQuadCurve(to: p(0.78, 0.18), control: p(0.50, 0.08))
            path.addLine(to: p(0.86, 0.76))
            path.addQuadCurve(to: p(0.62, 0.70), control: p(0.74, 0.86))
            path.addLine(to: p(0.38, 0.70))
            path.addQuadCurve(to: p(0.14, 0.76), control: p(0.26, 0.86))
            path.closeSubpath()
            path.addRoundedRect(in: r(0.38, 0.24, 0.24, 0.18), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.dreamcast, .softFill):
            path.addRoundedRect(in: r(0.38, 0.24, 0.24, 0.18), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        // MARK: - Mega Drive / Genesis (crescent 3-button pad)
        case (.genesis, .stroke):
            path.move(to: p(0.20, 0.28))
            path.addQuadCurve(to: p(0.80, 0.28), control: p(0.50, 0.18))
            path.addQuadCurve(to: p(0.84, 0.74), control: p(0.96, 0.50))
            path.addQuadCurve(to: p(0.50, 0.64), control: p(0.68, 0.78))
            path.addQuadCurve(to: p(0.16, 0.74), control: p(0.32, 0.78))
            path.addQuadCurve(to: p(0.20, 0.28), control: p(0.04, 0.50))
            path.closeSubpath()
        case (.genesis, .solidFill):
            path.addEllipse(in: r(0.58, 0.50, 0.07, 0.07))
            path.addEllipse(in: r(0.67, 0.45, 0.07, 0.07))
            path.addEllipse(in: r(0.76, 0.41, 0.07, 0.07))

        // MARK: - Master System (angular pad with diagonal stripe)
        case (.masterSystem, .stroke):
            path.addRoundedRect(in: r(0.10, 0.26, 0.80, 0.48), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
            path.addRoundedRect(in: r(0.18, 0.42, 0.16, 0.16), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
        case (.masterSystem, .softStroke):
            path.move(to: p(0.42, 0.26)); path.addLine(to: p(0.54, 0.74))
        case (.masterSystem, .solidFill):
            path.addEllipse(in: r(0.62, 0.46, 0.08, 0.08))
            path.addEllipse(in: r(0.74, 0.46, 0.08, 0.08))

        // MARK: - Game Gear (chunky curved handheld + square center screen)
        case (.gameGear, .stroke):
            path.addRoundedRect(in: r(0.08, 0.22, 0.84, 0.56), cornerSize: CGSize(width: s * 0.20, height: s * 0.20))
            path.addRoundedRect(in: r(0.33, 0.30, 0.34, 0.38), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.gameGear, .softFill):
            path.addRoundedRect(in: r(0.33, 0.30, 0.34, 0.38), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.gameGear, .solidFill):
            path.addEllipse(in: r(0.16, 0.44, 0.10, 0.10))
            path.addEllipse(in: r(0.74, 0.49, 0.07, 0.07))
            path.addEllipse(in: r(0.81, 0.40, 0.07, 0.07))

        // MARK: - PC Engine (compact square console with HuCard slot)
        case (.pcEngine, .stroke):
            path.addRoundedRect(in: r(0.16, 0.16, 0.68, 0.68), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
        case (.pcEngine, .softStroke):
            path.addRoundedRect(in: r(0.26, 0.48, 0.48, 0.24), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
        case (.pcEngine, .mediumFill):
            path.addRoundedRect(in: r(0.28, 0.26, 0.44, 0.12), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        // MARK: - Atari 2600 (classic single-stick joystick)
        case (.atari2600, .stroke):
            path.addRoundedRect(in: r(0.18, 0.54, 0.64, 0.32), cornerSize: CGSize(width: s * 0.06, height: s * 0.06))
            path.move(to: p(0.54, 0.54)); path.addLine(to: p(0.54, 0.22))
        case (.atari2600, .solidFill):
            path.addEllipse(in: r(0.26, 0.61, 0.09, 0.09))
            path.addEllipse(in: r(0.45, 0.12, 0.18, 0.18))

        // MARK: - Neo Geo (wide arcade fight-stick deck)
        case (.neoGeo, .stroke):
            path.addRoundedRect(in: r(0.08, 0.44, 0.84, 0.38), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
            path.move(to: p(0.28, 0.44)); path.addLine(to: p(0.28, 0.24))
        case (.neoGeo, .solidFill):
            path.addEllipse(in: r(0.21, 0.14, 0.14, 0.14))
            for (bx, by) in [(0.48, 0.58), (0.58, 0.53), (0.68, 0.53), (0.78, 0.58)] {
                path.addEllipse(in: r(bx, by, 0.075, 0.075))
            }

        // MARK: - Neo Geo Pocket (compact handheld with micro-stick ring)
        case (.neoGeoPocket, .stroke):
            path.addRoundedRect(in: r(0.14, 0.22, 0.72, 0.56), cornerSize: CGSize(width: s * 0.12, height: s * 0.12))
            path.addRoundedRect(in: r(0.32, 0.30, 0.36, 0.36), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
            path.addEllipse(in: r(0.18, 0.44, 0.10, 0.10))
        case (.neoGeoPocket, .softFill):
            path.addRoundedRect(in: r(0.32, 0.30, 0.36, 0.36), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.neoGeoPocket, .solidFill):
            path.addEllipse(in: r(0.73, 0.49, 0.065, 0.065))
            path.addEllipse(in: r(0.77, 0.39, 0.065, 0.065))

        // MARK: - Arcade (upright cabinet)
        case (.arcade, .stroke):
            path.move(to: p(0.24, 0.10))
            path.addLine(to: p(0.76, 0.10))
            path.addLine(to: p(0.76, 0.26))
            path.addLine(to: p(0.72, 0.48))
            path.addLine(to: p(0.80, 0.58))
            path.addLine(to: p(0.76, 0.90))
            path.addLine(to: p(0.24, 0.90))
            path.addLine(to: p(0.20, 0.58))
            path.addLine(to: p(0.28, 0.48))
            path.addLine(to: p(0.24, 0.26))
            path.closeSubpath()
            path.addRoundedRect(in: r(0.32, 0.30, 0.36, 0.20), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.arcade, .mediumFill):
            path.addRoundedRect(in: r(0.31, 0.16, 0.38, 0.08), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
        case (.arcade, .softFill):
            path.addRoundedRect(in: r(0.32, 0.30, 0.36, 0.20), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        // MARK: - Nintendo Switch 2 (wider rounded Joy-Con 2 silhouette + larger tablet screen)
        case (.nintendoSwitch2, .stroke):
            path.addRoundedRect(in: r(0.24, 0.17, 0.52, 0.66), cornerSize: CGSize(width: s * 0.05, height: s * 0.05))
            path.addRoundedRect(in: r(0.05, 0.17, 0.16, 0.66), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
            path.addRoundedRect(in: r(0.79, 0.17, 0.16, 0.66), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
        case (.nintendoSwitch2, .softFill):
            path.addRoundedRect(in: r(0.29, 0.23, 0.42, 0.54), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.nintendoSwitch2, .solidFill):
            path.addEllipse(in: r(0.095, 0.30, 0.075, 0.075))
            path.addEllipse(in: r(0.83, 0.58, 0.075, 0.075))
            path.addRoundedRect(in: r(0.42, 0.46, 0.16, 0.08), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - Wii U (wide rounded GamePad with large central screen & twin sticks)
        case (.wiiU, .stroke):
            path.addRoundedRect(in: r(0.05, 0.24, 0.90, 0.52), cornerSize: CGSize(width: s * 0.14, height: s * 0.14))
            path.addRoundedRect(in: r(0.27, 0.32, 0.46, 0.36), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.wiiU, .softFill):
            path.addRoundedRect(in: r(0.27, 0.32, 0.46, 0.36), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.wiiU, .solidFill):
            path.addEllipse(in: r(0.12, 0.34, 0.085, 0.085))
            path.addEllipse(in: r(0.795, 0.34, 0.085, 0.085))

        // MARK: - PlayStation 2 (iconic tall monolithic console with vertical ribs)
        case (.ps2, .stroke):
            path.addRoundedRect(in: r(0.24, 0.10, 0.52, 0.80), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))
            path.move(to: p(0.46, 0.10)); path.addLine(to: p(0.46, 0.90))
        case (.ps2, .softStroke):
            path.move(to: p(0.58, 0.22)); path.addLine(to: p(0.58, 0.78))
            path.move(to: p(0.66, 0.22)); path.addLine(to: p(0.66, 0.78))
        case (.ps2, .solidFill):
            path.addRoundedRect(in: r(0.31, 0.24, 0.08, 0.36), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - PlayStation 3 (curved sleek monolith with optical disc slot)
        case (.ps3, .stroke):
            path.move(to: p(0.24, 0.14))
            path.addQuadCurve(to: p(0.76, 0.14), control: p(0.50, 0.07))
            path.addLine(to: p(0.76, 0.86))
            path.addQuadCurve(to: p(0.24, 0.86), control: p(0.50, 0.92))
            path.closeSubpath()
            path.move(to: p(0.60, 0.24)); path.addLine(to: p(0.60, 0.74))
        case (.ps3, .softFill):
            path.addRoundedRect(in: r(0.31, 0.22, 0.22, 0.56), cornerSize: CGSize(width: s * 0.04, height: s * 0.04))

        // MARK: - PlayStation Vita (smooth oval handheld with wide screen & dual sticks)
        case (.psVita, .stroke):
            path.addRoundedRect(in: r(0.05, 0.28, 0.90, 0.44), cornerSize: CGSize(width: s * 0.22, height: s * 0.22))
            path.addRoundedRect(in: r(0.26, 0.35, 0.48, 0.30), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.psVita, .softFill):
            path.addRoundedRect(in: r(0.26, 0.35, 0.48, 0.30), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.psVita, .solidFill):
            path.addEllipse(in: r(0.13, 0.53, 0.075, 0.075))
            path.addEllipse(in: r(0.795, 0.53, 0.075, 0.075))
            path.addEllipse(in: r(0.13, 0.39, 0.065, 0.065))
            path.addEllipse(in: r(0.805, 0.39, 0.065, 0.065))

        // MARK: - Original Xbox (bold angular X-chassis console)
        case (.xbox, .stroke):
            path.addRoundedRect(in: r(0.10, 0.20, 0.80, 0.60), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
            path.move(to: p(0.14, 0.24)); path.addLine(to: p(0.86, 0.76))
            path.move(to: p(0.86, 0.24)); path.addLine(to: p(0.14, 0.76))
        case (.xbox, .solidFill):
            path.addEllipse(in: r(0.39, 0.39, 0.22, 0.22))

        // MARK: - Sega CD (console + side disc drive)
        case (.segaCD, .stroke):
            path.addRoundedRect(in: r(0.08, 0.24, 0.84, 0.52), cornerSize: CGSize(width: s * 0.07, height: s * 0.07))
            path.addEllipse(in: r(0.49, 0.31, 0.36, 0.36))
        case (.segaCD, .softFill):
            path.addEllipse(in: r(0.49, 0.31, 0.36, 0.36))
        case (.segaCD, .solidFill):
            path.addEllipse(in: r(0.63, 0.45, 0.08, 0.08))
            path.addRoundedRect(in: r(0.16, 0.38, 0.24, 0.10), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))

        // MARK: - Sega 32X (curved add-on cartridge dome)
        case (.sega32X, .stroke):
            path.move(to: p(0.16, 0.48))
            path.addQuadCurve(to: p(0.84, 0.48), control: p(0.50, 0.10))
            path.addLine(to: p(0.76, 0.78))
            path.addLine(to: p(0.24, 0.78))
            path.closeSubpath()
        case (.sega32X, .mediumFill):
            path.addRoundedRect(in: r(0.32, 0.40, 0.36, 0.12), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        // MARK: - Atari 7800 (sleek angular console deck with metallic band)
        case (.atari7800, .stroke):
            path.addRoundedRect(in: r(0.10, 0.24, 0.80, 0.52), cornerSize: CGSize(width: s * 0.06, height: s * 0.06))
        case (.atari7800, .mediumFill):
            path.addRoundedRect(in: r(0.10, 0.42, 0.80, 0.14), cornerSize: CGSize(width: s * 0.02, height: s * 0.02))
        case (.atari7800, .solidFill):
            path.addEllipse(in: r(0.22, 0.62, 0.07, 0.07))
            path.addEllipse(in: r(0.34, 0.62, 0.07, 0.07))

        // MARK: - Atari Lynx (wide angled handheld)
        case (.atariLynx, .stroke):
            path.addRoundedRect(in: r(0.05, 0.26, 0.90, 0.48), cornerSize: CGSize(width: s * 0.12, height: s * 0.12))
            path.addRoundedRect(in: r(0.31, 0.34, 0.38, 0.32), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.atariLynx, .softFill):
            path.addRoundedRect(in: r(0.31, 0.34, 0.38, 0.32), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.atariLynx, .solidFill):
            path.addEllipse(in: r(0.13, 0.44, 0.10, 0.10))
            path.addEllipse(in: r(0.75, 0.40, 0.075, 0.075))
            path.addEllipse(in: r(0.81, 0.51, 0.075, 0.075))

        // MARK: - WonderSwan (slim dual-D-pad handheld)
        case (.wonderSwan, .stroke):
            path.addRoundedRect(in: r(0.08, 0.26, 0.84, 0.48), cornerSize: CGSize(width: s * 0.10, height: s * 0.10))
            path.addRoundedRect(in: r(0.35, 0.33, 0.36, 0.34), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.wonderSwan, .softFill):
            path.addRoundedRect(in: r(0.35, 0.33, 0.36, 0.34), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))
        case (.wonderSwan, .solidFill):
            path.addEllipse(in: r(0.15, 0.37, 0.07, 0.07))
            path.addEllipse(in: r(0.15, 0.55, 0.07, 0.07))
            path.addEllipse(in: r(0.77, 0.46, 0.08, 0.08))

        // MARK: - Virtual Boy (dual-eyepiece visor on stand)
        case (.virtualBoy, .stroke):
            path.addRoundedRect(in: r(0.14, 0.18, 0.72, 0.38), cornerSize: CGSize(width: s * 0.12, height: s * 0.12))
            path.move(to: p(0.38, 0.56)); path.addLine(to: p(0.28, 0.86))
            path.move(to: p(0.62, 0.56)); path.addLine(to: p(0.72, 0.86))
            path.move(to: p(0.32, 0.74)); path.addLine(to: p(0.68, 0.74))
        case (.virtualBoy, .softFill):
            path.addEllipse(in: r(0.24, 0.27, 0.18, 0.18))
            path.addEllipse(in: r(0.58, 0.27, 0.18, 0.18))

        // MARK: - Other (minimal cartridge)
        case (.other, .stroke):
            path.addRoundedRect(in: r(0.20, 0.12, 0.60, 0.76), cornerSize: CGSize(width: s * 0.08, height: s * 0.08))
        case (.other, .softStroke):
            path.move(to: p(0.32, 0.74)); path.addLine(to: p(0.68, 0.74))
        case (.other, .softFill):
            path.addRoundedRect(in: r(0.30, 0.24, 0.40, 0.34), cornerSize: CGSize(width: s * 0.03, height: s * 0.03))

        default:
            break
        }

        return path
    }
}
