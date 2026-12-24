import SwiftUI
import Combine

enum NotchState { case collapsed, expanded }

enum NotchTab: String, CaseIterable, Identifiable {
    case home, shelf, clipboard, timer, mirror, scores
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .shelf: "tray.full.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .timer: "timer"
        case .mirror: "camera.fill"
        case .scores: "sportscourt.fill"
        }
    }
    var title: String {
        switch self {
        case .home: "Home"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .timer: "Timer"
        case .mirror: "Mirror"
        case .scores: "Scores"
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
    case capture(camera: Bool, mic: Bool)
    case brightness(level: Float)
    case airDrop(AirDropService.Event)
    case score(Game, ScoresService.Moment)

    var sideWidth: CGFloat {
        switch self {
        case .volume, .brightness: 64
        case .airDrop(.received): 92
        case .airDrop: 70
        case .bluetooth, .downloadDone: 92
        case .shelf: 44
        case .pomodoro: 80
        case .capture: 54
        case .score: 100
        default: 48
        }
    }
}

struct NotchLayout: Equatable {
    enum Mode: Equatable { case idle, expanded, media, timer, meeting, download, score(League), hud(HUDKind) }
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

    /// Sub-point correction that lines the island up with a notch centred on a half point.
    @Published var centerNudge: CGFloat = 0

    /// How far inside the hardware notch the resting island waits.
    static let tuck: CGFloat = 4

    static let expandedWidth: CGFloat = 532
    /// Each tab is only as tall as it needs to be.
    static func expandedHeight(for tab: NotchTab) -> CGFloat {
        switch tab {
        case .home: 132
        case .shelf: 108
        case .clipboard: 112
        case .timer: 114
        case .mirror: 124
        case .scores: 108
        }
    }

    /// The resting size: this display's notch, plus the fine-tuning from Settings. Beside a hardware
    /// notch it never gets smaller than the notch itself.
    var restingSize: CGSize {
        Self.restingSize(notch: notchSize, physical: hasPhysicalNotch,
                         dw: settings.islandWidthOffset, dh: settings.islandHeightOffset)
    }
    static func restingSize(notch: CGSize, physical: Bool, dw: Double, dh: Double) -> CGSize {
        let low: Double = physical ? 0 : -2
        return CGSize(width: notch.width + min(max(dw, low), 2), height: notch.height + min(max(dh, low), 2))
    }

    /// The last activity, kept on screen for `settings.lingerSeconds` after everything stops.
    @Published private(set) var lingering: NotchLayout.Mode?

    let settings: AppSettings
    let media: NowPlayingService
    let timer: TimerService
    private var hudWork: DispatchWorkItem?
    private var lingerWork: DispatchWorkItem?
    private var openedForGame = false
    private var lastLiveMode: NotchLayout.Mode = .idle
    private var bag = Set<AnyCancellable>()

    let calendar: CalendarService?
    let downloads: DownloadService?
    let scores: ScoresService?

    init(settings: AppSettings, media: NowPlayingService, timer: TimerService,
         calendar: CalendarService? = nil, downloads: DownloadService? = nil, scores: ScoresService? = nil) {
        self.settings = settings
        self.media = media
        self.timer = timer
        self.calendar = calendar
        self.downloads = downloads
        self.scores = scores
        scores?.$featured.map { $0?.id }.removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send(); self?.activityChangedSoon() }.store(in: &bag)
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
        if settings.scoresEnabled, settings.scoresBesideNotch, let game = scores?.featured { return .score(game.league) }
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
        case .idle, .expanded, .meeting, .download, .score: return false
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
        // The two share the right-hand slot (see NotchRootView), to stay clear of the menu bar icons.
        // Beside a hardware notch the pair needs 10 pt more, or the digits become too small to read.
        case .media: return notchSize.height + (hasPhysicalNotch && settings.timerEnabled && timer.isActive ? 20 : -2)
        case .timer, .meeting: return 58
        case .download: return 50
        case .score(let league): return league == .nba ? 56 : 46   // three digits, or one or two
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
            case .scores: settings.scoresEnabled
            }
        }
    }

    func layout() -> NotchLayout {
        let n = notchSize
        if state == .expanded {
            return NotchLayout(mode: .expanded,
                               size: CGSize(width: Self.expandedWidth, height: n.height + Self.expandedHeight(for: tab)),
                               topRadius: 10, bottomRadius: 24, side: 0, visible: true)
        }
        var mode = liveMode()
        if mode == .idle, let lingering, canLinger(lingering) { mode = lingering }
        let side = sideWidth(for: mode)
        let rest = restingSize
        let boost: CGFloat = hovering ? 1 : 0
        var size = CGSize(width: rest.width + side * 2 + boost * 8, height: rest.height + boost * 3)
        // At rest beside a hardware notch there are no flares: the island is exactly the notch.
        let flush = mode == .idle && hasPhysicalNotch && !hovering
        // macOS reports the notch with a little clearance, so the cut-out itself can be slightly
        // smaller. Wait just inside it, where nothing can show, unless Settings asks for more.
        if flush, rest == n { size = CGSize(width: n.width - 2 * Self.tuck, height: n.height - Self.tuck) }
        let visible = !(mode == .idle && !hasPhysicalNotch && settings.hideIdleNotch && !hovering && !dropTargeted)
        return NotchLayout(mode: mode, size: size, topRadius: flush ? 0 : 5, bottomRadius: mode == .idle ? 10 : 12,
                           side: side, visible: visible)
    }

    func expand(to tab: NotchTab? = nil) {
        if let tab {
            self.tab = tab
        } else if state == .collapsed, case .score = liveMode() {
            self.tab = .scores
            openedForGame = true
        } else if openedForGame, self.tab == .scores {
            self.tab = .home   // the game that brought up Scores is over
            openedForGame = false
        }
        if !availableTabs.contains(self.tab) { self.tab = .home }
        hudWork?.cancel()
        hud = nil
        clearLinger()   // opening the island "uses up" the last activity
        guard state != .expanded else { return }
        state = .expanded
        Haptics.play(.levelChange)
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
