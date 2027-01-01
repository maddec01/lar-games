#!/usr/bin/env swift
// Reproducibly generates LarGames/Assets.xcassets/AppIcon.appiconset from lar-brand/tools/build.mjs
// exact geometry and OKLCH palette (dedicated Games hue: 345).
// Usage: swift scripts/generate-app-icon.swift

import AppKit
import CoreGraphics
import Foundation

// Exact constants from lar-brand/tools/build.mjs
let cornerRatio: CGFloat = 3.0 / 27.52
let blockCornerRatio: CGFloat = 0.14
let gamesHueDegrees: Double = 345.0

struct SRGB {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat

    var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    func withAlpha(_ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

func oklchToSRGB(L: Double, C: Double, hDegrees: Double) -> SRGB {
    let rad = hDegrees * .pi / 180.0
    let a = C * cos(rad)
    let b = C * sin(rad)
    let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3.0)
    let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3.0)
    let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3.0)

    func gamma(_ linear: Double) -> CGFloat {
        let clamped = min(1.0, max(0.0, linear))
        let encoded = clamped > 0.0031308
            ? 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
            : 12.92 * clamped
        return CGFloat(encoded)
    }

    return SRGB(
        r: gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
        g: gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
        b: gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    )
}

func makeMarkLPath(bar t: CGFloat) -> CGPath {
    // 0..100 SVG coordinate space (y increases downward): flat ends, square inner corner, rounded outer corner
    let c = cornerRatio * t
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: 0))
    path.addLine(to: CGPoint(x: t, y: 0))
    path.addLine(to: CGPoint(x: t, y: 100 - t))
    path.addLine(to: CGPoint(x: 100, y: 100 - t))
    path.addLine(to: CGPoint(x: 100, y: 100))
    path.addLine(to: CGPoint(x: c, y: 100))
    path.addArc(center: CGPoint(x: c, y: 100 - c), radius: c, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
    path.closeSubpath()
    return path
}

func makeRoundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func renderIcon(pixelSize: Int) -> CGImage {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Flip to top-left origin matching SVG (0..1024)
    let scale = CGFloat(pixelSize) / 1024.0
    ctx.translateBy(x: 0, y: CGFloat(pixelSize))
    ctx.scaleBy(x: scale, y: -scale)

    let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = makeRoundedRect(tileRect, radius: 185.4)

    // macOS outer drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 20 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.30))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    ctx.addPath(tilePath)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to macOS squircle tile and draw in 0..100 tile space
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.translateBy(x: 100, y: 100)
    ctx.scaleBy(x: 8.24, y: 8.24)

    let top = oklchToSRGB(L: 0.34, C: 0.085, hDegrees: gamesHueDegrees)
    let bottom = oklchToSRGB(L: 0.16, C: 0.055, hDegrees: gamesHueDegrees)
    let plane1 = oklchToSRGB(L: 0.46, C: 0.09, hDegrees: gamesHueDegrees)
    let plane2 = oklchToSRGB(L: 0.52, C: 0.09, hDegrees: gamesHueDegrees)

    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: [top.cgColor, bottom.cgColor] as CFArray, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 100), options: [])

    // Two quiet overlapping planes from lar-brand bgLayer
    ctx.setFillColor(plane1.withAlpha(0.35))
    ctx.addPath(makeRoundedRect(CGRect(x: 36, y: 40, width: 104, height: 104), radius: 104 * blockCornerRatio))
    ctx.fillPath()

    ctx.setFillColor(plane2.withAlpha(0.30))
    ctx.addPath(makeRoundedRect(CGRect(x: 60, y: 62, width: 104, height: 104), radius: 104 * blockCornerRatio))
    ctx.fillPath()

    // Glyph layer (58×58 centered at 50,51 in tile space, matching lar-brand glyphLayer)
    let glyphSize: CGFloat = 58.0
    let k = glyphSize / 100.0
    ctx.saveGState()
    ctx.translateBy(x: 50 - glyphSize / 2, y: 50 - glyphSize / 2 + 1)
    ctx.scaleBy(x: k, y: k)
    ctx.setShadow(offset: CGSize(width: 0, height: -2.2 * 8.24 * scale), blur: 4.0 * 8.24 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))

    // Construct Lar Games glyph: brand L (bar=19) + controller block in X0..100 × 0..62 with D-pad & action buttons cut out
    let T: CGFloat = 19
    let X0: CGFloat = 38
    let S: CGFloat = 62

    let glyphPath = CGMutablePath()
    glyphPath.addPath(makeMarkLPath(bar: T))
    // Outer tucked block (controller silhouette using BLOCK_R)
    glyphPath.addPath(makeRoundedRect(CGRect(x: X0, y: 0, width: S, height: S), radius: S * blockCornerRatio))

    // Cutouts inside the block: clean cross D-pad on bottom-left + 2 action dots on top-right
    let dpadArm: CGFloat = 7.5
    let dpadLen: CGFloat = 22.0
    let dpadCX: CGFloat = X0 + 20.5
    let dpadCY: CGFloat = 38.0
    let cutoutPath = CGMutablePath()
    cutoutPath.addPath(makeRoundedRect(CGRect(x: dpadCX - dpadLen / 2, y: dpadCY - dpadArm / 2, width: dpadLen, height: dpadArm), radius: dpadArm * blockCornerRatio))
    cutoutPath.addPath(makeRoundedRect(CGRect(x: dpadCX - dpadArm / 2, y: dpadCY - dpadLen / 2, width: dpadArm, height: dpadLen), radius: dpadArm * blockCornerRatio))
    // Action button dots (A/B diagonal)
    cutoutPath.addEllipse(in: CGRect(x: X0 + 42.5 - 5.2, y: 18.0 - 5.2, width: 10.4, height: 10.4))
    cutoutPath.addEllipse(in: CGRect(x: X0 + 48.0 - 5.2, y: 31.5 - 5.2, width: 10.4, height: 10.4))

    // Render glyph into an offscreen transparency layer so cutouts reveal the tile gradient cleanly
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.saveGState()
    ctx.addPath(glyphPath)
    ctx.clip()
    let glyphGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            CGColor(srgbRed: 0.886, green: 0.894, blue: 0.918, alpha: 1.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(glyphGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 100), options: [])
    ctx.restoreGState()

    ctx.setBlendMode(.clear)
    ctx.addPath(cutoutPath)
    ctx.fillPath()
    ctx.endTransparencyLayer()

    ctx.restoreGState()
    ctx.restoreGState()

    // Subtle 8% white inner rim stroke matching lar-brand ART.mac
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08))
    ctx.setLineWidth(1.0)
    ctx.addPath(makeRoundedRect(CGRect(x: 100.5, y: 100.5, width: 823, height: 823), radius: 185.0))
    ctx.strokePath()

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "generate-app-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url, options: .atomic)
}

let scriptURL = URL(fileURLWithPath: #filePath)
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let appIconDir = repoRoot.appendingPathComponent("LarGames/Assets.xcassets/AppIcon.appiconset")
let assetsDir = repoRoot.appendingPathComponent("LarGames/Assets.xcassets")

try FileManager.default.createDirectory(at: appIconDir, withIntermediateDirectories: true)

var entries: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let filename = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        let px = pt * scale
        let img = renderIcon(pixelSize: px)
        try savePNG(img, to: appIconDir.appendingPathComponent(filename))
        entries.append([
            "filename": filename,
            "idiom": "mac",
            "scale": "\(scale)x",
            "size": "\(pt)x\(pt)"
        ])
    }
}

let appIconContents: [String: Any] = [
    "images": entries,
    "info": ["author": "xcode", "version": 1]
]
let appIconJSON = try JSONSerialization.data(withJSONObject: appIconContents, options: [.prettyPrinted, .sortedKeys])
try appIconJSON.write(to: appIconDir.appendingPathComponent("Contents.json"))

let catalogContents: [String: Any] = [
    "info": ["author": "xcode", "version": 1]
]
let catalogJSON = try JSONSerialization.data(withJSONObject: catalogContents, options: [.prettyPrinted, .sortedKeys])
try catalogJSON.write(to: assetsDir.appendingPathComponent("Contents.json"))

print("Generated Lar Games AppIcon.appiconset at \(appIconDir.path)")
