import SwiftUI
import AppKit
import EventKit
import AVFoundation
import UniformTypeIdentifiers
import ImageIO

// MARK: - Calendar

final class CalendarService: ObservableObject {
    /// Bumped whenever the calendar database changes so views re-query.
    @Published private(set) var revision = 0
    @Published private(set) var status = EKEventStore.authorizationStatus(for: .event)
    private var previewEvents: [EKEvent]?
    private let store = EKEventStore()
    private var started = false

    /// The meeting to show as a live activity: starts within the lead time, or began < 5 min ago.
    @Published private(set) var meetingAlert: EKEvent?
    private var meetingTimer: Timer?
    /// Injectable clock for the self-test.
    var now: () -> Date = Date.init

    var authorized: Bool { previewEvents != nil || status == .fullAccess }

    func start() {
        guard !started else { reload(); return }
        started = true
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
        reload()
    }

    func requestAccess() {
        NSApp.activate(ignoringOtherApps: true)
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.status = EKEventStore.authorizationStatus(for: .event)
                self?.reload()
            }
        }
    }

    func reload() {
        status = EKEventStore.authorizationStatus(for: .event)
        revision += 1
        updateMeetingAlert()
    }

    func updateMeetingAlert() {
        let settings = AppSettings.shared
        guard settings.meetingAlerts, authorized else {
            meetingTimer?.invalidate(); meetingTimer = nil
            if meetingAlert != nil { meetingAlert = nil }
            return
        }
        let now = now()
        let lead = settings.meetingLeadMinutes * 60
        let candidates = events(from: now.addingTimeInterval(-5 * 60), to: now.addingTimeInterval(lead + 60))
        let next = candidates.first { e in
            !e.isAllDay && !e.isDeclinedByMe && e.status != .canceled
                && e.startDate.timeIntervalSince(now) <= lead              // close enough to start
                && now.timeIntervalSince(e.startDate) <= 5 * 60            // not more than 5 min in
                && e.endDate > now
        }
        if next?.calendarItemIdentifier != meetingAlert?.calendarItemIdentifier
            || next?.startDate != meetingAlert?.startDate {
            meetingAlert = next
        }
        scheduleMeetingCheck(now: now, lead: lead)
    }

    /// Sleeps until the next moment the alert could change (a meeting's lead time begins, or its
    /// first five minutes pass) instead of checking every few seconds. Calendar edits, setting
    /// changes and waking from sleep call `updateMeetingAlert` themselves.
    private func scheduleMeetingCheck(now: Date, lead: TimeInterval) {
        meetingTimer?.invalidate(); meetingTimer = nil
        guard previewEvents == nil else { return }
        let horizon: TimeInterval = 12 * 3600
        let moments = events(from: now.addingTimeInterval(-5 * 60), to: now.addingTimeInterval(horizon))
            .filter { !$0.isAllDay }
            .flatMap { [$0.startDate.addingTimeInterval(-lead), $0.startDate.addingTimeInterval(5 * 60), $0.endDate!] }
            .filter { $0 > now }
        let wait = min(horizon, (moments.min() ?? .distantFuture).timeIntervalSince(now))
        let t = Timer(timeInterval: wait + 0.5, repeats: false) { [weak self] _ in self?.updateMeetingAlert() }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        meetingTimer = t
    }

    /// Events between two dates, sorted by start time.
    private func events(from start: Date, to end: Date) -> [EKEvent] {
        if let previewEvents {
            return previewEvents.filter { $0.startDate < end && $0.endDate > start }.sorted { $0.startDate < $1.startDate }
        }
        guard authorized else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
    }

    /// Events on a given day. For today, events that already ended are left out.
    func events(on day: Date) -> [EKEvent] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return [] }
        let list = events(from: start, to: end)
        return cal.isDateInToday(day) ? list.filter { $0.endDate > Date() } : list
    }

    /// Start-of-day dates in the week containing `day` that have at least one event.
    func busyDays(inWeekOf day: Date) -> Set<Date> {
        let cal = Calendar.current
        guard let week = cal.dateInterval(of: .weekOfYear, for: day) else { return [] }
        var days = Set<Date>()
        for event in events(from: week.start, to: week.end) {
            var d = max(cal.startOfDay(for: event.startDate), week.start)
            while d < min(event.endDate, week.end) {
                days.insert(d)
                guard let next = cal.date(byAdding: .day, value: 1, to: d) else { break }
                d = next
            }
        }
        return days
    }

    /// Snapshot rendering only.
    func preview(_ events: [EKEvent]) { previewEvents = events; revision += 1 }
}

// MARK: - Meeting links

extension EKEvent {
    /// Video-call link found in the event's URL, location or notes (Zoom, Meet, Teams, Webex…).
    var meetingURL: URL? { MeetingLinks.find(in: [url?.absoluteString, location, notes]) }

    var isDeclinedByMe: Bool {
        attendees?.first(where: { $0.isCurrentUser })?.participantStatus == .declined
    }
}

enum MeetingLinks {
    private static let regex = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"']*?(zoom\.us/(j|my|w|s)/|meet\.google\.com/[a-z]|teams\.microsoft\.com/l/meetup-join|teams\.live\.com/meet|\.webex\.com/|whereby\.com/|meet\.jit\.si/|chime\.aws/|app\.slack\.com/huddle|discord\.(gg|com)/)[^\s<>"']*"#,
        options: [.caseInsensitive])

    static func find(in texts: [String?]) -> URL? {
        for case let text? in texts {
            let range = NSRange(text.startIndex..., in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  let r = Range(match.range, in: text) else { continue }
            // Trim punctuation that often trails links pasted into notes.
            let link = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: ").,;>]"))
            if let url = URL(string: link) { return url }
        }
        return nil
    }
}

// MARK: - File shelf

final class ShelfStore: ObservableObject {
    @Published private(set) var items: [URL] = []
    private let key = "shelfItems"

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ urls: [URL]) {
        for u in urls where !items.contains(u) { items.append(u) }
        save()
    }

    func remove(_ url: URL) { items.removeAll { $0 == url }; save() }
    func clear() { items.removeAll(); save() }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }
    func reveal(_ urls: [URL]) { NSWorkspace.shared.activateFileViewerSelecting(urls) }

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    func share(_ urls: [URL], from view: NSView?) {
        guard let view else { return }
        NSApp.activate(ignoringOtherApps: true)
        NSSharingServicePicker(items: urls).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    private func save() { UserDefaults.standard.set(items.map(\.path), forKey: key) }
}

// MARK: - Clipboard history

struct ClipItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case text(String)
        /// `url` is the screenshot file, or a PNG Islet cached for an image copied to the clipboard.
        case image(url: URL, isScreenshot: Bool)
    }
    let id = UUID()
    let kind: Kind
    var thumbnail: NSImage?
    var pixelSize: CGSize = .zero

    static func == (a: ClipItem, b: ClipItem) -> Bool { a.id == b.id }

    var text: String? { if case .text(let s) = kind { return s } else { return nil } }
    var imageURL: URL? { if case .image(let url, _) = kind { return url } else { return nil } }
    var isScreenshot: Bool { if case .image(_, true) = kind { return true } else { return false } }
}

final class ClipboardService: ObservableObject {
    @Published private(set) var items: [ClipItem] = []
    private var lastCount = NSPasteboard.general.changeCount
    private var lastImageDigest: Int?
    private var timer: Timer?
    private let limit = 30
    private let imageLimit = 12
    private let workQueue = DispatchQueue(label: "islet.clipboard", qos: .utility)

    /// Copied images are cached here (temporary; cleared when removed from history).
    private let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("IsletClips", isDirectory: true)

    // Screenshot folder watching
    private var folderSource: DispatchSourceFileSystemObject?
    private var watchedFolder: URL?
    private var seenScreenshots = Set<URL>()
    private var scanWork: DispatchWorkItem?

    private var includeImages: Bool { AppSettings.shared.clipboardImages }

    func start() {
        guard timer == nil else { return }
        lastCount = NSPasteboard.general.changeCount
        resume()
        startScreenshotWatcher()
    }

    /// macOS has no "clipboard changed" event, so compare its change counter now and then. That is
    /// one integer; the generous tolerance lets macOS fold the check into other wake-ups. Switching
    /// apps and opening the island also check straight away (see AppDelegate).
    func resume() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func pause() { timer?.invalidate(); timer = nil }

    /// Look now, if clipboard history is on.
    func check() { if timer != nil { poll() } }

    func stop() {
        pause()
        folderSource?.cancel(); folderSource = nil
    }

    // MARK: Pasteboard

    private func poll() { poll(NSPasteboard.general) }

    /// Internal (not private) so the self-test can drive it with a private pasteboard.
    func poll(_ pb: NSPasteboard) {
        guard pb.changeCount != lastCount else { return }
        lastCount = pb.changeCount
        let types = pb.types ?? []
        // Respect password managers & apps that mark content as private.
        let privateTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"]
        if types.contains(where: { privateTypes.contains($0.rawValue) }) { return }

        if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.removeAll { $0.text == s }
            insert(ClipItem(kind: .text(s)))
            return
        }
        // Images with no text: screenshots copied with ⌃, "Copy Image" in browsers, etc.
        // Files copied in Finder also carry an icon image, so skip anything with file URLs.
        guard includeImages, !types.contains(.fileURL),
              let data = pb.data(forType: .png) ?? pb.data(forType: .tiff) else { return }
        let digest = data.count.hashValue ^ data.prefix(4096).hashValue ^ data.suffix(4096).hashValue
        guard digest != lastImageDigest else { return }
        lastImageDigest = digest
        workQueue.async { [weak self] in
            guard let self, let png = Self.pngData(from: data) else { return }
            try? FileManager.default.createDirectory(at: self.cacheDir, withIntermediateDirectories: true)
            let url = self.cacheDir.appendingPathComponent(UUID().uuidString + ".png")
            guard (try? png.write(to: url)) != nil else { return }
            let (thumb, size) = Self.thumbnail(for: url)
            DispatchQueue.main.async {
                self.insert(ClipItem(kind: .image(url: url, isScreenshot: false), thumbnail: thumb, pixelSize: size))
            }
        }
    }

    // MARK: Screenshots

    /// Where macOS saves screenshots: the "location" set in the Screenshot app, else Desktop.
    static var screenshotFolder: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !path.isEmpty {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url }
        }
        return home.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// `folder` is overridable for the self-test.
    func startScreenshotWatcher(folder: URL = ClipboardService.screenshotFolder) {
        guard folderSource == nil || watchedFolder != folder else { return }
        folderSource?.cancel()
        watchedFolder = folder
        // Remember what's already there so only new screenshots are added.
        seenScreenshots = Set(listFolder(folder))
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { [weak self] in self?.scheduleScan() }
        source.setCancelHandler { close(fd) }
        source.resume()
        folderSource = source
    }

    private func scheduleScan() {
        scanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanForScreenshots() }
        scanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func listFolder(_ folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    private func scanForScreenshots() {
        guard let folder = watchedFolder else { return }
        let current = listFolder(folder)
        let new = current.filter { !seenScreenshots.contains($0) }
        seenScreenshots.formUnion(new)
        for url in new { handleNewFile(url) }
    }

    /// Internal so the self-test can call it.
    func handleNewFile(_ url: URL, completion: (() -> Void)? = nil) {
        guard includeImages, Self.isScreenshot(url), !items.contains(where: { $0.imageURL == url }) else {
            completion?(); return
        }
        workQueue.async { [weak self] in
            let (thumb, size) = Self.thumbnail(for: url)
            DispatchQueue.main.async {
                guard let self, thumb != nil else { completion?(); return }
                self.insert(ClipItem(kind: .image(url: url, isScreenshot: true), thumbnail: thumb, pixelSize: size))
                completion?()
            }
        }
    }

    /// macOS tags screenshot files with this extended attribute (independent of file name/language).
    static func isScreenshot(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { return false }
        return getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }

    // MARK: Actions

    func copy(_ item: ClipItem) {
        let pb = NSPasteboard.general
        switch item.kind {
        case .text(let s):
            pb.clearContents()
            pb.setString(s, forType: .string)
        case .image(let url, _):
            guard let data = try? Data(contentsOf: url) else { return }
            pb.clearContents()
            if let png = Self.pngData(from: data) { pb.setData(png, forType: .png) }
            if let tiff = NSImage(data: data)?.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        }
        lastCount = pb.changeCount
        if let i = items.firstIndex(of: item) {
            let moved = items.remove(at: i)
            items.insert(moved, at: 0)
        }
    }

    func remove(_ item: ClipItem) {
        items.removeAll { $0 == item }
        deleteCache(of: item)
    }

    func clear() {
        let old = items
        items.removeAll()
        old.forEach(deleteCache)
    }

    func reveal(_ item: ClipItem) {
        if let url = item.imageURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    private func insert(_ item: ClipItem) {
        items.insert(item, at: 0)
        // Cap images separately — they're heavier than text.
        var imageCount = 0
        var keep: [ClipItem] = []
        for it in items {
            if it.imageURL != nil {
                imageCount += 1
                if imageCount > imageLimit { deleteCache(of: it); continue }
            }
            keep.append(it)
        }
        if keep.count > limit {
            keep[limit...].forEach(deleteCache)
            keep = Array(keep.prefix(limit))
        }
        items = keep
    }

    private func deleteCache(of item: ClipItem) {
        // Only delete files Islet created — never the user's screenshots.
        if let url = item.imageURL, url.deletingLastPathComponent().standardizedFileURL == cacheDir.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Image helpers

    static func pngData(from data: Data) -> Data? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    }

    /// Small, memory-cheap thumbnail via ImageIO, plus the full pixel size.
    static func thumbnail(for url: URL) -> (NSImage?, CGSize) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (nil, .zero) }
        var size = CGSize.zero
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            size = CGSize(width: props[kCGImagePropertyPixelWidth] as? Int ?? 0,
                          height: props[kCGImagePropertyPixelHeight] as? Int ?? 0)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 400,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return (nil, size) }
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2)), size)
    }

    /// Snapshot rendering only.
    func copyPreview(_ list: [String]) { items = list.map { ClipItem(kind: .text($0)) } }
}

// MARK: - Timer & Pomodoro

final class TimerService: ObservableObject {
    enum Mode: String { case timer, pomodoro }

    enum Phase: Equatable {
        case focus, shortBreak, longBreak
        var title: String {
            switch self {
            case .focus: "Focus"
            case .shortBreak: "Short break"
            case .longBreak: "Long break"
            }
        }
        var symbol: String { self == .focus ? "brain.head.profile" : "cup.and.saucer.fill" }
        var isBreak: Bool { self != .focus }
    }

    @Published private(set) var mode: Mode
    @Published private(set) var phase: Phase = .focus
    /// Focus sessions finished in the current cycle (resets after a long break).
    @Published private(set) var completedFocus = 0
    @Published private(set) var total: TimeInterval = 25 * 60
    @Published private(set) var remaining: TimeInterval = 25 * 60
    @Published private(set) var isRunning = false

    /// Plain timer reached zero.
    var onFinish: (() -> Void)?
    /// Pomodoro moved to a new phase (after one ended or was skipped).
    var onPhaseChange: ((Phase) -> Void)?

    private var endDate: Date?
    private var ticker: Timer?
    private var timerTotal: TimeInterval = 25 * 60   // remembered for when you switch back from Pomodoro
    private var settings: AppSettings { .shared }

    init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "timerMode") ?? "") ?? .timer
        if mode == .pomodoro { load(.focus) }
    }

    var progress: Double { total > 0 ? 1 - remaining / total : 0 }
    var isPaused: Bool { !isRunning && remaining < total && remaining > 0 }
    /// Running, or paused part-way through.
    var isActive: Bool { isRunning || isPaused }
    var rounds: Int { max(1, Int(settings.pomodoroRounds)) }

    /// Orange for the plain timer; tomato red while focusing, green on a break.
    var tint: Color {
        guard mode == .pomodoro else { return .orange }
        return phase.isBreak ? Color(red: 0.32, green: 0.86, blue: 0.56) : Color(red: 1, green: 0.4, blue: 0.33)
    }
    var symbol: String { mode == .pomodoro ? phase.symbol : "timer" }

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        pause()
        mode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: "timerMode")
        if newMode == .pomodoro {
            completedFocus = 0
            load(.focus)
        } else {
            total = timerTotal
            remaining = total
        }
    }

    func set(minutes: Double) {
        if mode == .pomodoro { setMode(.timer) }
        pause()
        total = minutes * 60
        timerTotal = total
        remaining = total
    }

    func adjust(by seconds: TimeInterval) {
        let newRemaining = max(60, remaining + seconds)
        total = max(total + seconds, newRemaining)
        remaining = newRemaining
        if mode == .timer { timerTotal = total }
        if isRunning { endDate = Date().addingTimeInterval(remaining) }
    }

    func start() {
        guard remaining > 0 else { return }
        endDate = Date().addingTimeInterval(remaining)
        isRunning = true
        ticker?.invalidate()
        // One tick per second, landing just after the displayed second changes.
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        let untilNext = remaining - (remaining.rounded(.up) - 1)
        t.fireDate = Date().addingTimeInterval(untilNext + 0.01)
        t.tolerance = 0.03
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    /// After sleep: show the right time at once (and finish, if it ran out meanwhile).
    func resync() { if isRunning { tick() } }

    func pause() {
        ticker?.invalidate(); ticker = nil
        if let endDate { remaining = max(0, endDate.timeIntervalSinceNow.rounded(.up)) }
        endDate = nil
        isRunning = false
    }

    func toggle() { isRunning ? pause() : start() }

    /// Plain timer: back to the full time. Pomodoro: first press restarts the current phase,
    /// a second press (when already at the start) resets the whole cycle.
    func reset() {
        pause()
        if mode == .pomodoro, remaining == total {
            completedFocus = 0
            load(.focus)
        } else {
            remaining = total
        }
    }

    /// Pomodoro: jump to the next phase. A skipped focus session doesn't count.
    func skip() {
        guard mode == .pomodoro else { return }
        advance(countFocus: false, autoStart: isRunning)
    }

    /// Pomodoro durations changed in Settings: apply them if nothing is under way.
    func settingsChanged() {
        if mode == .pomodoro, !isActive { load(phase) }
    }

    private func duration(of phase: Phase) -> TimeInterval {
        switch phase {
        case .focus: max(1, settings.pomodoroFocus) * 60
        case .shortBreak: max(1, settings.pomodoroShortBreak) * 60
        case .longBreak: max(1, settings.pomodoroLongBreak) * 60
        }
    }

    private func load(_ newPhase: Phase) {
        phase = newPhase
        total = duration(of: newPhase)
        remaining = total
    }

    private func advance(countFocus: Bool, autoStart: Bool) {
        pause()
        let next: Phase
        switch phase {
        case .focus:
            if countFocus { completedFocus += 1 }
            next = countFocus && completedFocus >= rounds ? .longBreak : .shortBreak
        case .shortBreak:
            next = .focus
        case .longBreak:
            completedFocus = 0
            next = .focus
        }
        load(next)
        onPhaseChange?(next)
        if autoStart { start() }
    }

    private func tick() {
        guard let endDate else { return }
        let left = max(0, endDate.timeIntervalSinceNow)
        let rounded = left.rounded(.up)
        if rounded != remaining { remaining = rounded }   // publish once a second, not every tick
        guard left <= 0 else { return }
        if mode == .pomodoro {
            advance(countFocus: phase == .focus, autoStart: settings.pomodoroAutoStart)
        } else {
            pause()
            remaining = total
            onFinish?()
        }
    }

    /// Self-test only: pretend the current phase just ran out.
    func _finishPhaseForTesting() {
        endDate = Date()
        isRunning = true
        tick()
    }
}

// MARK: - Camera (mirror)

final class CameraManager: ObservableObject {
    let session = AVCaptureSession()
    @Published private(set) var status = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var available = true
    /// Islet itself is using the camera (or only just stopped).
    private(set) var inUse = false
    private var configured = false
    private let queue = DispatchQueue(label: "islet.camera")

    func start() {
        status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized: run()
        case .notDetermined:
            NSApp.activate(ignoringOtherApps: true)
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.status = AVCaptureDevice.authorizationStatus(for: .video)
                    if granted { self?.run() }
                }
            }
        default: break
        }
    }

    func stop() {
        queue.async { [session] in if session.isRunning { session.stopRunning() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            self.queue.async { let on = self.session.isRunning; DispatchQueue.main.async { self.inUse = on } }
        }
    }

    private func run() {
        inUse = true
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                self.session.beginConfiguration()
                self.session.sessionPreset = .high
                if let device = AVCaptureDevice.default(for: .video),
                   let input = try? AVCaptureDeviceInput(device: device),
                   self.session.canAddInput(input) {
                    self.session.addInput(input)
                    self.configured = true
                } else {
                    DispatchQueue.main.async { self.available = false }
                }
                self.session.commitConfiguration()
            }
            if self.configured && !self.session.isRunning { self.session.startRunning() }
        }
    }
}
