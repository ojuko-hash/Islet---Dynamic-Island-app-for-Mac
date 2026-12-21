import SwiftUI
import Combine

enum NotchState { case collapsed, expanded }

enum NotchTab: String, CaseIterable, Identifiable {
    case home, shelf, clipboard, timer, mirror
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .shelf: "tray.full.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .timer: "timer"
        case .mirror: "camera.fill"
        }
    }
    var title: String {
        switch self {
        case .home: "Home"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .timer: "Timer"
        case .mirror: "Mirror"
        }
    }
}

/// Short-lived "live activity" shown around the collapsed notch.
enum HUDKind: Equatable {
    case volume(level: Float, muted: Bool)
    case power(level: Int, pluggedIn: Bool)
    case lowBattery(level: Int)
    case bluetooth(name: String, connected: Bool, symbol: String)
    case timerDone
    case shelf(count: Int)
    case downloadDone(name: String)
    case pomodoro(TimerService.Phase)

    var sideWidth: CGFloat {
        switch self {
        case .volume: 88
        case .bluetooth, .downloadDone: 110
        case .shelf: 74
        case .pomodoro: 92
        default: 66
        }
    }
}

struct NotchLayout: Equatable {
    enum Mode: Equatable { case idle, expanded, media, timer, meeting, download, hud(HUDKind) }
    var mode: Mode
    /// Size of the island body (without the top flares).
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var side: CGFloat
    var visible: Bool
}

final class NotchViewModel: ObservableObject {
    @Published var state: NotchState = .collapsed
    @Published var tab: NotchTab = .home
    @Published var hud: HUDKind?
    @Published var hovering = false
    @Published var dropTargeted = false
    @Published var pinned = false
    /// Drives the blur/fade when the island appears or steps aside (e.g. for full-screen apps).
    @Published var revealed = true
    @Published var notchSize = CGSize(width: 190, height: 32)
    @Published var hasPhysicalNotch = false

    static let expandedBody = CGSize(width: 640, height: 184)

    /// The last activity, kept on screen for `settings.lingerSeconds` after everything stops.
    @Published private(set) var lingering: NotchLayout.Mode?

    let settings: AppSettings
    let media: NowPlayingService
    let timer: TimerService
    private var hudWork: DispatchWorkItem?
    private var lingerWork: DispatchWorkItem?
    private var lastLiveMode: NotchLayout.Mode = .idle
    private var bag = Set<AnyCancellable>()

    let calendar: CalendarService?
    let downloads: DownloadService?

    init(settings: AppSettings, media: NowPlayingService, timer: TimerService,
         calendar: CalendarService? = nil, downloads: DownloadService? = nil) {
        self.settings = settings
        self.media = media
        self.timer = timer
        self.calendar = calendar
        self.downloads = downloads
        calendar?.$meetingAlert.map { $0?.calendarItemIdentifier }.removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
        downloads?.$items.map(\.isEmpty).removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
        // Re-publish service changes that affect the island's outline.
        // @Published emits *before* the new value is stored, so re-check on the next pass.
        media.$info.map { $0?.isPlaying ?? false }.removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
        timer.$isRunning.sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
        timer.$remaining.map { _ in timer.isActive }.removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
    }

    // MARK: - Activity & linger

    /// What the collapsed island would show right now, ignoring any linger.
    func liveMode() -> NotchLayout.Mode {
        if let hud { return .hud(hud) }
        if settings.meetingAlerts, calendar?.meetingAlert != nil { return .meeting }
        if settings.downloadsEnabled, downloads?.isActive == true { return .download }
        if settings.mediaEnabled, media.isPlaying { return .media }
        if settings.timerEnabled, timer.isActive { return .timer }
        return .idle
    }

    private func activityChangedSoon() {
        DispatchQueue.main.async { [weak self] in self?.activityChanged() }
    }

    /// When the island is about to go idle, keep showing the last activity for a while.
    func activityChanged() {
        let live = liveMode()
        if live == .idle {
            if lastLiveMode != .idle, settings.lingerSeconds > 0, canLinger(lastLiveMode) {
                lingering = lastLiveMode
                lingerWork?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.lingering = nil }
                lingerWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + settings.lingerSeconds, execute: work)
            }
        } else {
            lingerWork?.cancel(); lingerWork = nil
            lingering = nil
        }
        lastLiveMode = live
    }

    private func canLinger(_ mode: NotchLayout.Mode) -> Bool {
        switch mode {
        case .media: return settings.mediaEnabled && media.info != nil   // player still has a track
        case .timer: return settings.timerEnabled
        case .hud: return true
        case .idle, .expanded, .meeting, .download: return false
        }
    }

    private func clearLinger() {
        lingerWork?.cancel(); lingerWork = nil
        lingering = nil
        lastLiveMode = .idle
    }

    private func sideWidth(for mode: NotchLayout.Mode) -> CGFloat {
        switch mode {
        case .hud(let kind): return kind.sideWidth
        // Room for the countdown beside the waveform when a timer is on.
        // Same size with or without a timer: the two share the right-hand slot (see NotchRootView),
        // so the island never stretches into the menu bar icons.
        case .media: return notchSize.height + 10
        case .timer, .meeting, .download: return 66
        case .idle, .expanded: return 0
        }
    }

    var isExpanded: Bool { state == .expanded }

    var availableTabs: [NotchTab] {
        NotchTab.allCases.filter {
            switch $0 {
            case .home: true
            case .shelf: settings.shelfEnabled
            case .clipboard: settings.clipboardEnabled
            case .timer: settings.timerEnabled
            case .mirror: settings.mirrorEnabled
            }
        }
    }

    func layout() -> NotchLayout {
        let n = notchSize
        if state == .expanded {
            return NotchLayout(mode: .expanded,
                               size: CGSize(width: Self.expandedBody.width, height: n.height + Self.expandedBody.height),
                               topRadius: 14, bottomRadius: 32, side: 0, visible: true)
        }
        var mode = liveMode()
        if mode == .idle, let lingering, canLinger(lingering) { mode = lingering }
        let side = sideWidth(for: mode)
        let boost: CGFloat = hovering ? 1 : 0
        let size = CGSize(width: n.width + side * 2 + boost * 16, height: n.height + boost * 4)
        let visible = !(mode == .idle && !hasPhysicalNotch && settings.hideIdleNotch && !hovering && !dropTargeted)
        return NotchLayout(mode: mode, size: size, topRadius: 6, bottomRadius: mode == .idle ? 10 : 13,
                           side: side, visible: visible)
    }

    func expand(to tab: NotchTab? = nil) {
        if let tab { self.tab = tab }
        if !availableTabs.contains(self.tab) { self.tab = .home }
        hudWork?.cancel()
        hud = nil
        clearLinger()   // opening the island "uses up" the last activity
        guard state != .expanded else { return }
        state = .expanded
        if settings.haptics {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    func collapse() {
        guard state != .collapsed else { return }
        state = .collapsed
        dropTargeted = false
    }

    func showHUD(_ kind: HUDKind, duration: TimeInterval = 2.2) {
        guard state == .collapsed else { return }
        hud = kind
        activityChanged()
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.hud = nil
            self?.activityChanged()
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}
