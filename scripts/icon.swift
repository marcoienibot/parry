import AppKit

let parrot = NSImageRep(contentsOf: URL(fileURLWithPath: "Resources/Parrot.svg"))!
let iconset = URL(fileURLWithPath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let bounds = NSRect(x: 0, y: 0, width: n, height: n)
        NSGradient(starting: NSColor(srgbRed: 0.79, green: 0.92, blue: 1, alpha: 1),
                   ending: NSColor(srgbRed: 0.97, green: 1, blue: 1, alpha: 1))!.draw(in: bounds, angle: 90)
        let inset = CGFloat(n) * 0.055
        parrot.draw(in: bounds.insetBy(dx: inset, dy: inset))
        NSGraphicsContext.current = nil
        let filename = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try image.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(filename))
    }
}
