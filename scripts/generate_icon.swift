#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let fileManager = FileManager.default
let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let rootDir = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = rootDir.appendingPathComponent("Assets", isDirectory: true)
let masterPNGURL = assetsDir.appendingPathComponent("AppIcon.png")
let icnsURL = assetsDir.appendingPathComponent("AppIcon.icns")

try fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

func makeContinuousRoundedRect(rect: CGRect, radius: CGFloat) -> CGPath {
    // True continuous Apple-style squircle approximation using cubic Beziers.
    let r = min(radius, min(rect.width, rect.height) * 0.5)
    let k: CGFloat = 1.0
    let c = r * 1.28 * k
    let minX = rect.minX, maxX = rect.maxX
    let minY = rect.minY, maxY = rect.maxY

    let path = CGMutablePath()
    path.move(to: CGPoint(x: minX + c, y: maxY))
    path.addLine(to: CGPoint(x: maxX - c, y: maxY))
    // Top-right corner
    path.addCurve(
        to: CGPoint(x: maxX, y: maxY - c),
        control1: CGPoint(x: maxX - c * 0.36, y: maxY),
        control2: CGPoint(x: maxX, y: maxY - c * 0.36)
    )
    path.addLine(to: CGPoint(x: maxX, y: minY + c))
    // Bottom-right corner
    path.addCurve(
        to: CGPoint(x: maxX - c, y: minY),
        control1: CGPoint(x: maxX, y: minY + c * 0.36),
        control2: CGPoint(x: maxX - c * 0.36, y: minY)
    )
    path.addLine(to: CGPoint(x: minX + c, y: minY))
    // Bottom-left corner
    path.addCurve(
        to: CGPoint(x: minX, y: minY + c),
        control1: CGPoint(x: minX + c * 0.36, y: minY),
        control2: CGPoint(x: minX, y: minY + c * 0.36)
    )
    path.addLine(to: CGPoint(x: minX, y: maxY - c))
    // Top-left corner
    path.addCurve(
        to: CGPoint(x: minX + c, y: maxY),
        control1: CGPoint(x: minX, y: maxY - c * 0.36),
        control2: CGPoint(x: minX + c * 0.36, y: maxY)
    )
    path.closeSubpath()
    return path
}

func makeRoundedPolygon(_ points: [CGPoint], radii: [CGFloat]) -> CGPath {
    let path = CGMutablePath()
    let count = points.count
    guard count >= 3 else { return path }

    // Always start at the exact midpoint of the last edge to prevent stray line artifacts.
    let start = CGPoint(
        x: (points[count - 1].x + points[0].x) * 0.5,
        y: (points[count - 1].y + points[0].y) * 0.5
    )
    path.move(to: start)
    for i in 0..<count {
        let curr = points[i]
        let next = points[(i + 1) % count]
        path.addArc(tangent1End: curr, tangent2End: next, radius: radii[i])
    }
    path.closeSubpath()
    return path
}

func makeEmblemPaths() -> (backBlade: CGPath, frontBlade: CGPath) {
    // Centered in 1024x1024 canvas (CoreGraphics Y-up: 0 is bottom, 1024 is top).
    // Two razor-clean, 180°-symmetric interlocking lightning/routing halves forming
    // the unmistakable SwiftClash bolt (high-contrast white upper + electric cyan lower).
    let center = CGPoint(x: 512, y: 512)
    func mirror(_ p: CGPoint) -> CGPoint {
        CGPoint(x: 2 * center.x - p.x, y: 2 * center.y - p.y)
    }

    // Upper blade (Frosted White): razor-clean aerodynamic swift lightning wing pointing up-right.
    let upperPoints: [CGPoint] = [
        CGPoint(x: 618, y: 786), // soaring top-right apex
        CGPoint(x: 274, y: 500), // wide sweeping left wingtip
        CGPoint(x: 526, y: 500)  // crisp horizontal waist
    ]
    let upperRadii: [CGFloat] = [20, 24, 18]

    // Lower blade (Electric Cyan): exact 180° rotational twin with crisp narrow center gap.
    let lowerPoints = upperPoints.map {
        let m = mirror($0)
        return CGPoint(x: m.x + 8, y: m.y - 16)
    }

    // Shift upper slightly up-left for balanced optical tension.
    let frontPoints = upperPoints.map { CGPoint(x: $0.x - 8, y: $0.y + 16) }

    let front = makeRoundedPolygon(frontPoints, radii: upperRadii)
    let back = makeRoundedPolygon(lowerPoints, radii: upperRadii)

    return (back, front)
}

func makeIconBitmap(size: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    let nsContext = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsContext
    let ctx = nsContext.cgContext

    // Always draw in canonical 1024x1024 coordinate space.
    let scale = CGFloat(size) / 1024.0
    ctx.scaleBy(x: scale, y: scale)
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squirclePath = makeContinuousRoundedRect(rect: squircleRect, radius: 186)

    // 1. Soft outer drop shadow (macOS HIG depth).
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 26,
        color: rgba(4, 10, 28, 0.36)
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(rgba(10, 19, 44, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip inside squircle for background gradients, texture, and emblem.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Base diagonal gradient: deep midnight navy -> royal cobalt -> vibrant sapphire.
    let bgGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(10, 19, 44),
            rgba(18, 57, 138),
            rgba(28, 125, 240)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 120, y: 100),
        end: CGPoint(x: 900, y: 924),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Radial electric-cyan bloom near top-left.
    let topLeftGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(76, 212, 255, 0.34),
            rgba(76, 212, 255, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        topLeftGlow,
        startCenter: CGPoint(x: 240, y: 800),
        startRadius: 0,
        endCenter: CGPoint(x: 240, y: 800),
        endRadius: 520,
        options: []
    )

    // Radial indigo-violet depth glow near bottom-right.
    let bottomRightGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(116, 84, 255, 0.28),
            rgba(116, 84, 255, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        bottomRightGlow,
        startCenter: CGPoint(x: 820, y: 190),
        startRadius: 0,
        endCenter: CGPoint(x: 820, y: 190),
        endRadius: 480,
        options: []
    )

    // Subtle concentric network-router rings (skip at tiny sizes for maximum crispness).
    if size >= 64 {
        ctx.saveGState()
        ctx.setStrokeColor(rgba(255, 255, 255, 0.065))
        ctx.setLineWidth(2.6)
        let center = CGPoint(x: 512, y: 512)
        for radius: CGFloat in [268, 354] {
            ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
        }
        // Small luminous cardinal accent nodes on outer ring (128px+ only).
        if size >= 128 {
            ctx.setFillColor(rgba(128, 240, 255, 0.22))
            for angle in [CGFloat.pi * 0.22, CGFloat.pi * 1.22] {
                let pt = CGPoint(x: center.x + cos(angle) * 354, y: center.y + sin(angle) * 354)
                ctx.fillEllipse(in: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12))
            }
        }
        ctx.restoreGState()
    }

    // Soft central glow behind the swift emblem.
    let centerGlow = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(91, 246, 255, 0.26),
            rgba(91, 246, 255, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        centerGlow,
        startCenter: CGPoint(x: 512, y: 512),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 512),
        endRadius: 310,
        options: []
    )

    // 3. Draw the two interlocking Swift-Wing / Routing blades.
    let (backBlade, frontBlade) = makeEmblemPaths()

    // Back blade shadow + vibrant cyan-azure gradient.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -14),
        blur: 24,
        color: rgba(4, 14, 42, 0.42)
    )
    ctx.addPath(backBlade)
    ctx.setFillColor(rgba(29, 168, 255, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(backBlade)
    ctx.clip()
    let backGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(107, 250, 255),
            rgba(38, 198, 255),
            rgba(16, 128, 255)
        ] as CFArray,
        locations: [0.0, 0.48, 1.0]
    )!
    ctx.drawLinearGradient(
        backGradient,
        start: CGPoint(x: 270, y: 560),
        end: CGPoint(x: 750, y: 275),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Front blade shadow (creates crisp 3D overlap over the lower blade).
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -12),
        blur: 24,
        color: rgba(6, 18, 52, 0.45)
    )
    ctx.addPath(frontBlade)
    ctx.setFillColor(rgba(255, 255, 255, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(frontBlade)
    ctx.clip()
    let frontGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(255, 255, 255),
            rgba(241, 249, 255),
            rgba(196, 232, 255)
        ] as CFArray,
        locations: [0.0, 0.58, 1.0]
    )!
    ctx.drawLinearGradient(
        frontGradient,
        start: CGPoint(x: 420, y: 745),
        end: CGPoint(x: 680, y: 460),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // Crisp inner glass edge highlight on the front blade.
    ctx.saveGState()
    ctx.addPath(frontBlade)
    ctx.setStrokeColor(rgba(255, 255, 255, 0.65))
    ctx.setLineWidth(size >= 64 ? 2.5 : 1.0)
    ctx.strokePath()
    ctx.restoreGState()

    // Subtle crisp glass rim stroke around the squircle (fading top -> bottom).
    ctx.saveGState()
    let rimPath = makeContinuousRoundedRect(rect: squircleRect.insetBy(dx: 1.5, dy: 1.5), radius: 184.5)
    ctx.addPath(rimPath)
    ctx.setLineWidth(3.0)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rimGradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            rgba(255, 255, 255, 0.36),
            rgba(255, 255, 255, 0.10),
            rgba(255, 255, 255, 0.04)
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawLinearGradient(
        rimGradient,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 100),
        options: []
    )
    ctx.restoreGState()

    // End squircle clip.
    ctx.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func writePNG(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url, options: .atomic)
}

// 1. Write master 1024x1024 PNG.
let master = makeIconBitmap(size: 1024)
try writePNG(master, to: masterPNGURL)
print("Wrote \(masterPNGURL.path)")

// 2. Build temporary .iconset and convert via iconutil.
let tempDir = fileManager.temporaryDirectory.appendingPathComponent("SwiftClashIcon-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: tempDir) }

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in entries {
    let rep = makeIconBitmap(size: px)
    try writePNG(rep, to: iconsetURL.appendingPathComponent(filename))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()

guard proc.terminationStatus == 0 else {
    throw NSError(domain: "IconGen", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "iconutil failed"])
}

print("Wrote \(icnsURL.path)")
