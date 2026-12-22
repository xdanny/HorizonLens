#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp macOS Liquid Glass "HorizonLens" app icon into an .iconset
// and compiles it to AppIcon.icns via iconutil.

func renderIcon(pixelSize: Int) -> CGImage {
    let size = CGFloat(pixelSize)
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

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS HIG icon grid: 824x824 rounded squircle centered inside 1024x1024 canvas
    let inset = size * (100.0 / 1024.0)
    let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let cornerRadius = cardRect.width * 0.225

    // Subtle outer drop shadow (visible on light wallpaper/Finder)
    ctx.saveGState()
    let cardPath = CGPath(
        roundedRect: cardRect,
        cornerWidth: cornerRadius,
        cornerHeight: cornerRadius,
        transform: nil
    )
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.014),
        blur: size * 0.032,
        color: CGColor(colorSpace: colorSpace, components: [0.0, 0.02, 0.08, 0.42])!
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.05, 0.08, 0.16, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip everything inside the squircle card
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    // 1. Deep nocturnal obsidian-to-indigo gradient backdrop
    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.035, 0.055, 0.125, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.065, 0.115, 0.245, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.030, 0.050, 0.110, 1.0])!,
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0])!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: size * 0.5, y: cardRect.maxY),
        end: CGPoint(x: size * 0.5, y: cardRect.minY),
        options: []
    )

    // 2. Ambient aurora bloom behind the horizon
    let center = CGPoint(x: size * 0.5, y: size * 0.5)
    let bloomColors = [
        CGColor(colorSpace: colorSpace, components: [0.22, 0.72, 1.0, 0.52])!,
        CGColor(colorSpace: colorSpace, components: [0.32, 0.48, 0.98, 0.24])!,
        CGColor(colorSpace: colorSpace, components: [0.10, 0.16, 0.40, 0.0])!,
    ] as CFArray
    let bloomGradient = CGGradient(colorsSpace: colorSpace, colors: bloomColors, locations: [0.0, 0.48, 1.0])!
    ctx.drawRadialGradient(
        bloomGradient,
        startCenter: CGPoint(x: center.x, y: center.y - size * 0.03),
        startRadius: size * 0.02,
        endCenter: center,
        endRadius: cardRect.width * 0.56,
        options: [.drawsAfterEndLocation]
    )

    // 3. Top notch pill silhouette hint (subtle dark glass capsule at top of icon)
    let pillW = cardRect.width * 0.34
    let pillH = cardRect.height * 0.078
    let pillRect = CGRect(
        x: center.x - pillW * 0.5,
        y: cardRect.maxY - cardRect.height * 0.155,
        width: pillW,
        height: pillH
    )
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.5, cornerHeight: pillH * 0.5, transform: nil)
    ctx.addPath(pillPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.02, 0.03, 0.07, 0.72])!)
    ctx.fillPath()
    ctx.addPath(pillPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.75, 0.90, 1.0, 0.24])!)
    ctx.setLineWidth(max(1.0, size * 0.004))
    ctx.strokePath()

    // Live indicator dot inside pill
    let dotR = pillH * 0.22
    let dotRect = CGRect(
        x: pillRect.minX + pillH * 0.32,
        y: pillRect.midY - dotR,
        width: dotR * 2,
        height: dotR * 2
    )
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.22, 0.92, 0.62, 0.95])!)
    ctx.fillEllipse(in: dotRect)

    // 4. Liquid Glass Lens — outer frosted optical disc
    let lensRadius = cardRect.width * 0.285
    let lensCenter = CGPoint(x: center.x, y: center.y - cardRect.height * 0.035)
    let lensRect = CGRect(
        x: lensCenter.x - lensRadius,
        y: lensCenter.y - lensRadius,
        width: lensRadius * 2,
        height: lensRadius * 2
    )

    // Outer glass body fill
    ctx.saveGState()
    ctx.addEllipse(in: lensRect)
    ctx.clip()

    let glassFillColors = [
        CGColor(colorSpace: colorSpace, components: [0.85, 0.95, 1.0, 0.34])!,
        CGColor(colorSpace: colorSpace, components: [0.30, 0.62, 0.96, 0.20])!,
        CGColor(colorSpace: colorSpace, components: [0.08, 0.16, 0.38, 0.48])!,
    ] as CFArray
    let glassFill = CGGradient(colorsSpace: colorSpace, colors: glassFillColors, locations: [0.0, 0.45, 1.0])!
    ctx.drawLinearGradient(
        glassFill,
        start: CGPoint(x: lensCenter.x - lensRadius * 0.35, y: lensRect.maxY),
        end: CGPoint(x: lensCenter.x + lensRadius * 0.35, y: lensRect.minY),
        options: []
    )

    // Luminous horizon line slicing across the lens
    let horizonY = lensCenter.y - lensRadius * 0.04
    let horizonGlowColors = [
        CGColor(colorSpace: colorSpace, components: [0.35, 0.92, 1.0, 0.0])!,
        CGColor(colorSpace: colorSpace, components: [0.55, 0.95, 1.0, 0.92])!,
        CGColor(colorSpace: colorSpace, components: [0.35, 0.92, 1.0, 0.0])!,
    ] as CFArray
    let horizonGlow = CGGradient(colorsSpace: colorSpace, colors: horizonGlowColors, locations: [0.0, 0.5, 1.0])!
    ctx.saveGState()
    let bandH = lensRadius * 0.36
    ctx.clip(to: CGRect(x: lensRect.minX, y: horizonY - bandH * 0.5, width: lensRect.width, height: bandH))
    ctx.drawLinearGradient(
        horizonGlow,
        start: CGPoint(x: lensCenter.x, y: horizonY - bandH * 0.5),
        end: CGPoint(x: lensCenter.x, y: horizonY + bandH * 0.5),
        options: []
    )
    ctx.restoreGState()

    // Crisp white-cyan horizon core beam
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.92, 0.99, 1.0, 0.96])!)
    ctx.setLineWidth(max(1.2, size * 0.011))
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: lensRect.minX + lensRadius * 0.16, y: horizonY))
    ctx.addLine(to: CGPoint(x: lensRect.maxX - lensRadius * 0.16, y: horizonY))
    ctx.strokePath()

    // Inner optical core aperture
    let coreRadius = lensRadius * 0.44
    let coreColors = [
        CGColor(colorSpace: colorSpace, components: [0.95, 0.99, 1.0, 0.85])!,
        CGColor(colorSpace: colorSpace, components: [0.38, 0.80, 1.0, 0.42])!,
        CGColor(colorSpace: colorSpace, components: [0.12, 0.25, 0.62, 0.10])!,
    ] as CFArray
    let coreGrad = CGGradient(colorsSpace: colorSpace, colors: coreColors, locations: [0.0, 0.48, 1.0])!
    ctx.drawRadialGradient(
        coreGrad,
        startCenter: CGPoint(x: lensCenter.x, y: horizonY + coreRadius * 0.15),
        startRadius: 0,
        endCenter: lensCenter,
        endRadius: coreRadius,
        options: []
    )

    // Upper specular glass crescent highlight
    let crescentRect = CGRect(
        x: lensCenter.x - lensRadius * 0.72,
        y: lensCenter.y + lensRadius * 0.14,
        width: lensRadius * 1.44,
        height: lensRadius * 0.78
    )
    let crescentColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.56])!,
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.0])!,
    ] as CFArray
    let crescentGrad = CGGradient(colorsSpace: colorSpace, colors: crescentColors, locations: [0.0, 1.0])!
    ctx.saveGState()
    ctx.addEllipse(in: crescentRect)
    ctx.clip()
    ctx.drawLinearGradient(
        crescentGrad,
        start: CGPoint(x: lensCenter.x, y: crescentRect.maxY),
        end: CGPoint(x: lensCenter.x, y: crescentRect.minY),
        options: []
    )
    ctx.restoreGState()
    ctx.restoreGState() // end lens clip

    // Specular lens rim stroke
    ctx.addEllipse(in: lensRect)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.85, 0.96, 1.0, 0.72])!)
    ctx.setLineWidth(max(1.2, size * 0.012))
    ctx.strokePath()

    // Inner subtle ring
    let midRingR = lensRadius * 0.72
    ctx.addEllipse(in: CGRect(
        x: lensCenter.x - midRingR,
        y: lensCenter.y - midRingR,
        width: midRingR * 2,
        height: midRingR * 2
    ))
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.75, 0.92, 1.0, 0.25])!)
    ctx.setLineWidth(max(0.8, size * 0.005))
    ctx.strokePath()

    // 5. Outer card top-edge Liquid Glass rim bevel
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.78, 0.91, 1.0, 0.30])!)
    ctx.setLineWidth(max(1.0, size * 0.014))
    ctx.strokePath()

    ctx.restoreGState()
    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
}

let outputPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "Resources/AppIcon.icns"

let outputURL = URL(fileURLWithPath: outputPath)
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("HorizonLensIcon-\(UUID().uuidString)")
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset")

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, pixels) in specs {
    let image = renderIcon(pixelSize: pixels)
    try savePNG(image, to: iconsetURL.appendingPathComponent(filename))
}

try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
try process.run()
process.waitUntilExit()

guard process.terminationStatus == 0 else {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(process.terminationStatus)
}

print("Generated \(outputURL.path)")
