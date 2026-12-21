import AppKit
import SwiftUI

/// Borderless, non-activating panel that floats above the menu bar on every Space.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true   // must come before `level`: it resets the level to .floating
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // Allow the panel to sit over the menu bar instead of being pushed below it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

enum NotchGeometry {
    /// Returns the size of the hardware notch, or a menu-bar-height pill on Macs without one.
    static func notch(for screen: NSScreen) -> (size: CGSize, physical: Bool) {
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            return (CGSize(width: width, height: screen.safeAreaInsets.top), true)
        }
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        let height = min(max(menuBar, 24), 37)
        return (CGSize(width: 186, height: height), false)
    }
}

/// Owns the panel, positions it, and turns mouse movement into hover / expand / collapse.
final class NotchController {
    private let vm: NotchViewModel
    private let settings = AppSettings.shared
    let panel: NotchPanel
    private var screen: NSScreen?
    private let panelSize = CGSize(width: 800, height: 320)

    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var safetyTimer: Timer?
    private var expandWork: DispatchWorkItem?
    private var collapseWork: DispatchWorkItem?
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount

    init(vm: NotchViewModel, rootView: AnyView) {
        self.vm = vm
        panel = NotchPanel(contentRect: NSRect(origin: .zero, size: panelSize))
        let host = NotchHostingView(rootView: rootView)
        host.sizingOptions = []
        panel.contentView = host
        panel.ignoresMouseEvents = true
        reposition()
        panel.orderFrontRegardless()
        installMonitors()

        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                self?.reposition()
            })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.updateFullscreenState()
                if self.shouldShow && self.panel.isVisible { self.panel.orderFrontRegardless() }
                // Full-screen transitions animate; look again once they settle.
                for delay in [0.15, 0.4, 0.8, 1.2] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.updateFullscreenState() }
                }
            })
        }
        fullscreenTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.updateFullscreenState()
        }
        updateFullscreenState()
    }

    deinit {
        monitors.forEach { NSEvent.removeMonitor($0) }
        safetyTimer?.invalidate()
        fullscreenTimer?.invalidate()
        swipeTimer?.invalidate()
    }

    // MARK: - Visibility

    /// Hidden from the menu bar item by the user.
    private var userHidden = false
    /// Hidden because a full-screen window covers the top of the screen (Macs without a notch).
    private var fullscreenHidden = false
    private var fullscreenTimer: Timer?
    private var shouldShow: Bool { !userHidden && !fullscreenHidden }

    var isVisible: Bool { !userHidden }

    func setVisible(_ visible: Bool) {
        userHidden = !visible
        applyVisibility()
    }

    private var hideWork: DispatchWorkItem?

    /// Shows or hides the panel. Appearing blurs/fades/scales the island in; hiding plays the
    /// reverse quickly and then removes the panel so it can't intercept clicks.
    private func applyVisibility() {
        if shouldShow {
            hideWork?.cancel(); hideWork = nil
            guard !panel.isVisible || !vm.revealed else { return }
            if !panel.isVisible {
                vm.revealed = false
                panel.orderFrontRegardless()
            }
            // Next run-loop pass, so SwiftUI draws the hidden state before animating in.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.shouldShow else { return }
                self.vm.revealed = true   // animation curves live in NotchRootView
            }
        } else if panel.isVisible, hideWork == nil {
            cancelTimers()
            vm.collapse()
            vm.hovering = false
            panel.ignoresMouseEvents = true
            vm.revealed = false
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hideWork = nil
                if !self.shouldShow { self.panel.orderOut(nil) }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
        }
    }

    /// While a full-screen app is sliding (a Space swipe), check ~60×/s so the island appears
    /// or steps aside within a frame of its spot changing. Stops as soon as things settle.
    private var swipeTimer: Timer?

    /// On Macs without a notch the island is drawn over the menu bar, which full-screen apps
    /// use for their own content (browser tabs, toolbars). Step aside while one is showing.
    /// On notched Macs full-screen content sits below the notch, so nothing is covered.
    private func updateFullscreenState() {
        let state = currentFullscreenState()
        if state.coversIsland != fullscreenHidden {
            fullscreenHidden = state.coversIsland
            applyVisibility()
        }
        updateSwipeChecks(moving: state.moving)
    }

    private func updateSwipeChecks(moving: Bool) {
        if moving, swipeTimer == nil {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.updateFullscreenState() }
            RunLoop.main.add(t, forMode: .common)
            swipeTimer = t
        } else if !moving, let t = swipeTimer {
            t.invalidate()
            swipeTimer = nil
        }
    }

    private func currentFullscreenState() -> FullscreenState {
        guard let screen, !vm.hasPhysicalNotch else { return FullscreenState(coversIsland: false, moving: false) }
        // The island's spot in the menu bar (its widest collapsed size), plus a little margin.
        let l = vm.layout()
        let width = vm.isExpanded ? l.size.width + l.topRadius * 2 : max(l.size.width + l.topRadius * 2, vm.notchSize.width + 2 * 110)
        let span = (screen.frame.midX - width / 2 - 12)...(screen.frame.midX + width / 2 + 12)
        return Self.fullscreenState(on: screen, islandSpan: span)
    }

    /// Looks at other apps' normal-level windows. Window bounds don't need Screen Recording permission.
    static func fullscreenState(on screen: NSScreen, islandSpan: ClosedRange<CGFloat>) -> FullscreenState {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else {
            return FullscreenState(coversIsland: false, moving: false)
        }
        // CoreGraphics uses a top-left origin anchored to the primary display.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let target = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height)
        let me = ProcessInfo.processInfo.processIdentifier
        var list: [(owner: pid_t, bounds: CGRect)] = []
        for w in windows {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            list.append((pid, bounds))
        }
        return fullscreenState(in: list, target: target, islandSpan: islandSpan)
    }

    // BEGIN fullscreenDetected
    struct FullscreenState: Equatable {
        /// A full-screen app is over the island's spot in the menu bar → hide.
        var coversIsland: Bool
        /// A full-screen app is mid-swipe (offset sideways) → check very often until it settles.
        var moving: Bool
    }

    /// Pure detection logic (unit-testable).
    ///
    /// - An app counts as full screen when its full-width windows fill the screen from the very
    ///   top edge (where the menu bar normally is) to the bottom. Windows are grouped per app and
    ///   horizontal position, because Chromium browsers (Brave, Chrome…) split full screen into a
    ///   tab-strip window, a toolbar window and the page.
    /// - During a Space swipe these windows slide sideways. The island hides only while one of
    ///   them overlaps the island's spot, so swiping back to the desktop shows it the moment the
    ///   desktop reaches the middle of the screen. Between two full-screen apps the gap between
    ///   them is far narrower than the island, so one of them always overlaps it — no flash.
    static func fullscreenState(in windows: [(owner: pid_t, bounds: CGRect)], target: CGRect,
                                islandSpan: ClosedRange<CGFloat>) -> FullscreenState {
        struct Group: Hashable { let owner: pid_t; let x: Int }
        var groups: [Group: [CGRect]] = [:]
        var widths: [Group: CGFloat] = [:]
        for (owner, bounds) in windows {
            // Full-width windows only, and at least partly on this screen.
            guard bounds.width >= target.width - 1,
                  bounds.maxX > target.minX, bounds.minX < target.maxX else { continue }
            let top = max(bounds.minY, target.minY), bottom = min(bounds.maxY, target.maxY)
            guard bottom - top >= 4 else { continue }   // ignore slivers and off-screen title strips
            let key = Group(owner: owner, x: Int(bounds.minX.rounded()))
            groups[key, default: []].append(CGRect(x: target.minX, y: top, width: target.width, height: bottom - top))
            widths[key] = max(widths[key] ?? 0, bounds.width)
        }
        var state = FullscreenState(coversIsland: false, moving: false)
        for (key, rects) in groups {
            // Walk down from the top edge through vertically touching/overlapping pieces.
            guard rects.contains(where: { $0.minY <= target.minY + 1 }) else { continue }
            var reached = target.minY
            for r in rects.sorted(by: { $0.minY < $1.minY }) {
                if r.minY > reached + 1 { break }
                reached = max(reached, r.maxY)
            }
            guard reached >= target.maxY - 1 else { continue }
            // This app is full screen. Where is it horizontally?
            let left = CGFloat(key.x), right = left + (widths[key] ?? target.width)
            if abs(left - target.minX) > 1 { state.moving = true }
            if left < islandSpan.upperBound && right > islandSpan.lowerBound { state.coversIsland = true }
        }
        return state
    }
    // END fullscreenDetected

    func reposition() {
        let target = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first
        guard let target else { return }
        screen = target
        let geo = NotchGeometry.notch(for: target)
        vm.notchSize = geo.size
        vm.hasPhysicalNotch = geo.physical
        let frame = NSRect(x: target.frame.midX - panelSize.width / 2,
                           y: target.frame.maxY - panelSize.height,
                           width: panelSize.width, height: panelSize.height)
        panel.setFrame(frame, display: true)
        if fullscreenTimer != nil { updateFullscreenState() }
    }

    // MARK: - Mouse handling

    private func installMonitors() {
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] e in
            self?.mouseUpdate(dragging: e.type == .leftMouseDragged)
        }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] e in
            self?.mouseUpdate(dragging: e.type == .leftMouseDragged); return e
        }) { monitors.append(l) }
        if let down = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.globalMouseDown()
        }) { monitors.append(down) }

        safetyTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.mouseUpdate(dragging: false)
        }
    }

    private func hitRect() -> NSRect {
        guard let s = screen else { return .zero }
        let l = vm.layout()
        let w = l.size.width + l.topRadius * 2
        let h = l.size.height
        let r = NSRect(x: s.frame.midX - w / 2, y: s.frame.maxY - h, width: w, height: h + 2)
        return vm.isExpanded ? r.insetBy(dx: -8, dy: -8) : r.insetBy(dx: -6, dy: -4)
    }

    private func globalMouseDown() {
        dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
        if vm.isExpanded, !vm.pinned, !hitRect().contains(NSEvent.mouseLocation) {
            cancelTimers()
            vm.collapse()
        }
    }

    private func mouseUpdate(dragging: Bool) {
        guard panel.isVisible else { return }
        let inside = hitRect().contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }

        if inside {
            collapseWork?.cancel(); collapseWork = nil
            if !vm.hovering { vm.hovering = true }
            guard vm.state == .collapsed, expandWork == nil else { return }

            if dragging {
                // Something is actually being dragged (files, text...) → open the shelf.
                let carryingContent = NSPasteboard(name: .drag).changeCount != dragCountAtMouseDown
                if carryingContent, settings.shelfEnabled { vm.expand(to: .shelf) }
            } else if settings.expandOnHover {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.expandWork = nil
                    if self.hitRect().contains(NSEvent.mouseLocation) { self.vm.expand() }
                }
                expandWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + settings.hoverDelay, execute: work)
            }
        } else {
            expandWork?.cancel(); expandWork = nil
            if vm.hovering { vm.hovering = false }
            guard vm.isExpanded, !vm.pinned, collapseWork == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.collapseWork = nil
                if !self.hitRect().contains(NSEvent.mouseLocation), !self.vm.pinned { self.vm.collapse() }
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    private func cancelTimers() {
        expandWork?.cancel(); expandWork = nil
        collapseWork?.cancel(); collapseWork = nil
    }
}
