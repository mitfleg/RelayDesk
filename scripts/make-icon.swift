import AppKit
import CoreGraphics
import Foundation

func drawRelayDeskIcon(pixels: Int) -> NSBitmapImageRep {
    let dim = CGFloat(pixels)
    let compact = pixels <= 36
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: dim, y: dim)

    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: cs, components: [r, g, b, a])!
    }
    let allGradOpts: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

    // Apple macOS Tahoe squircle geometry
    let inset: CGFloat = compact ? 0.04 : 0.088
    let size: CGFloat = 1.0 - inset * 2.0
    let tileRect = CGRect(x: inset, y: inset, width: size, height: size)
    let corner = size * 0.228
    let squircle = CGPath(roundedRect: tileRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Exterior drop shadow (CoreGraphics setShadow uses device pixels!)
    if !compact {
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -0.020 * dim),
            blur: 0.046 * dim,
            color: color(0.01, 0.03, 0.10, 0.48)
        )
        ctx.addPath(squircle)
        ctx.setFillColor(color(0.05, 0.09, 0.22, 1.0))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Clip inside squircle tile
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // 1. Rich Sapphire-Midnight base gradient
    let bgGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.11, 0.21, 0.48),
            color(0.05, 0.10, 0.26),
            color(0.02, 0.05, 0.14)
        ] as CFArray,
        locations: [0.0, 0.54, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 0.22, y: 0.94),
        end: CGPoint(x: 0.78, y: 0.06),
        options: allGradOpts
    )

    // 2. Ambient Liquid Glass caustics & refraction auroras
    let cyanAurora = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.16, 0.68, 1.00, 0.52),
            color(0.15, 0.40, 0.94, 0.20),
            color(0.04, 0.09, 0.24, 0.0)
        ] as CFArray,
        locations: [0.0, 0.48, 1.0]
    )!
    ctx.drawRadialGradient(
        cyanAurora,
        startCenter: CGPoint(x: 0.50, y: 0.31),
        startRadius: 0,
        endCenter: CGPoint(x: 0.50, y: 0.35),
        endRadius: 0.48,
        options: [.drawsBeforeStartLocation]
    )

    let indigoAurora = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.46, 0.38, 0.98, 0.36),
            color(0.20, 0.25, 0.68, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        indigoAurora,
        startCenter: CGPoint(x: 0.26, y: 0.78),
        startRadius: 0,
        endCenter: CGPoint(x: 0.28, y: 0.76),
        endRadius: 0.44,
        options: [.drawsBeforeStartLocation]
    )

    let mintAurora = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.10, 0.80, 0.66, 0.22),
            color(0.06, 0.40, 0.45, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        mintAurora,
        startCenter: CGPoint(x: 0.76, y: 0.68),
        startRadius: 0,
        endCenter: CGPoint(x: 0.74, y: 0.66),
        endRadius: 0.36,
        options: [.drawsBeforeStartLocation]
    )

    // 3. Sculpted Liquid Glass Prism-Shield Path
    func makeShieldPath(scale s: CGFloat = 1.0) -> CGPath {
        let cx: CGFloat = 0.50
        let cy: CGFloat = 0.505
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: cx + (x - cx) * s, y: cy + (y - cy) * s)
        }
        let p = CGMutablePath()
        p.move(to: pt(0.50, 0.822))
        p.addCurve(to: pt(0.758, 0.728), control1: pt(0.588, 0.818), control2: pt(0.688, 0.770))
        p.addCurve(to: pt(0.738, 0.458), control1: pt(0.780, 0.712), control2: pt(0.770, 0.578))
        p.addCurve(to: pt(0.50, 0.192), control1: pt(0.702, 0.326), control2: pt(0.588, 0.226))
        p.addCurve(to: pt(0.262, 0.458), control1: pt(0.412, 0.226), control2: pt(0.298, 0.326))
        p.addCurve(to: pt(0.242, 0.728), control1: pt(0.230, 0.578), control2: pt(0.220, 0.712))
        p.addCurve(to: pt(0.50, 0.822), control1: pt(0.312, 0.770), control2: pt(0.412, 0.818))
        p.closeSubpath()
        return p
    }

    let shield = makeShieldPath(scale: compact ? 1.08 : 1.0)

    // Shield soft elevation shadow & outer ambient glow (scaled by dim!)
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -0.026 * dim),
        blur: 0.062 * dim,
        color: color(0.01, 0.03, 0.11, 0.72)
    )
    ctx.addPath(shield)
    ctx.setFillColor(color(0.11, 0.25, 0.55, 0.45))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside the Glass Shield
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.clip()

    // Frosted Liquid Glass body fill
    let shieldGlass = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.86, 0.95, 1.00, 0.34),
            color(0.42, 0.72, 1.00, 0.16),
            color(0.10, 0.25, 0.60, 0.26),
            color(0.22, 0.76, 0.98, 0.28)
        ] as CFArray,
        locations: [0.0, 0.36, 0.75, 1.0]
    )!
    ctx.drawLinearGradient(
        shieldGlass,
        start: CGPoint(x: 0.28, y: 0.83),
        end: CGPoint(x: 0.68, y: 0.19),
        options: allGradOpts
    )

    if !compact {
        // Left prism facet refraction
        let leftFacet = CGMutablePath()
        leftFacet.move(to: CGPoint(x: 0.50, y: 0.84))
        leftFacet.addLine(to: CGPoint(x: 0.50, y: 0.18))
        leftFacet.addLine(to: CGPoint(x: 0.20, y: 0.18))
        leftFacet.addLine(to: CGPoint(x: 0.20, y: 0.84))
        leftFacet.closeSubpath()
        ctx.saveGState()
        ctx.addPath(leftFacet)
        ctx.clip()
        let facetGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                color(1.0, 1.0, 1.0, 0.14),
                color(1.0, 1.0, 1.0, 0.01)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(facetGrad, start: CGPoint(x: 0.24, y: 0.80), end: CGPoint(x: 0.50, y: 0.36), options: allGradOpts)
        ctx.restoreGState()

        // Curved top glass specular reflection
        let gloss = CGMutablePath()
        gloss.move(to: CGPoint(x: 0.18, y: 0.76))
        gloss.addCurve(to: CGPoint(x: 0.82, y: 0.63), control1: CGPoint(x: 0.38, y: 0.78), control2: CGPoint(x: 0.62, y: 0.71))
        gloss.addLine(to: CGPoint(x: 0.82, y: 0.88))
        gloss.addLine(to: CGPoint(x: 0.18, y: 0.88))
        gloss.closeSubpath()
        ctx.saveGState()
        ctx.addPath(gloss)
        ctx.clip()
        let glossGrad = CGGradient(
            colorsSpace: cs,
            colors: [
                color(1.0, 1.0, 1.0, 0.24),
                color(1.0, 1.0, 1.0, 0.02)
            ] as CFArray,
            locations: [0.0, 1.0]
        )!
        ctx.drawLinearGradient(glossGrad, start: CGPoint(x: 0.44, y: 0.84), end: CGPoint(x: 0.54, y: 0.63), options: allGradOpts)
        ctx.restoreGState()
    }

    // Center prism core glow
    let coreGlow = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.56, 0.88, 1.0, 0.42),
            color(0.30, 0.68, 1.0, 0.0)
        ] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(
        coreGlow,
        startCenter: CGPoint(x: 0.50, y: 0.465),
        startRadius: 0,
        endCenter: CGPoint(x: 0.50, y: 0.465),
        endRadius: 0.20,
        options: [.drawsBeforeStartLocation]
    )

    // 4. Fluid Optical Route Streams inside the Prism Shield
    let origin = CGPoint(x: 0.50, y: 0.315)
    let hub = CGPoint(x: 0.50, y: 0.465)
    let leftDest = CGPoint(x: 0.352, y: 0.625)
    let midDest = CGPoint(x: 0.50, y: 0.688)
    let rightDest = CGPoint(x: 0.648, y: 0.625)

    let beamWidth: CGFloat = compact ? 0.044 : 0.028

    func strokeOpticalBeam(_ path: CGPath, glow: CGColor, core: CGColor, width: CGFloat) {
        // Outer soft optical bloom (device pixels!)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: (compact ? 0.030 : 0.044) * dim, color: glow)
        ctx.addPath(path)
        ctx.setStrokeColor(glow)
        ctx.setLineWidth(width * 1.35)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp luminous core filament
        ctx.saveGState()
        ctx.addPath(path)
        ctx.setStrokeColor(core)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Left S-curve branch (Amber-Coral — Claude)
    let leftBranch = CGMutablePath()
    leftBranch.move(to: hub)
    leftBranch.addCurve(to: leftDest, control1: CGPoint(x: 0.50, y: 0.545), control2: CGPoint(x: 0.365, y: 0.548))
    strokeOpticalBeam(leftBranch, glow: color(0.98, 0.58, 0.20, 0.86), core: color(1.0, 0.86, 0.62, 0.97), width: beamWidth)

    // Right S-curve branch (Emerald-Mint — BB)
    let rightBranch = CGMutablePath()
    rightBranch.move(to: hub)
    rightBranch.addCurve(to: rightDest, control1: CGPoint(x: 0.50, y: 0.545), control2: CGPoint(x: 0.635, y: 0.548))
    strokeOpticalBeam(rightBranch, glow: color(0.12, 0.88, 0.64, 0.86), core: color(0.68, 0.99, 0.86, 0.97), width: beamWidth)

    // Center branch & trunk (Ice Sky-Blue — Antigravity & source)
    let midBranch = CGMutablePath()
    midBranch.move(to: hub)
    midBranch.addLine(to: midDest)
    strokeOpticalBeam(midBranch, glow: color(0.28, 0.76, 1.0, 0.92), core: color(0.94, 0.99, 1.0, 0.99), width: beamWidth)

    let trunk = CGMutablePath()
    trunk.move(to: origin)
    trunk.addLine(to: hub)
    strokeOpticalBeam(trunk, glow: color(0.28, 0.78, 1.0, 0.88), core: color(0.92, 0.98, 1.0, 0.98), width: beamWidth * 1.12)

    func drawJewelNode(_ pt: CGPoint, radius: CGFloat, halo: CGColor, ring: CGColor) {
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: radius * 1.9 * dim, color: halo)
        ctx.setFillColor(ring)
        ctx.fillEllipse(in: CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()

        let inner = radius * 0.52
        ctx.setFillColor(color(1.0, 1.0, 1.0, 0.97))
        ctx.fillEllipse(in: CGRect(x: pt.x - inner, y: pt.y - inner, width: inner * 2, height: inner * 2))
    }

    let nodeR: CGFloat = compact ? 0.042 : 0.033
    drawJewelNode(origin, radius: nodeR * 1.08, halo: color(0.28, 0.80, 1.0, 0.95), ring: color(0.56, 0.89, 1.0, 1.0))
    drawJewelNode(leftDest, radius: nodeR, halo: color(0.98, 0.56, 0.18, 0.95), ring: color(0.99, 0.72, 0.36, 1.0))
    drawJewelNode(midDest, radius: nodeR * 1.05, halo: color(0.32, 0.78, 1.0, 0.95), ring: color(0.62, 0.91, 1.0, 1.0))
    drawJewelNode(rightDest, radius: nodeR, halo: color(0.12, 0.88, 0.64, 0.95), ring: color(0.34, 0.93, 0.72, 1.0))
    drawJewelNode(hub, radius: nodeR * 1.10, halo: color(0.75, 0.93, 1.0, 0.98), ring: color(0.88, 0.97, 1.0, 1.0))

    ctx.restoreGState() // end shield clip

    // 5. Double Specular Liquid Glass Rim around the Shield
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.setLineWidth(compact ? 0.024 : 0.015)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let shieldRim = CGGradient(
        colorsSpace: cs,
        colors: [
            color(1.0, 1.0, 1.0, 0.92),
            color(0.62, 0.86, 1.0, 0.36),
            color(0.34, 0.84, 1.0, 0.70)
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    )!
    ctx.drawLinearGradient(shieldRim, start: CGPoint(x: 0.34, y: 0.83), end: CGPoint(x: 0.66, y: 0.19), options: allGradOpts)
    ctx.restoreGState()

    // 6. Outer Squircle Specular Rim
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setLineWidth(compact ? 0.022 : 0.012)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let tileRim = CGGradient(
        colorsSpace: cs,
        colors: [
            color(0.90, 0.96, 1.0, 0.56),
            color(0.40, 0.64, 0.96, 0.18),
            color(0.24, 0.60, 0.96, 0.34)
        ] as CFArray,
        locations: [0.0, 0.54, 1.0]
    )!
    ctx.drawLinearGradient(tileRim, start: CGPoint(x: 0.25, y: tileRect.maxY), end: CGPoint(x: 0.75, y: tileRect.minY), options: allGradOpts)
    ctx.restoreGState()

    ctx.restoreGState() // end squircle clip

    return NSBitmapImageRep(cgImage: ctx.makeImage()!)
}

func encodeLength(_ value: Int) -> Data {
    var length = UInt32(value).bigEndian
    return withUnsafeBytes(of: &length) { Data($0) }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let icnsPath = args.first else {
    fputs("Usage: make-icon.swift <out.icns> [--png-dir <dir>] [--preview <file.png>]\n", stderr)
    exit(2)
}

let out = URL(fileURLWithPath: icnsPath)
let slots: [String: String] = [
    "16:1": "icp4", "16:2": "ic11",
    "32:1": "icp5", "32:2": "ic12",
    "128:1": "ic07", "128:2": "ic13",
    "256:1": "ic08", "256:2": "ic14",
    "512:1": "ic09", "512:2": "ic10"
]

var files: [String: Data] = [:]
for unit in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let rep = drawRelayDeskIcon(pixels: unit * scale)
        files[slots["\(unit):\(scale)"]!] = rep.representation(using: .png, properties: [:])!
    }
}

var contents = Data()
for (slot, png) in files.sorted(by: { $0.key < $1.key }) {
    contents.append(Data(slot.utf8))
    contents.append(encodeLength(8 + png.count))
    contents.append(png)
}
var icon = Data("icns".utf8)
icon.append(encodeLength(8 + contents.count))
icon.append(contents)
try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
try icon.write(to: out)
guard let decoded = NSImage(contentsOf: out), decoded.isValid else {
    throw NSError(domain: "RelayDeskIcon", code: 1)
}

if let idx = args.firstIndex(of: "--png-dir"), args.indices.contains(idx + 1) {
    let dir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for px in [16, 32, 48, 128] {
        let rep = drawRelayDeskIcon(pixels: px)
        let png = rep.representation(using: .png, properties: [:])!
        try png.write(to: dir.appendingPathComponent("icon-\(px).png"))
    }
}

if let idx = args.firstIndex(of: "--preview"), args.indices.contains(idx + 1) {
    let previewURL = URL(fileURLWithPath: args[idx + 1])
    let rep = drawRelayDeskIcon(pixels: 512)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: previewURL)
}
