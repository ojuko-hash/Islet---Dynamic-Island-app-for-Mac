import AppKit
import SwiftUI
import CoreImage

/// Light taps from the Force Touch trackpad, if turned on in Settings. macOS plays them only while
/// a finger is on the trackpad.
enum Haptics {
    static func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard AppSettings.shared.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}

extension NSImage {
    /// Average colour of the image, pushed bright & saturated enough to read on black.
    ///
    /// Draws the image into an 8×8 sRGB bitmap and averages those 64 pixels. This avoids
    /// `tiffRepresentation`, which for an app icon encodes every size up to 1024 px and took
    /// ~100 ms on the main thread each time the track changed.
    var vibrantAverageColor: NSColor? {
        var rect = NSRect(x: 0, y: 0, width: 32, height: 32)
        guard let cg = cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = 8, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var r = 0.0, g = 0.0, b = 0.0, a = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            r += Double(px[i]); g += Double(px[i + 1]); b += Double(px[i + 2]); a += Double(px[i + 3])
        }
        guard a > 0 else { return nil }
        // Premultiplied: dividing by total alpha gives the colour of the visible pixels.
        let base = NSColor(srgbRed: r / a, green: g / a, blue: b / a, alpha: 1)
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        if sat < 0.12 { return NSColor(white: 0.92, alpha: 1) }
        return NSColor(hue: hue, saturation: min(1, sat * 1.25), brightness: max(bri, 0.82), alpha: 1)
    }
}

extension TimeInterval {
    /// 3:07 or 1:02:45
    var clockString: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let t = Int(self.rounded(.down))
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// Small press-scale button style used across the island.
struct IslandButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var filled = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .background(Circle().fill(Color.white.opacity(filled ? 0.16 : (configuration.isPressed ? 0.12 : 0))))
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
            .contentShape(Circle())
    }
}

struct PillButtonStyle: ButtonStyle {
    var tint: Color = .white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.3 : 0.16)))
            .foregroundStyle(tint)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .contentShape(Capsule())
    }
}
