import AppKit

/// Built-in display brightness.
///
/// macOS has no public API for this, so it uses the private DisplayServices framework, loaded at run
/// time: if a macOS update removes it, the alert simply stops appearing. It is event-driven, so it
/// costs nothing while the brightness isn't changing.
final class BrightnessService {
    /// A person changed the brightness (0...1).
    var onChange: ((Float) -> Void)?

    private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeMutableRawPointer?, UnsafeRawPointer?,
                                                 UnsafeRawPointer?, UnsafeRawPointer?) -> Void
    private typealias Register = @convention(c) (UInt32, UnsafeMutableRawPointer?, Callback) -> Int32

    private static weak var current: BrightnessService?
    private var get: Get?
    private var display: CGDirectDisplayID = 0
    private var history: [(time: TimeInterval, level: Float)] = []

    func start() {
        guard get == nil,
              let lib = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let getSymbol = dlsym(lib, "DisplayServicesGetBrightness"),
              let registerSymbol = dlsym(lib, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return }
        var ids = [CGDirectDisplayID](repeating: 0, count: 8), count = UInt32(0)
        CGGetOnlineDisplayList(8, &ids, &count)
        guard let builtIn = ids.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return }
        display = builtIn
        get = unsafeBitCast(getSymbol, to: Get.self)
        Self.current = self
        if let level = read() { history = [(0, level)] }
        let register = unsafeBitCast(registerSymbol, to: Register.self)
        _ = register(builtIn, UnsafeMutableRawPointer(bitPattern: UInt(builtIn))) { _, _, _, _, _ in
            DispatchQueue.main.async { BrightnessService.current?.changed() }
        }
    }

    private func read() -> Float? {
        var level = Float(0)
        return get?(display, &level) == 0 ? level : nil
    }

    private func changed() {
        guard let level = read() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let deliberate = Self.isDeliberate(level: level, at: now, history: history)
        history = Array((history + [(now, level)]).suffix(24))
        if deliberate { onChange?(level) }
    }

    /// Keys and sliders jump; the light sensor drifts in tiny steps, which isn't worth an alert.
    static func isDeliberate(level: Float, at now: TimeInterval, history: [(time: TimeInterval, level: Float)]) -> Bool {
        // The level a quarter of a second ago is the last one recorded before then.
        guard let before = history.last(where: { $0.time <= now - 0.25 }) ?? history.first else { return false }
        return abs(level - before.level) >= 0.015
    }
}
