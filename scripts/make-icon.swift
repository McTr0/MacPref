import AppKit
import Foundation

func word(_ value: UInt32) -> Data {
    var big = value.bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
}
var payload = Data()
for (tag, pixels) in [("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024)] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let transform = NSAffineTransform(); transform.scale(by: CGFloat(pixels) / 1024); transform.concat()
    let tile = NSBezierPath(roundedRect: NSRect(x: 80, y: 80, width: 864, height: 864), xRadius: 198, yRadius: 198)
    let slate = NSColor(red: 0.25, green: 0.33, blue: 0.42, alpha: 1)
    let ink = NSColor(red: 0.10, green: 0.15, blue: 0.21, alpha: 1)
    NSGradient(starting: slate, ending: ink)!.draw(in: tile, angle: -75)
    NSColor.white.withAlphaComponent(0.15).setStroke()
    tile.lineWidth = 4
    tile.stroke()

    for (index, center) in [NSPoint(x: 377, y: 680), NSPoint(x: 612, y: 512), NSPoint(x: 479, y: 344)].enumerated() {
        let accent = index == 1 ? NSColor(red: 0.63, green: 0.86, blue: 0.89, alpha: 1) : NSColor(white: 0.95, alpha: 1)
        let track = NSRect(x: 258, y: center.y - 15, width: 508, height: 30)
        NSColor.white.withAlphaComponent(0.29).setFill()
        NSBezierPath(roundedRect: track, xRadius: 15, yRadius: 15).fill()
        accent.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: center.x - track.minX, height: track.height), xRadius: 15, yRadius: 15).fill()

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.shadowBlurRadius = 17
        shadow.shadowOffset = NSSize(width: 0, height: -7)
        shadow.set()
        let handle = NSBezierPath(ovalIn: NSRect(x: center.x - 49, y: center.y - 49, width: 98, height: 98))
        accent.setFill()
        handle.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGraphicsContext.restoreGraphicsState()
    let png = bitmap.representation(using: .png, properties: [:])!
    payload.append(Data(tag.utf8)); payload.append(word(UInt32(png.count + 8))); payload.append(png)
}
var output = Data("icns".utf8); output.append(word(UInt32(payload.count + 8))); output.append(payload)
try output.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
