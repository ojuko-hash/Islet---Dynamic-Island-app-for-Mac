import AppKit
import IOKit.pwr_mgt

/// Recognises a browser showing a video in full screen, from two public facts: how its windows are
/// laid out, and whether it is asking macOS to keep the display awake (browsers do while a video
/// plays). Neither needs a permission, and neither says what is being watched.
enum FullscreenVideo {
    struct Window: Equatable {
        var id: CGWindowID
        var owner: pid_t
        var bounds: CGRect
    }

    struct State: Equatable {
        /// The window showing the video, while the island should stay out of the way.
        var video: CGWindowID?
        /// A browser is full screen, so a video could start or stop filling it without any event.
        var browserFullscreen: Bool
    }

    /// - Parameters:
    ///   - windows: other apps' normal windows on screen, in CoreGraphics coordinates.
    ///   - onDesktop: a desktop (not a full-screen Space) is showing.
    ///   - screen: the display's frame; `top` is the height of the strip beside the notch.
    ///   - current: the window the island is already hidden for. It stays hidden for as long as that
    ///     window fills the screen, so pausing the video doesn't bring the island back.
    static func state(windows: [Window], onDesktop: Bool, screen: CGRect, top: CGFloat, current: CGWindowID?,
                      isBrowser: (pid_t) -> Bool, isPlaying: (pid_t) -> Bool) -> State {
        guard !onDesktop else { return State(video: nil, browserFullscreen: false) }
        let tall = windows.filter {
            $0.bounds.width >= screen.width - 1 && $0.bounds.maxX > screen.minX && $0.bounds.minX < screen.maxX
                && $0.bounds.maxY >= screen.maxY - 1 && $0.bounds.minY < screen.maxY && isBrowser($0.owner)
        }
        // Part-way through a swipe between Spaces: change nothing until it lands.
        if tall.contains(where: { abs($0.bounds.minX - screen.minX) > 1 }) { return State(video: current, browserFullscreen: true) }
        let wide = tall
        // While browsing, the page starts below the tabs. A video gets everything under the notch.
        let filling = wide.filter { $0.bounds.minY <= screen.minY + top + 2 }
        let video = filling.first { $0.id == current } ?? filling.first { isPlaying($0.owner) }
        return State(video: video?.id, browserFullscreen: !wide.isEmpty)
    }

    /// The same, for what is on `screen` right now.
    static func current(on screen: NSScreen, hiddenFor window: CGWindowID?) -> State {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            return State(video: nil, browserFullscreen: false)
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let frame = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                           width: screen.frame.width, height: screen.frame.height)
        var windows: [Window] = []
        var onDesktop = false
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            // Desktops have Finder's icon layer behind everything; full-screen Spaces don't.
            if layer == Int(CGWindowLevelForKey(.desktopIconWindow)), bounds.contains(frame.insetBy(dx: 2, dy: 2)),
               NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" { onDesktop = true }
            if layer == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 {
                windows.append(Window(id: id, owner: pid, bounds: bounds))
            }
        }
        var awake: Set<pid_t>?   // only looked up if a browser page fills the screen
        return state(windows: windows, onDesktop: onDesktop, screen: frame, top: screen.safeAreaInsets.top,
                     current: window, isBrowser: isBrowser) { pid in
            if awake == nil { awake = keepingDisplayAwake() }
            return awake!.contains(pid)
        }
    }

    // MARK: Browsers

    private static var known: [pid_t: Bool] = [:]
    static let browserIDs = ["com.apple.Safari", "com.brave.Browser", "com.google.Chrome", "org.mozilla", "com.microsoft.edgemac",
                             "company.thebrowser", "com.operasoftware", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
                             "com.kagi.kagimacOS", "app.zen-browser", "com.duckduckgo.macos.browser", "ai.perplexity.comet"]

    private static func isBrowser(_ pid: pid_t) -> Bool {
        if let answer = known[pid] { return answer }
        let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        let answer = browserIDs.contains { id.hasPrefix($0) }   // prefixes also cover beta versions and web apps
        if known.count > 200 { known = [:] }
        known[pid] = answer
        return answer
    }

    // MARK: Playing

    /// Apps asking macOS to keep the display awake. WebKit asks from a helper process, so its
    /// requests count for Safari.
    private static func keepingDisplayAwake() -> Set<pid_t> {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let all = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        var pids = Set<pid_t>()
        for (pid, assertions) in all {
            for a in assertions {
                guard let type = a[kIOPMAssertionTypeKey] as? String,
                      type == kIOPMAssertionTypeNoDisplaySleep || type == kIOPMAssertionTypePreventUserIdleDisplaySleep,
                      (a[kIOPMAssertionLevelKey] as? Int ?? 255) != 0 else { continue }
                pids.insert(pid.int32Value)
                if let behalf = a["AssertionOnBehalfOfPID"] as? NSNumber { pids.insert(behalf.int32Value) }
                if NSRunningApplication(processIdentifier: pid.int32Value)?.bundleIdentifier?.hasPrefix("com.apple.WebKit") == true {
                    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
                        .forEach { pids.insert($0.processIdentifier) }
                }
            }
        }
        return pids
    }
}
