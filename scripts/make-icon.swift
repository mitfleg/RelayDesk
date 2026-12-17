import AppKit
import CoreGraphics
import Foundation

// Keep the app, Companion, website and GitHub previews on the same artwork.
let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/RelayApp/Resources/RelayDesk.png")
guard let bitmap = NSBitmapImageRep(data: try Data(contentsOf: source)),
      let master = bitmap.cgImage, master.width == master.height, master.width >= 1024 else {
    fputs("Expected a square RelayDesk.png of at least 1024 pixels.\n", stderr)
    exit(1)
}

func drawRelayDeskIcon(pixels: Int, dock: Bool = false) -> NSBitmapImageRep {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // Only the Dock tile needs optical margins. Use whole pixels at small sizes.
    let inset = dock ? CGFloat((Double(pixels) * 0.08).rounded()) : 0
    let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
    context.interpolationQuality = .high
    context.draw(master, in: bounds.insetBy(dx: inset, dy: inset))
    return NSBitmapImageRep(cgImage: context.makeImage()!)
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
        let rep = drawRelayDeskIcon(pixels: unit * scale, dock: true)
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
    let rep = drawRelayDeskIcon(pixels: 256)
    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: previewURL)
}
