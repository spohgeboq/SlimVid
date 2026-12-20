#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output_iconset_dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func makeContinuousRoundedRectPath(in rect: CGRect, radius: CGFloat) -> CGPath {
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
        case .curveTo:
            cgPath.addCurve(to: points[2], control1: points[0], control2: points[1])
        case .cubicCurveTo:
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

func renderIcon(pixelSize: Int) -> Data? {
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

    // Scale normalized 1024x1024 design space to target pixel resolution.
    let scale = s / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    // macOS standard squircle icon bounds inside 1024 canvas.
    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let squirclePath = makeContinuousRoundedRectPath(in: iconRect, radius: cornerRadius)

    // 1. Soft Dock drop shadow beneath the squircle.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -20),
        blur: 36,
        color: CGColor(colorSpace: colorSpace, components: [0.02, 0.05, 0.14, 0.42])!
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.08, 0.14, 0.30, 1.0])!)
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Main background gradient clipped to squircle.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    let bgColors = [
        CGColor(colorSpace: colorSpace, components: [0.08, 0.13, 0.31, 1.0])!,  // deep midnight indigo
        CGColor(colorSpace: colorSpace, components: [0.11, 0.32, 0.68, 1.0])!,  // crisp cobalt
        CGColor(colorSpace: colorSpace, components: [0.07, 0.66, 0.78, 1.0])!   // luminous ocean teal
    ] as CFArray
    let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 160, y: 924),
        end: CGPoint(x: 880, y: 100),
        options: []
    )

    // Subtle upper luminous glow for Apple glass depth.
    let glowColors = [
        CGColor(colorSpace: colorSpace, components: [0.42, 0.88, 1.0, 0.24])!,
        CGColor(colorSpace: colorSpace, components: [0.42, 0.88, 1.0, 0.0])!
    ] as CFArray
    let glowGradient = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(
        glowGradient,
        startCenter: CGPoint(x: 512, y: 880),
        startRadius: 0,
        endCenter: CGPoint(x: 512, y: 760),
        endRadius: 560,
        options: [.drawsBeforeStartLocation]
    )

    // 3. Center Video Frame Badge (frosted bright white card).
    let cardRect = CGRect(x: 334, y: 322, width: 356, height: 380)
    let cardPath = makeContinuousRoundedRectPath(in: cardRect, radius: 78)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -18),
        blur: 34,
        color: CGColor(colorSpace: colorSpace, components: [0.03, 0.10, 0.25, 0.42])!
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.96])!)
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle vertical gradient inside the white card.
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    let cardColors = [
        CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.87, 0.94, 0.99, 1.0])!
    ] as CFArray
    let cardGradient = CGGradient(colorsSpace: colorSpace, colors: cardColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        cardGradient,
        start: CGPoint(x: 512, y: cardRect.maxY),
        end: CGPoint(x: 512, y: cardRect.minY),
        options: []
    )
    ctx.restoreGState()

    // 4. Play Triangle inside the center card (optically centered).
    let playPath = CGMutablePath()
    let px: CGFloat = 468
    let py: CGFloat = 512
    let playW: CGFloat = 128
    let playH: CGFloat = 148

    // Rounded play triangle via arcs.
    let pTop = CGPoint(x: px, y: py + playH / 2)
    let pBot = CGPoint(x: px, y: py - playH / 2)
    let pTip = CGPoint(x: px + playW, y: py)
    let r: CGFloat = 18

    playPath.move(to: CGPoint(x: px, y: py))
    playPath.addArc(tangent1End: pTop, tangent2End: pTip, radius: r)
    playPath.addArc(tangent1End: pTip, tangent2End: pBot, radius: r)
    playPath.addArc(tangent1End: pBot, tangent2End: pTop, radius: r)
    playPath.closeSubpath()

    ctx.saveGState()
    ctx.addPath(playPath)
    ctx.clip()
    let playColors = [
        CGColor(colorSpace: colorSpace, components: [0.10, 0.25, 0.62, 1.0])!,
        CGColor(colorSpace: colorSpace, components: [0.06, 0.57, 0.75, 1.0])!
    ] as CFArray
    let playGrad = CGGradient(colorsSpace: colorSpace, colors: playColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        playGrad,
        start: CGPoint(x: px, y: py + 90),
        end: CGPoint(x: px + playW, y: py - 90),
        options: []
    )
    ctx.restoreGState()

    // 5. Left & Right inward compression chevrons (visually compressing the video frame).
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -8),
        blur: 18,
        color: CGColor(colorSpace: colorSpace, components: [0.02, 0.08, 0.22, 0.35])!
    )
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [0.95, 0.99, 1.0, 0.95])!)
    ctx.setLineWidth(46)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    // Left chevron pointing RIGHT (->)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 190, y: 616))
    ctx.addLine(to: CGPoint(x: 274, y: 512))
    ctx.addLine(to: CGPoint(x: 190, y: 408))
    ctx.strokePath()

    // Right chevron pointing LEFT (<-)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: 834, y: 616))
    ctx.addLine(to: CGPoint(x: 750, y: 512))
    ctx.addLine(to: CGPoint(x: 834, y: 408))
    ctx.strokePath()
    ctx.restoreGState()

    // 6. Crisp inner specular rim on the squircle.
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1.0, 1.0, 1.0, 0.22])!)
    ctx.setLineWidth(6)
    ctx.strokePath()

    ctx.restoreGState()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    return rep.representation(using: .png, properties: [:])
}

let specs: [(name: String, pixels: Int)] = [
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

for spec in specs {
    guard let pngData = renderIcon(pixelSize: spec.pixels) else {
        fputs("Failed to render \(spec.name)\n", stderr)
        exit(1)
    }
    let fileURL = outputDir.appendingPathComponent(spec.name)
    try pngData.write(to: fileURL)
}

if CommandLine.arguments.count >= 3 {
    let chromeIconsDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    try FileManager.default.createDirectory(at: chromeIconsDir, withIntermediateDirectories: true)
    let chromeSpecs: [(name: String, pixels: Int)] = [
        ("icon16.png", 16),
        ("icon32.png", 32),
        ("icon48.png", 48),
        ("icon128.png", 128)
    ]
    for spec in chromeSpecs {
        guard let pngData = renderIcon(pixelSize: spec.pixels) else {
            fputs("Failed to render Chrome \(spec.name)\n", stderr)
            exit(1)
        }
        try pngData.write(to: chromeIconsDir.appendingPathComponent(spec.name))
    }
    print("Generated Chrome icons at \(chromeIconsDir.path)")
}

print("Generated iconset at \(outputDir.path)")
