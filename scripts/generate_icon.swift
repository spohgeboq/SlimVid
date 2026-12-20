#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Usage:
//   generate_icon.swift <source_image_path> <output_iconset_dir> [chrome_icons_dir] [readme_icon_png]
guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate_icon.swift <source_image> <output_iconset_dir> [chrome_icons_dir] [readme_icon_png]\n", stderr)
    exit(1)
}

let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

guard let nsImage = NSImage(contentsOf: sourceURL),
      let sourceCGImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load source icon image at \(sourceURL.path)\n", stderr)
    exit(1)
}

func makeRoundedRectPath(in rect: CGRect, radius: CGFloat) -> CGPath {
    let bezier = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let cgPath = CGMutablePath()
    var points = [NSPoint](repeating: .zero, count: 3)
    for index in 0..<bezier.elementCount {
        let type = bezier.element(at: index, associatedPoints: &points)
        switch type {
        case .moveTo:
            cgPath.move(to: points[0])
        case .lineTo:
            cgPath.addLine(to: points[0])
        case .curveTo, .cubicCurveTo:
            cgPath.addCurve(to: points[2], control1: points[0], control2: points[1])
        case .quadraticCurveTo:
            cgPath.addQuadCurve(to: points[1], control: points[0])
        case .closePath:
            cgPath.closeSubpath()
        @unknown default:
            break
        }
    }
    return cgPath
}

enum IconStyle {
    case macOSDock   // Standard Apple macOS squircle padding (100px inset on 1024 canvas) + Dock drop shadow
    case chromeTile  // Tighter inset (4%) so small 16px/32px Chrome toolbar icons stay bold & readable
    case readmeHero  // Subtle inset (6%) + gentle soft shadow for GitHub README hero display
}

func renderIcon(pixelSize: Int, style: IconStyle) -> Data? {
    let s = CGFloat(pixelSize)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let scale = s / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let iconRect: CGRect
    let cornerRadius: CGFloat
    let shadowBlur: CGFloat
    let shadowOffsetY: CGFloat
    let shadowAlpha: CGFloat

    switch style {
    case .macOSDock:
        iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        cornerRadius = 186
        shadowBlur = 34
        shadowOffsetY = -18
        shadowAlpha = 0.34
    case .chromeTile:
        iconRect = CGRect(x: 36, y: 36, width: 952, height: 952)
        cornerRadius = 215
        shadowBlur = 0
        shadowOffsetY = 0
        shadowAlpha = 0
    case .readmeHero:
        iconRect = CGRect(x: 56, y: 56, width: 912, height: 912)
        cornerRadius = 204
        shadowBlur = 28
        shadowOffsetY = -12
        shadowAlpha = 0.24
    }

    let squirclePath = makeRoundedRectPath(in: iconRect, radius: cornerRadius)

    // 1. Soft ambient shadow under squircle (macOS Dock & README).
    if shadowAlpha > 0 {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: shadowOffsetY),
            blur: shadowBlur,
            color: CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, shadowAlpha])!
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.92, 0.85, 1.0])!)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 2. Draw user artwork clipped to squircle with aspect-fill.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let imgW = CGFloat(sourceCGImage.width)
    let imgH = CGFloat(sourceCGImage.height)
    let fillScale = max(iconRect.width / imgW, iconRect.height / imgH)
    let drawW = imgW * fillScale
    let drawH = imgH * fillScale
    let drawRect = CGRect(
        x: iconRect.midX - drawW / 2.0,
        y: iconRect.midY - drawH / 2.0,
        width: drawW,
        height: drawH
    )
    ctx.draw(sourceCGImage, in: drawRect)

    // 3. Crisp hairline rim so the warm cream background separates cleanly on macOS Light Mode.
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.14])!)
    ctx.setLineWidth(style == .chromeTile ? 14 : 8)
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    return rep.representation(using: .png, properties: [:])
}

let macSpecs: [(name: String, pixels: Int)] = [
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

for spec in macSpecs {
    guard let pngData = renderIcon(pixelSize: spec.pixels, style: .macOSDock) else {
        fputs("Failed to render \(spec.name)\n", stderr)
        exit(1)
    }
    try pngData.write(to: outputDir.appendingPathComponent(spec.name))
}
print("Generated macOS iconset at \(outputDir.path)")

if CommandLine.arguments.count >= 4 {
    let chromeIconsDir = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
    try FileManager.default.createDirectory(at: chromeIconsDir, withIntermediateDirectories: true)
    let chromeSpecs: [(name: String, pixels: Int)] = [
        ("icon16.png", 16),
        ("icon32.png", 32),
        ("icon48.png", 48),
        ("icon128.png", 128)
    ]
    for spec in chromeSpecs {
        guard let pngData = renderIcon(pixelSize: spec.pixels, style: .chromeTile) else {
            fputs("Failed to render Chrome \(spec.name)\n", stderr)
            exit(1)
        }
        try pngData.write(to: chromeIconsDir.appendingPathComponent(spec.name))
    }
    print("Generated Chrome icons at \(chromeIconsDir.path)")
}

if CommandLine.arguments.count >= 5 {
    let readmeIconURL = URL(fileURLWithPath: CommandLine.arguments[4])
    try FileManager.default.createDirectory(at: readmeIconURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let pngData = renderIcon(pixelSize: 512, style: .readmeHero) else {
        fputs("Failed to render README icon\n", stderr)
        exit(1)
    }
    try pngData.write(to: readmeIconURL)
    print("Generated README hero icon at \(readmeIconURL.path)")
}
