import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
var files: [String: Data] = [:]
func encodeLength(_ value: Int) -> Data {
    var length = UInt32(value).bigEndian
    return withUnsafeBytes(of: &length) { Data($0) }
}
let slots: [String: String] = ["16:1": "icp4", "16:2": "ic11", "32:1": "icp5", "32:2": "ic12", "128:1": "ic07",
                               "128:2": "ic13", "256:1": "ic08", "256:2": "ic14", "512:1": "ic09", "512:2": "ic10"]
for unit in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = unit * scale, dim = CGFloat(pixels)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: dim, y: dim)
        let rect = CGRect(x: 0.087, y: 0.087, width: 0.826, height: 0.826)
        let shape = CGPath(roundedRect: rect, cornerWidth: 0.198, cornerHeight: 0.198, transform: nil)
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        let colors: [CGColor] = [
            CGColor(red: 0.20, green: 0.29, blue: 0.43, alpha: 1),
            CGColor(red: 0.09, green: 0.13, blue: 0.20, alpha: 1)
        ]
        let gradient = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0.27, y: 0.9), end: CGPoint(x: 0.75, y: 0.1), options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.setLineWidth(0.012)
        ctx.setStrokeColor(CGColor(red: 0.47, green: 0.59, blue: 0.78, alpha: 0.5)); ctx.strokePath()
        let ink = CGColor(red: 0.72, green: 0.83, blue: 1, alpha: 1)
        let line = CGMutablePath()
        line.move(to: CGPoint(x: 0.29, y: 0.37))
        line.addLine(to: CGPoint(x: 0.41, y: 0.37))
        line.addLine(to: CGPoint(x: 0.59, y: 0.63))
        line.addLine(to: CGPoint(x: 0.71, y: 0.63))
        ctx.addPath(line); ctx.setStrokeColor(ink); ctx.setLineWidth(0.042); ctx.setLineJoin(.round); ctx.strokePath()
        ctx.setFillColor(ink)
        for (x,y): (CGFloat, CGFloat) in [(0.29, 0.37), (0.71, 0.63)] {
            ctx.fillEllipse(in: CGRect(x: x - 0.065, y: y - 0.065, width: 0.13, height: 0.13))
        }
        let image = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        files[slots["\(unit):\(scale)"]!] = image.representation(using: .png, properties: [:])!
    }
}
var contents = Data()
for (slot, png) in files.sorted(by: { $0.key < $1.key }) {
    contents.append(Data(slot.utf8)); contents.append(encodeLength(8 + png.count)); contents.append(png)
}
var icon = Data("icns".utf8)
icon.append(encodeLength(8 + contents.count)); icon.append(contents)
try icon.write(to: out)
guard let decoded = NSImage(contentsOf: out), decoded.isValid else {
    throw NSError(domain: "RelayDeskIcon", code: 1)
}
