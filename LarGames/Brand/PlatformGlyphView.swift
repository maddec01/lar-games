import LarGamesCore
import SwiftUI

/// Bespoke, public-repo-safe minimalist geometric hardware silhouettes for every supported `PlatformSystem`.
/// Zero trademarked logos, zero repeated generic SF Symbols — every platform has its own unmistakable silhouette
/// that renders razor-sharp from 12pt sidebar rows to 52pt collector-sleeve fallback art.
struct PlatformGlyphView: View {
    let system: PlatformSystem
    var size: CGFloat = 15
    var color: Color? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var resolvedColor: Color {
        color ?? (colorScheme == .dark ? Color.white.opacity(0.76) : Color.black.opacity(0.68))
    }

    var body: some View {
        Canvas { ctx, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let ox = (canvasSize.width - s) / 2
            let oy = (canvasSize.height - s) / 2
            ctx.translateBy(x: ox, y: oy)

            let lineWidth = max(1.15, s * 0.082)
            let strokeStyle = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            let shading = GraphicsContext.Shading.color(resolvedColor)

            func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
                CGRect(x: x * s, y: y * s, width: w * s, height: h * s)
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * s, y: y * s)
            }
            func stroke(_ path: Path, opacity: Double = 1.0) {
                var sub = ctx
                sub.opacity = opacity
                sub.stroke(path, with: shading, style: strokeStyle)
            }
            func fill(_ path: Path, opacity: Double = 1.0) {
                var sub = ctx
                sub.opacity = opacity
                sub.fill(path, with: shading)
            }

            switch system {
            case .macOS:
                // Sleek Apple silicon studio display
                stroke(Path(roundedRect: r(0.10, 0.14, 0.80, 0.54), cornerRadius: s * 0.08))
                fill(Path(roundedRect: r(0.17, 0.21, 0.66, 0.40), cornerRadius: s * 0.03), opacity: 0.18)
                var stand = Path()
                stand.move(to: p(0.42, 0.68)); stand.addLine(to: p(0.38, 0.86))
                stand.move(to: p(0.58, 0.68)); stand.addLine(to: p(0.62, 0.86))
                stand.move(to: p(0.30, 0.86)); stand.addLine(to: p(0.70, 0.86))
                stroke(stand)

            case .windows:
                // Architectural 4-pane window grid
                let gap = 0.08
                let cell = (0.76 - gap) / 2
                let cr = s * 0.06
                fill(Path(roundedRect: r(0.12, 0.12, cell, cell), cornerRadius: cr), opacity: 0.92)
                fill(Path(roundedRect: r(0.12 + cell + gap, 0.12, cell, cell), cornerRadius: cr), opacity: 0.72)
                fill(Path(roundedRect: r(0.12, 0.12 + cell + gap, cell, cell), cornerRadius: cr), opacity: 0.72)
                fill(Path(roundedRect: r(0.12 + cell + gap, 0.12 + cell + gap, cell, cell), cornerRadius: cr), opacity: 0.92)

            case .nintendoSwitch:
                // Wide handheld with twin rounded Joy-Con rails
                stroke(Path(roundedRect: r(0.06, 0.22, 0.88, 0.56), cornerRadius: s * 0.16))
                var rails = Path()
                rails.move(to: p(0.25, 0.22)); rails.addLine(to: p(0.25, 0.78))
                rails.move(to: p(0.75, 0.22)); rails.addLine(to: p(0.75, 0.78))
                stroke(rails)
                fill(Path(roundedRect: r(0.30, 0.28, 0.40, 0.44), cornerRadius: s * 0.03), opacity: 0.20)
                fill(Path(ellipseIn: r(0.12, 0.34, 0.08, 0.08)))
                fill(Path(ellipseIn: r(0.80, 0.56, 0.08, 0.08)))

            case .psp:
                // Rounded-pill wide handheld with 16:9 screen
                stroke(Path(roundedRect: r(0.06, 0.26, 0.88, 0.48), cornerRadius: s * 0.22))
                stroke(Path(roundedRect: r(0.26, 0.33, 0.48, 0.34), cornerRadius: s * 0.04), opacity: 0.85)
                fill(Path(roundedRect: r(0.26, 0.33, 0.48, 0.34), cornerRadius: s * 0.04), opacity: 0.16)
                fill(Path(ellipseIn: r(0.13, 0.45, 0.08, 0.08)))
                fill(Path(ellipseIn: r(0.79, 0.45, 0.08, 0.08)))

            case .gameBoy:
                // Tall classic vertical DMG brick
                stroke(Path(roundedRect: r(0.20, 0.08, 0.60, 0.84), cornerRadius: s * 0.09))
                stroke(Path(roundedRect: r(0.28, 0.16, 0.44, 0.30), cornerRadius: s * 0.03))
                fill(Path(roundedRect: r(0.28, 0.16, 0.44, 0.30), cornerRadius: s * 0.03), opacity: 0.20)
                var dpad = Path()
                dpad.move(to: p(0.35, 0.56)); dpad.addLine(to: p(0.35, 0.72))
                dpad.move(to: p(0.27, 0.64)); dpad.addLine(to: p(0.43, 0.64))
                stroke(dpad)
                fill(Path(ellipseIn: r(0.56, 0.63, 0.075, 0.075)))
                fill(Path(ellipseIn: r(0.66, 0.57, 0.075, 0.075)))

            case .gameBoyColor:
                // Curved-bottom compact vertical handheld with color pip
                stroke(Path(roundedRect: r(0.22, 0.10, 0.56, 0.80), cornerRadius: s * 0.14))
                fill(Path(roundedRect: r(0.30, 0.18, 0.40, 0.29), cornerRadius: s * 0.04), opacity: 0.26)
                stroke(Path(roundedRect: r(0.30, 0.18, 0.40, 0.29), cornerRadius: s * 0.04))
                fill(Path(ellipseIn: r(0.31, 0.57, 0.11, 0.11)), opacity: 0.85)
                fill(Path(ellipseIn: r(0.58, 0.55, 0.075, 0.075)))
                fill(Path(ellipseIn: r(0.65, 0.64, 0.075, 0.075)))
                var bar = Path()
                bar.move(to: p(0.41, 0.79)); bar.addLine(to: p(0.59, 0.79))
                stroke(bar, opacity: 0.6)

            case .gameBoyAdvance:
                // Wide landscape ergonomic handheld with center screen & side grips
                var body = Path()
                body.addRoundedRect(in: r(0.06, 0.24, 0.88, 0.52), cornerSize: CGSize(width: s * 0.16, height: s * 0.16))
                stroke(body)
                stroke(Path(roundedRect: r(0.28, 0.30, 0.44, 0.38), cornerRadius: s * 0.04))
                fill(Path(roundedRect: r(0.28, 0.30, 0.44, 0.38), cornerRadius: s * 0.04), opacity: 0.22)
                var cross = Path()
                cross.move(to: p(0.17, 0.42)); cross.addLine(to: p(0.17, 0.56))
                cross.move(to: p(0.11, 0.49)); cross.addLine(to: p(0.23, 0.49))
                stroke(cross)
                fill(Path(ellipseIn: r(0.77, 0.49, 0.065, 0.065)))
                fill(Path(ellipseIn: r(0.84, 0.41, 0.065, 0.065)))

            case .gameCube:
                // Isometric cube silhouette
                var outer = Path()
                outer.move(to: p(0.50, 0.10))
                outer.addLine(to: p(0.86, 0.30))
                outer.addLine(to: p(0.86, 0.70))
                outer.addLine(to: p(0.50, 0.90))
                outer.addLine(to: p(0.14, 0.70))
                outer.addLine(to: p(0.14, 0.30))
                outer.closeSubpath()
                stroke(outer)
                var inner = Path()
                inner.move(to: p(0.14, 0.30)); inner.addLine(to: p(0.50, 0.50)); inner.addLine(to: p(0.86, 0.30))
                inner.move(to: p(0.50, 0.50)); inner.addLine(to: p(0.50, 0.90))
                stroke(inner)
                var topFace = Path()
                topFace.move(to: p(0.50, 0.10)); topFace.addLine(to: p(0.86, 0.30))
                topFace.addLine(to: p(0.50, 0.50)); topFace.addLine(to: p(0.14, 0.30)); topFace.closeSubpath()
                fill(topFace, opacity: 0.22)

            case .wii:
                // Sleek vertical console tower with glowing disc slot
                stroke(Path(roundedRect: r(0.30, 0.10, 0.40, 0.80), cornerRadius: s * 0.06))
                var slot = Path()
                slot.move(to: p(0.57, 0.22)); slot.addLine(to: p(0.57, 0.62))
                stroke(slot)
                fill(Path(ellipseIn: r(0.38, 0.24, 0.07, 0.07)))
                fill(Path(roundedRect: r(0.37, 0.72, 0.26, 0.08), cornerRadius: s * 0.02), opacity: 0.35)

            case .snes:
                // Twin-lobe rounded controller silhouette
                stroke(Path(roundedRect: r(0.08, 0.28, 0.84, 0.44), cornerRadius: s * 0.22))
                var dpad = Path()
                dpad.move(to: p(0.26, 0.42)); dpad.addLine(to: p(0.26, 0.58))
                dpad.move(to: p(0.18, 0.50)); dpad.addLine(to: p(0.34, 0.50))
                stroke(dpad)
                fill(Path(ellipseIn: r(0.69, 0.38, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.76, 0.46, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.62, 0.46, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.69, 0.54, 0.07, 0.07)))

            case .nes:
                // Iconic rectangular brick controller
                stroke(Path(roundedRect: r(0.08, 0.28, 0.84, 0.44), cornerRadius: s * 0.05))
                var dpad = Path()
                dpad.move(to: p(0.24, 0.42)); dpad.addLine(to: p(0.24, 0.58))
                dpad.move(to: p(0.16, 0.50)); dpad.addLine(to: p(0.32, 0.50))
                stroke(dpad)
                fill(Path(roundedRect: r(0.41, 0.53, 0.18, 0.07), cornerRadius: s * 0.02), opacity: 0.45)
                fill(Path(ellipseIn: r(0.65, 0.48, 0.085, 0.085)))
                fill(Path(ellipseIn: r(0.77, 0.48, 0.085, 0.085)))

            case .n64:
                // Unmistakable 3-prong trident controller silhouette
                var trident = Path()
                trident.move(to: p(0.14, 0.24))
                trident.addLine(to: p(0.86, 0.24))
                trident.addQuadCurve(to: p(0.86, 0.72), control: p(0.94, 0.48))
                trident.addLine(to: p(0.74, 0.72))
                trident.addLine(to: p(0.66, 0.52))
                trident.addLine(to: p(0.58, 0.84))
                trident.addLine(to: p(0.42, 0.84))
                trident.addLine(to: p(0.34, 0.52))
                trident.addLine(to: p(0.26, 0.72))
                trident.addLine(to: p(0.14, 0.72))
                trident.addQuadCurve(to: p(0.14, 0.24), control: p(0.06, 0.48))
                trident.closeSubpath()
                stroke(trident)
                fill(Path(ellipseIn: r(0.45, 0.42, 0.10, 0.10)))

            case .nds:
                // Clamshell dual equal screens
                stroke(Path(roundedRect: r(0.18, 0.10, 0.64, 0.36), cornerRadius: s * 0.06))
                stroke(Path(roundedRect: r(0.18, 0.54, 0.64, 0.36), cornerRadius: s * 0.06))
                fill(Path(roundedRect: r(0.30, 0.16, 0.40, 0.24), cornerRadius: s * 0.02), opacity: 0.24)
                fill(Path(roundedRect: r(0.30, 0.60, 0.40, 0.24), cornerRadius: s * 0.02), opacity: 0.24)
                var hinge = Path()
                hinge.move(to: p(0.22, 0.50)); hinge.addLine(to: p(0.78, 0.50))
                stroke(hinge, opacity: 0.65)

            case .n3ds:
                // Wide-top clamshell dual screen
                stroke(Path(roundedRect: r(0.12, 0.10, 0.76, 0.36), cornerRadius: s * 0.07))
                stroke(Path(roundedRect: r(0.16, 0.54, 0.68, 0.36), cornerRadius: s * 0.07))
                fill(Path(roundedRect: r(0.20, 0.16, 0.60, 0.24), cornerRadius: s * 0.02), opacity: 0.26)
                fill(Path(roundedRect: r(0.34, 0.60, 0.32, 0.24), cornerRadius: s * 0.02), opacity: 0.22)
                var hinge = Path()
                hinge.move(to: p(0.18, 0.50)); hinge.addLine(to: p(0.82, 0.50))
                stroke(hinge, opacity: 0.65)

            case .psx:
                // Classic dual-grip PlayStation controller with twin analog rings
                var pad = Path()
                pad.move(to: p(0.24, 0.26))
                pad.addLine(to: p(0.76, 0.26))
                pad.addQuadCurve(to: p(0.88, 0.76), control: p(0.94, 0.44))
                pad.addQuadCurve(to: p(0.66, 0.64), control: p(0.76, 0.82))
                pad.addLine(to: p(0.34, 0.64))
                pad.addQuadCurve(to: p(0.12, 0.76), control: p(0.24, 0.82))
                pad.addQuadCurve(to: p(0.24, 0.26), control: p(0.06, 0.44))
                pad.closeSubpath()
                stroke(pad)
                stroke(Path(ellipseIn: r(0.33, 0.46, 0.12, 0.12)))
                stroke(Path(ellipseIn: r(0.55, 0.46, 0.12, 0.12)))

            case .saturn:
                // Wide oval 6-button Saturn pad
                stroke(Path(ellipseIn: r(0.08, 0.24, 0.84, 0.52)))
                fill(Path(ellipseIn: r(0.22, 0.42, 0.16, 0.16)), opacity: 0.30)
                stroke(Path(ellipseIn: r(0.22, 0.42, 0.16, 0.16)))
                for (bx, by) in [(0.58, 0.40), (0.67, 0.37), (0.76, 0.39), (0.56, 0.52), (0.65, 0.49), (0.74, 0.51)] {
                    fill(Path(ellipseIn: r(bx, by, 0.055, 0.055)))
                }

            case .dreamcast:
                // Curved Dreamcast shell with top VMU window
                var shell = Path()
                shell.move(to: p(0.22, 0.18))
                shell.addQuadCurve(to: p(0.78, 0.18), control: p(0.50, 0.08))
                shell.addLine(to: p(0.86, 0.76))
                shell.addQuadCurve(to: p(0.62, 0.70), control: p(0.74, 0.86))
                shell.addLine(to: p(0.38, 0.70))
                shell.addQuadCurve(to: p(0.14, 0.76), control: p(0.26, 0.86))
                shell.closeSubpath()
                stroke(shell)
                stroke(Path(roundedRect: r(0.38, 0.24, 0.24, 0.18), cornerRadius: s * 0.03))
                fill(Path(roundedRect: r(0.38, 0.24, 0.24, 0.18), cornerRadius: s * 0.03), opacity: 0.24)

            case .genesis:
                // Crescent Mega Drive / Genesis pad
                var crescent = Path()
                crescent.move(to: p(0.20, 0.28))
                crescent.addQuadCurve(to: p(0.80, 0.28), control: p(0.50, 0.18))
                crescent.addQuadCurve(to: p(0.84, 0.74), control: p(0.96, 0.50))
                crescent.addQuadCurve(to: p(0.50, 0.64), control: p(0.68, 0.78))
                crescent.addQuadCurve(to: p(0.16, 0.74), control: p(0.32, 0.78))
                crescent.addQuadCurve(to: p(0.20, 0.28), control: p(0.04, 0.50))
                crescent.closeSubpath()
                stroke(crescent)
                fill(Path(ellipseIn: r(0.58, 0.50, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.67, 0.45, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.76, 0.41, 0.07, 0.07)))

            case .masterSystem:
                // Sharp angular 8-bit console/pad with diagonal stripe
                stroke(Path(roundedRect: r(0.10, 0.26, 0.80, 0.48), cornerRadius: s * 0.04))
                var stripe = Path()
                stripe.move(to: p(0.42, 0.26)); stripe.addLine(to: p(0.54, 0.74))
                stroke(stripe, opacity: 0.55)
                stroke(Path(roundedRect: r(0.18, 0.42, 0.16, 0.16), cornerRadius: s * 0.02))
                fill(Path(ellipseIn: r(0.62, 0.46, 0.08, 0.08)))
                fill(Path(ellipseIn: r(0.74, 0.46, 0.08, 0.08)))

            case .gameGear:
                // Chunky curved landscape handheld with centered square screen
                stroke(Path(roundedRect: r(0.08, 0.22, 0.84, 0.56), cornerRadius: s * 0.20))
                stroke(Path(roundedRect: r(0.33, 0.30, 0.34, 0.38), cornerRadius: s * 0.04))
                fill(Path(roundedRect: r(0.33, 0.30, 0.34, 0.38), cornerRadius: s * 0.04), opacity: 0.24)
                fill(Path(ellipseIn: r(0.16, 0.44, 0.10, 0.10)))
                fill(Path(ellipseIn: r(0.74, 0.49, 0.07, 0.07)))
                fill(Path(ellipseIn: r(0.81, 0.40, 0.07, 0.07)))

            case .pcEngine:
                // Compact square console with HuCard slot
                stroke(Path(roundedRect: r(0.16, 0.16, 0.68, 0.68), cornerRadius: s * 0.08))
                fill(Path(roundedRect: r(0.28, 0.26, 0.44, 0.12), cornerRadius: s * 0.03), opacity: 0.75)
                stroke(Path(roundedRect: r(0.26, 0.48, 0.48, 0.24), cornerRadius: s * 0.04), opacity: 0.6)

            case .atari2600:
                // Classic single-stick joystick silhouette
                stroke(Path(roundedRect: r(0.18, 0.54, 0.64, 0.32), cornerRadius: s * 0.06))
                fill(Path(ellipseIn: r(0.26, 0.61, 0.09, 0.09)))
                var stick = Path()
                stick.move(to: p(0.54, 0.54)); stick.addLine(to: p(0.54, 0.22))
                stroke(stick)
                fill(Path(ellipseIn: r(0.45, 0.12, 0.18, 0.18)))

            case .neoGeo:
                // Wide arcade fight-stick deck with ball-top lever + 4 buttons
                stroke(Path(roundedRect: r(0.08, 0.44, 0.84, 0.38), cornerRadius: s * 0.08))
                var lever = Path()
                lever.move(to: p(0.28, 0.44)); lever.addLine(to: p(0.28, 0.24))
                stroke(lever)
                fill(Path(ellipseIn: r(0.21, 0.14, 0.14, 0.14)))
                for (bx, by) in [(0.48, 0.58), (0.58, 0.53), (0.68, 0.53), (0.78, 0.58)] {
                    fill(Path(ellipseIn: r(bx, by, 0.075, 0.075)))
                }

            case .neoGeoPocket:
                // Compact mini handheld with micro-stick circle
                stroke(Path(roundedRect: r(0.14, 0.22, 0.72, 0.56), cornerRadius: s * 0.12))
                stroke(Path(roundedRect: r(0.32, 0.30, 0.36, 0.36), cornerRadius: s * 0.03))
                fill(Path(roundedRect: r(0.32, 0.30, 0.36, 0.36), cornerRadius: s * 0.03), opacity: 0.22)
                stroke(Path(ellipseIn: r(0.18, 0.44, 0.10, 0.10)))
                fill(Path(ellipseIn: r(0.73, 0.49, 0.065, 0.065)))
                fill(Path(ellipseIn: r(0.77, 0.39, 0.065, 0.065)))

            case .arcade:
                // Upright arcade cabinet silhouette
                var cab = Path()
                cab.move(to: p(0.24, 0.10))
                cab.addLine(to: p(0.76, 0.10))
                cab.addLine(to: p(0.76, 0.26))
                cab.addLine(to: p(0.72, 0.48))
                cab.addLine(to: p(0.80, 0.58))
                cab.addLine(to: p(0.76, 0.90))
                cab.addLine(to: p(0.24, 0.90))
                cab.addLine(to: p(0.20, 0.58))
                cab.addLine(to: p(0.28, 0.48))
                cab.addLine(to: p(0.24, 0.26))
                cab.closeSubpath()
                stroke(cab)
                fill(Path(roundedRect: r(0.31, 0.16, 0.38, 0.08), cornerRadius: s * 0.02), opacity: 0.70)
                fill(Path(roundedRect: r(0.32, 0.30, 0.36, 0.20), cornerRadius: s * 0.03), opacity: 0.24)
                stroke(Path(roundedRect: r(0.32, 0.30, 0.36, 0.20), cornerRadius: s * 0.03))

            case .other:
                // Minimal game cartridge silhouette
                stroke(Path(roundedRect: r(0.20, 0.12, 0.60, 0.76), cornerRadius: s * 0.08))
                fill(Path(roundedRect: r(0.30, 0.24, 0.40, 0.34), cornerRadius: s * 0.03), opacity: 0.24)
                var pins = Path()
                pins.move(to: p(0.32, 0.74)); pins.addLine(to: p(0.68, 0.74))
                stroke(pins, opacity: 0.6)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
