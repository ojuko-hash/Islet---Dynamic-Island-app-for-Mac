// Renders the app icon (a black island on a gradient squircle) into an .iconset.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let squircle = NSBezierPath(roundedRect: body, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(colors: [NSColor(red: 0.36, green: 0.42, blue: 1, alpha: 1),
                        NSColor(red: 0.85, green: 0.35, blue: 0.95, alpha: 1)])!.draw(in: squircle, angle: -60)
    let iw = body.width * 0.62, ih = body.height * 0.2
    let island = NSRect(x: body.midX - iw / 2, y: body.maxY - ih - body.height * 0.2, width: iw, height: ih)
    NSColor.black.setFill()
    NSBezierPath(roundedRect: island, xRadius: ih / 2, yRadius: ih / 2).fill()
    let dot = ih * 0.36
    NSColor(red: 0.3, green: 0.95, blue: 0.5, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: island.maxX - ih * 0.5 - dot / 2, y: island.midY - dot / 2, width: dot, height: dot)).fill()
    for i in 0..<4 {
        let bw = ih * 0.12, bh = ih * [0.35, 0.6, 0.45, 0.3][i]
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: island.minX + ih * 0.4 + CGFloat(i) * bw * 1.8, y: island.midY - bh / 2, width: bw, height: bh),
                     xRadius: bw / 2, yRadius: bw / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(base)x\(base)@2x.png"))
}
