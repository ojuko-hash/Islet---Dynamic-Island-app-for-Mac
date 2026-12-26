import EventKit
import AppKit

/// `Islet --selftest-clipboard` exercises clipboard capture against a private pasteboard and a
/// temporary folder (never the user's real clipboard or Desktop) and prints PASS/FAIL lines.
enum SelfTest {
    static func sampleGame(_ league: League, _ home: String, _ away: String, _ h: Int, _ a: Int, _ state: Game.State, _ status: String,
                           start: Date = .now, paused: Bool = false) -> Game {
        func team(_ t: String, _ color: String) -> Team { Team(id: league.teamPrefix + t, abbreviation: t, name: t, logo: nil, color: color) }
        return Game(id: "\(home)-\(away)", league: league, start: start, state: state, completed: state == .over, paused: paused,
                    home: team(home, "e20520"), away: team(away, "144992"), homeScore: h, awayScore: a, status: status)
    }

    static func clipboard() -> Int32 {
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", "-", name); if !ok { failures += 1 } }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        let service = ClipboardService()
        let pb = NSPasteboard(name: NSPasteboard.Name("islet.selftest.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        let png = makePNG(width: 300, height: 200)

        pb.clearContents(); pb.setData(png, forType: .png)
        service.poll(pb); spin(0.8)
        let img = service.items.first
        check("copied image (e.g. ⌃⇧⌘4 screenshot) is captured", img?.imageURL != nil && img?.isScreenshot == false)
        check("image card has a thumbnail and its size (300×200)", img?.thumbnail != nil && img?.pixelSize == CGSize(width: 300, height: 200))

        pb.clearContents(); pb.setData(png, forType: .png)
        service.poll(pb); spin(0.5)
        check("same image copied twice is stored once", service.items.filter { $0.imageURL != nil }.count == 1)

        pb.clearContents(); pb.setString("hello from the self-test", forType: .string)
        service.poll(pb)
        check("text is still captured", service.items.first?.text == "hello from the self-test")

        let before = service.items.count
        pb.clearContents()
        pb.setString("file:///tmp/x.png", forType: .fileURL)
        pb.setData(png, forType: .tiff)
        service.poll(pb); spin(0.5)
        check("Finder file copy (file URL + icon image) is not added as an image", service.items.count == before)

        pb.clearContents()
        pb.setString("hunter2", forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        service.poll(pb)
        check("password-manager copies are ignored", !service.items.contains { $0.text == "hunter2" })

        // Screenshot folder watching, in a temporary folder.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("islet-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        service.startScreenshotWatcher(folder: folder)

        let plain = folder.appendingPathComponent("not a screenshot.png")
        try? png.write(to: plain)
        spin(1.0)
        check("ordinary image saved to the folder is ignored", !service.items.contains { $0.imageURL == plain })

        let shot = folder.appendingPathComponent("Screenshot test.png")
        try? png.write(to: shot)
        let flag = try! PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        _ = flag.withUnsafeBytes { setxattr(shot.path, "com.apple.metadata:kMDItemIsScreenCapture", $0.baseAddress, flag.count, 0, 0) }
        // Touch the folder so the watcher fires after the tag is set (macOS sets it before the final rename).
        let final = folder.appendingPathComponent("Screenshot 2026-11-26 at 10.00.00.png")
        try? FileManager.default.moveItem(at: shot, to: final)
        spin(1.2)
        let s = service.items.first
        check("new screenshot in the screenshot folder is added", s?.imageURL?.resolvingSymlinksInPath() == final.resolvingSymlinksInPath() && s?.isScreenshot == true)
        check("screenshot card shows its size", s?.pixelSize == CGSize(width: 300, height: 200))

        service.remove(s!)
        check("removing a screenshot from history keeps the file", FileManager.default.fileExists(atPath: final.path))
        let cached = service.items.first { $0.imageURL != nil }?.imageURL
        service.clear()
        check("clearing history deletes Islet's cached copies", cached.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false)

        print(failures == 0 ? "all passed" : "\(failures) failed")
        return failures == 0 ? 0 : 1
    }

    private static func makePNG(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPurple.setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }
}

extension SelfTest {
    /// `Islet --selftest-linger`: checks that the last activity stays on the island for the
    /// linger time, then goes idle.
    static func linger() -> Int32 {
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", "-", name); if !ok { failures += 1 } }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

        let settings = AppSettings.shared
        let saved = settings.lingerSeconds
        defer { settings.lingerSeconds = saved }
        settings.lingerSeconds = 1

        let media = NowPlayingService(), timer = TimerService()
        let vm = NotchViewModel(settings: settings, media: media, timer: timer)
        func mode() -> NotchLayout.Mode { vm.layout().mode }

        media.preview(title: "Song", artist: "Artist", playing: true); spin(0.1)
        check("playing music shows the music activity", mode() == .media)
        media.preview(title: "Song", artist: "Artist", playing: false); spin(0.1)
        check("after pausing, the music activity stays on screen", mode() == .media)
        spin(1.2)
        check("…then goes idle once the linger time passes", mode() == .idle)

        vm.showHUD(.volume(level: 0.4, muted: false), duration: 0.2); spin(0.4)
        check("a volume alert stays after its own timeout", mode() == .hud(.volume(level: 0.4, muted: false)))
        spin(1.0)
        check("…then goes idle", mode() == .idle)

        vm.showHUD(.power(level: 80, pluggedIn: true), duration: 0.1); spin(0.3)
        vm.expand(); vm.collapse()
        check("opening the island clears the lingering activity", mode() == .idle)

        media.preview(title: "Song", artist: "Artist", playing: true); spin(0.1)
        media.preview(title: "", artist: "", playing: false); spin(0.1)
        check("closing the player (no track left) doesn't linger", mode() == .idle)

        settings.lingerSeconds = 0
        media.preview(title: "Song", artist: "Artist", playing: true); spin(0.1)
        media.preview(title: "Song", artist: "Artist", playing: false); spin(0.1)
        check("with linger set to Off, pausing goes idle right away", mode() == .idle)

        settings.lingerSeconds = 1
        media.preview(title: "Song", artist: "Artist", playing: true); spin(0.1)
        media.preview(title: "Song", artist: "Artist", playing: false); spin(0.5)
        media.preview(title: "Song", artist: "Artist", playing: true); spin(0.8)
        check("resuming during the linger keeps the music activity live", mode() == .media)

        print(failures == 0 ? "all passed" : "\(failures) failed")
        return failures == 0 ? 0 : 1
    }
}


extension SelfTest {
    /// `Islet --selftest-features`: meeting alerts, Pomodoro, downloads and weather.
    static func features() -> Int32 {
        var failures = 0
        func check(_ name: String, _ ok: Bool) { print(ok ? "PASS" : "FAIL", "-", name); if !ok { failures += 1 } }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        let settings = AppSettings.shared

        // ── Meeting links
        print("— Meetings")
        check("Zoom link in notes", MeetingLinks.find(in: ["Join: https://us02web.zoom.us/j/8123456789?pwd=abc)."])?.absoluteString
              == "https://us02web.zoom.us/j/8123456789?pwd=abc")
        check("Google Meet link in location", MeetingLinks.find(in: ["https://meet.google.com/abc-defg-hij"]) != nil)
        check("Teams link", MeetingLinks.find(in: ["<https://teams.microsoft.com/l/meetup-join/19%3ameeting_x/0?context=1>"]) != nil)
        check("Webex link", MeetingLinks.find(in: ["https://acme.webex.com/meet/jane"]) != nil)
        check("ordinary links are not meetings", MeetingLinks.find(in: ["Agenda: https://docs.google.com/document/d/1"]) == nil)

        // ── Meeting alerts
        let savedLead = settings.meetingLeadMinutes, savedAlerts = settings.meetingAlerts
        defer { settings.meetingLeadMinutes = savedLead; settings.meetingAlerts = savedAlerts }
        settings.meetingAlerts = true
        settings.meetingLeadMinutes = 5
        let store = EKEventStore()
        let base = Date()
        func event(_ title: String, startsIn minutes: Double, allDay: Bool = false) -> EKEvent {
            let e = EKEvent(eventStore: store)
            e.title = title
            e.startDate = base.addingTimeInterval(minutes * 60)
            e.endDate = e.startDate.addingTimeInterval(30 * 60)
            e.isAllDay = allDay
            return e
        }
        let calendar = CalendarService()
        calendar.now = { base }
        func alert(_ events: [EKEvent]) -> String? { calendar.preview(events); calendar.updateMeetingAlert(); return calendar.meetingAlert?.title }
        check("meeting in 3 min (lead 5) shows", alert([event("Standup", startsIn: 3)]) == "Standup")
        check("meeting in 20 min doesn't show yet", alert([event("Later", startsIn: 20)]) == nil)
        check("meeting that started 3 min ago still shows", alert([event("Running", startsIn: -3)]) == "Running")
        check("meeting that started 10 min ago doesn't", alert([event("Old", startsIn: -10)]) == nil)
        check("all-day events never alert", alert([event("Holiday", startsIn: 2, allDay: true)]) == nil)
        check("the soonest meeting wins", alert([event("B", startsIn: 4), event("A", startsIn: 1)]) == "A")
        settings.meetingAlerts = false
        check("turning alerts off hides them", alert([event("Standup", startsIn: 3)]) == nil)
        settings.meetingAlerts = true

        let media = NowPlayingService(), downloads = DownloadService()
        let timer = TimerService()
        let vm = NotchViewModel(settings: settings, media: media, timer: timer, calendar: calendar, downloads: downloads)
        _ = alert([event("Standup", startsIn: 3)])
        media.preview(title: "Song", artist: "A", playing: true)
        check("a meeting alert takes the island over music", vm.layout().mode == .meeting)

        // ── Size & geometry
        print("— Size & geometry")
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let g = NotchGeometry.notch(frame: screen, safeTop: 32, left: CGRect(x: 0, y: 924, width: 645.5, height: 32),
                                    right: CGRect(x: 824.5, y: 924, width: 645.5, height: 32), menuBar: 33)
        check("the notch is the gap between the areas beside it (179 × 32)", g.size == CGSize(width: 179, height: 32) && g.midX == 735 && g.physical)
        let off = NotchGeometry.notch(frame: screen, safeTop: 32, left: CGRect(x: 0, y: 924, width: 646, height: 32),
                                      right: CGRect(x: 825, y: 924, width: 645, height: 32), menuBar: 38)
        check("a notch that isn't centred is followed (735.5)", off.midX == 735.5 && off.size.width == 179)
        let ext = NotchGeometry.notch(frame: screen, safeTop: 0, left: nil, right: nil, menuBar: 24)
        check("a display without a notch gets a menu-bar pill", !ext.physical && ext.size.height == 24 && ext.midX == 735)
        func rest(_ physical: Bool, _ w: Double, _ h: Double) -> CGSize {
            NotchViewModel.restingSize(notch: g.size, physical: physical, dw: w, dh: h)
        }
        check("with a notch: never smaller than the notch", rest(true, -2, -2) == g.size)
        check("with a notch: up to 2 pt bigger", rest(true, 9, 1) == CGSize(width: 181, height: 33))
        check("without a notch: 2 pt either way", rest(false, -2, -9) == CGSize(width: 177, height: 30))
        let savedSize = (settings.islandWidthOffset, settings.islandHeightOffset)
        settings.islandWidthOffset = 0; settings.islandHeightOffset = 0
        let still = NotchViewModel(settings: settings, media: NowPlayingService(), timer: TimerService())
        still.notchSize = g.size; still.hasPhysicalNotch = true
        func hidden() -> Bool {
            let l = still.layout()
            return l.size.width < g.size.width && l.size.height < g.size.height && l.topRadius == 0
        }
        check("at rest the island waits inside the notch, with no flares", hidden())
        still.expand(); still.collapse()
        check("after closing it is inside the notch again", hidden())
        settings.islandWidthOffset = 2
        check("the size sliders still make it bigger", still.layout().size.width == g.size.width + 2)
        settings.islandWidthOffset = savedSize.0; settings.islandHeightOffset = savedSize.1

        // ── Brightness & AirDrop
        print("— Brightness & AirDrop")
        check("a brightness key press is announced", BrightnessService.isDeliberate(level: 0.5625, at: 10, history: [(1, 0.5)]))
        let drift = (0..<20).map { (time: 10 + Double($0) * 0.1, level: Float(0.5 + Double($0) * 0.002)) }
        check("slow light-sensor drift isn't", !BrightnessService.isDeliberate(level: 0.54, at: 12, history: drift))
        let inbox = FileManager.default.temporaryDirectory.appendingPathComponent("islet-drop-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: inbox) }
        let drop = AirDropService()
        var dropped: [AirDropService.Event] = []
        drop.onEvent = { dropped.append($0) }
        drop.startWatching(folder: inbox); spin(0.3)
        func arrive(_ name: String, from agent: String) {
            let url = inbox.appendingPathComponent(name)
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
            let tag = Array("0083;00000000;\(agent);".utf8)
            setxattr(url.path, "com.apple.quarantine", tag, tag.count, 0, 0)
        }
        arrive("page.pdf", from: "Safari"); spin(1.0)
        check("a browser download isn't mistaken for AirDrop", dropped.isEmpty)
        arrive("a.jpg", from: "sharingd"); arrive("b.jpg", from: "sharingd"); spin(1.0)
        check("two files received together make one alert", dropped == [.received(name: "a.jpg", count: 2)])
        drop.stopWatching()

        // ── Full-screen video (window layouts measured from Brave on a notched MacBook Air)
        print("— Full-screen video")
        let display = CGRect(x: 0, y: 0, width: 1470, height: 956)
        typealias W = FullscreenVideo.Window
        func video(_ windows: [W], desktop: Bool = false, playing: Bool = true, hiddenFor: CGWindowID? = nil) -> FullscreenVideo.State {
            FullscreenVideo.state(windows: windows, onDesktop: desktop, screen: display, top: 32, current: hiddenFor,
                                  isBrowser: { $0 == 7 }, isPlaying: { _ in playing })
        }
        func full(_ id: CGWindowID, owner: pid_t = 7, x: CGFloat = 0) -> W { W(id: id, owner: owner, bounds: CGRect(x: x, y: 33, width: 1470, height: 923)) }
        let tabs = [W(id: 1, owner: 7, bounds: CGRect(x: 0, y: 33, width: 1470, height: 40)),
                    W(id: 2, owner: 7, bounds: CGRect(x: 0, y: 73, width: 1470, height: 41)),
                    W(id: 3, owner: 7, bounds: CGRect(x: 0, y: 33, width: 1470, height: 117)),
                    W(id: 4, owner: 7, bounds: CGRect(x: 0, y: 114, width: 1470, height: 842))]
        check("a full-screen browser video hides the island", video([full(4)]).video == 4)
        check("full-screen browsing with a video in the page doesn't", video(tabs) == .init(video: nil, browserFullscreen: true))
        check("a zoomed browser window on the desktop doesn't", video([full(4)], desktop: true) == .init(video: nil, browserFullscreen: false))
        check("a full-screen page with nothing playing doesn't", video([full(4)], playing: false).video == nil)
        check("pausing keeps it hidden", video([full(4)], playing: false, hiddenFor: 4).video == 4)
        check("leaving the video brings it back", video(tabs, hiddenFor: 4).video == nil)
        check("other full-screen apps are left alone", video([full(9, owner: 8)]) == .init(video: nil, browserFullscreen: false))
        check("a browser on another Space is ignored", video([full(4, x: 1534)]).video == nil)
        check("a half-finished swipe changes nothing", video([full(4, x: 20)], hiddenFor: 4) == .init(video: 4, browserFullscreen: true)
              && video([full(4, x: 20)]).video == nil)

        // ── Pomodoro
        print("— Pomodoro")
        let saved = (settings.pomodoroRounds, settings.pomodoroAutoStart)
        defer { settings.pomodoroRounds = saved.0; settings.pomodoroAutoStart = saved.1 }
        settings.pomodoroRounds = 3
        settings.pomodoroAutoStart = true
        let savedMode = UserDefaults.standard.string(forKey: "timerMode")
        defer { UserDefaults.standard.set(savedMode, forKey: "timerMode") }
        let pomo = TimerService()
        var announced: [TimerService.Phase] = []
        pomo.onPhaseChange = { announced.append($0) }
        pomo.setMode(.pomodoro)
        check("starts on Focus at the focus length", pomo.phase == .focus && pomo.total == settings.pomodoroFocus * 60)
        pomo.start(); pomo._finishPhaseForTesting()
        check("focus done → short break, 1 session counted, break auto-starts",
              pomo.phase == .shortBreak && pomo.completedFocus == 1 && pomo.isRunning)
        pomo._finishPhaseForTesting()
        check("break done → focus", pomo.phase == .focus)
        pomo._finishPhaseForTesting(); pomo._finishPhaseForTesting()   // focus #2, break
        pomo._finishPhaseForTesting()                                  // focus #3 → long break
        check("after 3 sessions → long break", pomo.phase == .longBreak && pomo.completedFocus == 3)
        pomo._finishPhaseForTesting()
        check("long break done → focus, cycle restarts", pomo.phase == .focus && pomo.completedFocus == 0)
        pomo.skip()
        check("skipping focus doesn't count a session", pomo.phase == .shortBreak && pomo.completedFocus == 0)
        check("every phase change was announced", announced == [.shortBreak, .focus, .shortBreak, .focus, .longBreak, .focus, .shortBreak])
        pomo.pause(); pomo.reset()
        check("reset at the start of a phase restarts the cycle", pomo.phase == .focus && pomo.completedFocus == 0)
        settings.pomodoroAutoStart = false
        pomo.start(); pomo._finishPhaseForTesting()
        check("with auto-start off, the break waits", pomo.phase == .shortBreak && !pomo.isRunning)
        pomo.set(minutes: 10)
        check("picking a timer preset switches back to the plain timer", pomo.mode == .timer && pomo.total == 600)

        // ── Downloads (temporary folder, fake browser download)
        print("— Downloads")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("islet-dl-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var finished: [String] = []
        downloads.onFinish = { finished.append($0.lastPathComponent) }
        downloads.start(folder: folder)
        spin(0.3)

        func fakeDownload(_ name: String) -> (Progress, URL) {
            let temp = folder.appendingPathComponent(name + ".crdownload")
            FileManager.default.createFile(atPath: temp.path, contents: Data("x".utf8))
            let p = Progress(totalUnitCount: 100)
            p.kind = .file
            p.fileOperationKind = .downloading
            p.fileURL = temp
            p.publish()
            return (p, temp)
        }
        let (p1, temp1) = fakeDownload("report.pdf")
        spin(0.8)
        check("a new download is picked up", downloads.items.first?.name == "report.pdf")
        p1.completedUnitCount = 42
        spin(0.5)
        check("progress is tracked (42%)", Int((downloads.items.first?.fraction ?? 0) * 100) == 42)
        check("a meeting alert still outranks the download", vm.liveMode() == .meeting)
        _ = alert([])   // no meeting
        check("…without a meeting, the island shows the download (over music)", vm.liveMode() == .download)
        p1.completedUnitCount = 100
        try? FileManager.default.moveItem(at: temp1, to: folder.appendingPathComponent("report.pdf"))
        p1.unpublish()
        spin(1.4)
        check("finishing announces the final file name", finished == ["report.pdf"])
        check("finished downloads leave the list", downloads.items.isEmpty)

        let (p2, temp2) = fakeDownload("movie.mov")
        spin(0.8)
        p2.completedUnitCount = 10
        try? FileManager.default.removeItem(at: temp2)
        p2.unpublish()
        spin(1.4)
        check("a cancelled download isn't announced", finished == ["report.pdf"])
        downloads.stop()

        // ── Weather
        print("— Weather")
        let fixture = #"{"current":{"temperature_2m":23.6,"weather_code":2,"is_day":1},"daily":{"temperature_2m_max":[27.2],"temperature_2m_min":[18.9]}}"#
        let w = WeatherService.parse(Data(fixture.utf8), place: "Testville", fahrenheit: false)
        check("forecast parses (24°, partly cloudy, H 27 L 19)",
              w?.temperatureText == "24°" && w?.summary == "Partly cloudy" && w?.rangeText == "H 27°  L 19°" && w?.symbol == "cloud.sun.fill")
        let url = WeatherService.forecastURL(latitude: 6.524379, longitude: 3.379206, fahrenheit: false).absoluteString
        check("coordinates are rounded to 2 decimals before sending", url.contains("latitude=6.52&") && url.contains("longitude=3.38&"))
        // Live request for a fixed public location (central London), not the user's.
        var live: WeatherService.Conditions?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: WeatherService.forecastURL(latitude: 51.51, longitude: -0.13, fahrenheit: false)) { data, _, _ in
            live = data.flatMap { WeatherService.parse($0, place: "London", fahrenheit: false) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 15)
        check("live Open-Meteo request works (London: \(live.map { "\($0.temperatureText) \($0.summary)" } ?? "no data"))", live != nil)

        // ── Album art
        print("— Album art")
        let player = NowPlayingService()
        func picture(_ color: NSColor) -> String {
            let img = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { r in color.setFill(); r.fill(); return true }
            return img.tiffRepresentation!.base64EncodedString()
        }
        func logo() -> String {   // Brave's stand-in, rebuilt from its thumbnail
            var px = [UInt8](); for i in 0..<64 { px += BrowserLogo.brave[(i * 3)..<(i * 3 + 3)] + [255] }
            let cg = CGImage(width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 32,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                             provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
            return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])!.base64EncodedString()
        }
        func song(_ title: String, _ art: String? = nil) {
            var d: [String: Any] = ["title": title, "album": "A", "bundle": "com.brave.Browser", "playing": true]
            d["art"] = art; player.receive(d)
        }
        song("One", picture(.systemBlue)); let blue = player.artwork
        check("a song's cover is shown", blue != nil && !player.artworkIsAppIcon)
        song("Two")
        check("the last cover stays while the next one loads", player.artwork === blue && !player.artworkIsAppIcon)
        song("Two", picture(.systemGreen)); let green = player.artwork; spin(NowPlayingService.coverGrace + 0.3)
        check("a cover that arrives late is kept", green !== blue && player.artwork === green && !player.artworkIsAppIcon)
        song("Two", logo())
        check("Brave's logo never replaces a cover", player.artwork === green && !player.artworkIsAppIcon)
        song("Three", logo()); spin(NowPlayingService.coverGrace + 0.3)
        check("with no cover at all, the player's icon is shown", player.artwork !== green && player.artworkIsAppIcon)

        // ── Open at login
        print("— Open at login")
        check("an update that drops the login item gets it back", LoginItem.step(wanted: true, isOn: false, sameBuild: false) == .register)
        check("removing it in System Settings is respected", LoginItem.step(wanted: true, isOn: false, sameBuild: true) == .forget)
        check("it's never added unasked", LoginItem.step(wanted: false, isOn: false, sameBuild: false) == .nothing)

        // ── Scores
        print("— Scores")
        func feed(_ state: String, _ name: String, _ clock: String, _ period: Int, _ h: String, _ a: String, done: Bool = false) -> Data {
            Data("""
            {"events":[{"id":"1","date":"2026-12-24T00:30Z","status":{"displayClock":"\(clock)","period":\(period),"type":{"name":"\(name)","state":"\(state)","completed":\(done),"description":"Postponed"}},
            "competitions":[{"competitors":[{"homeAway":"home","score":"\(h)","team":{"id":"1","abbreviation":"ATL","shortDisplayName":"Hawks","color":"c8102e","logo":"https://a.espncdn.com/i/teamlogos/nba/500/atl.png"}},
            {"homeAway":"away","score":"\(a)","team":{"id":"8","abbreviation":"DET","shortDisplayName":"Pistons","logo":"http://example.com/x.png"}}]}]},{"id":"broken"}]}
            """.utf8)
        }
        let g1 = ScoresService.parse(feed("in", "STATUS_IN_PROGRESS", "10:10", 2, "46", "41"), league: .nba)
        check("a live game parses, and a broken entry is skipped",
              g1?.count == 1 && g1?[0].status == "Q2 10:10" && g1?[0].homeScore == 46 && g1?[0].awayScore == 41 && g1?[0].home.id == "nba:1"
              && g1?[0].start.formatted(.iso8601) == "2026-12-24T00:30:00Z")
        let crest = ScoresService.smallLogo("https://a.espncdn.com/i/teamlogos/soccer/500/367.png")
        check("crests are the ones for dark backgrounds, with the normal one to fall back on", crest?.absoluteString.contains("/500-dark/367.png") == true
              && crest.flatMap(ScoresService.normalLogo)?.absoluteString.contains("/500/367.png") == true)
        check("logos only load from ESPN over https", g1?[0].home.logo?.host == "a.espncdn.com" && g1?[0].away.logo == nil)
        check("breaks and results read well",
              ScoresService.parse(feed("in", "STATUS_END_PERIOD", "0.0", 1, "1", "2"), league: .nba)?[0].status == "End Q1"
              && ScoresService.parse(feed("in", "STATUS_HALFTIME", "45'", 1, "1", "2"), league: .premierLeague)?[0].status == "HT"
              && ScoresService.parse(feed("post", "STATUS_FINAL", "0.0", 5, "1", "2", done: true), league: .nba)?[0].status == "Final OT"
              && ScoresService.parse(feed("post", "STATUS_POSTPONED", "0'", 0, "0", "0"), league: .premierLeague)?[0].status == "Postponed")
        check("nonsense isn't mistaken for scores", ScoresService.parse(Data("<html>".utf8), league: .nba) == nil)
        func pl(_ h: Int, _ a: Int, _ st: Game.State = .live, paused: Bool = false, start: Date = .now) -> Game {
            sampleGame(.premierLeague, "ARS", "CHE", h, a, st, "", start: start, paused: paused)
        }
        let hoops = sampleGame(.nba, "LAL", "BOS", 10, 8, .live, "Q1 5:00"), hoops2 = sampleGame(.nba, "LAL", "BOS", 13, 8, .live, "Q1 4:40")
        let moment = ScoresService.moment
        check("goals are announced for the right side", moment(pl(0, 0), pl(1, 0)) == .goal(home: true) && moment(pl(1, 0), pl(1, 1)) == .goal(home: false))
        check("a goal ruled out isn't", moment(pl(1, 0), pl(0, 0)) == nil)
        check("baskets aren't", moment(hoops, hoops2) == nil)
        check("kick-off, half-time and full time are", moment(pl(0, 0, .upcoming), pl(0, 0)) == .start
              && moment(pl(1, 0), pl(1, 0, paused: true)) == .pause && moment(pl(1, 0), pl(1, 0, .over)) == .final)
        func at(_ status: String, _ league: League = .premierLeague, _ state: Game.State = .live) -> Game { sampleGame(league, "ARS", "CHE", 0, 0, state, status) }
        check("the match time is short enough for the notch", at("67'").clock == ["67'"] && at("45'+2'").clock == ["45+2'"] && at("HT").clock == ["HT"]
              && at("Q2 10:10", .nba).clock == ["Q2", "10:10"] && at("Half", .nba).clock == ["Half"] && at("End Q1", .nba).clock == ["End", "Q1"])
        check("only live games have one", at("FT", .premierLeague, .over).clock.isEmpty && at("", .nba, .upcoming).clock.isEmpty)
        check("the island only grows for stoppage time", ScoreActivity.sideWidth(at("9'")) == ScoreActivity.sideWidth(at("89'"))
              && ScoreActivity.sideWidth(at("90'+4'")) > ScoreActivity.sideWidth(at("89'")))
        func scored(_ g: Game, _ goals: Goal...) -> Game { var g = g; g.goals = goals; return g }
        let saka = Goal(home: true, player: "Saka"), palmer = Goal(home: false, player: "Palmer", kind: .penalty)
        check("a goal knows its scorer", scored(pl(1, 1), saka, palmer).latestGoal(home: false)?.label == "Palmer (P)")
        check("an old scorer is never credited with a new goal", scored(pl(2, 0), saka).latestGoal(home: true) == nil)
        check("a name that comes late is announced once it's known", moment(scored(pl(2, 0), saka), scored(pl(2, 0), saka, saka)) == .scorer(home: true)
              && moment(scored(pl(2, 0), saka, saka), scored(pl(2, 0), saka, saka)) == nil)
        check("a goal with its name is announced as a goal", moment(pl(0, 0), scored(pl(1, 0), saka)) == .goal(home: true))
        check("surnames", ["J. Maddison", "D. Calvert-Lewin", "V. van Dijk", "Joelinton"].map(Goal.surname) == ["Maddison", "Calvert-Lewin", "van Dijk", "Joelinton"])
        let details = """
        {"events":[{"id":"1","date":"2026-12-26T12:30Z","status":{"displayClock":"30'","period":1,"type":{"name":"STATUS_FIRST_HALF","state":"in"}},
        "competitions":[{"competitors":[{"homeAway":"home","score":"2","team":{"id":"362","abbreviation":"AVL"}},{"homeAway":"away","score":"0","team":{"id":"357","abbreviation":"LEE"}}],
        "details":[{"scoringPlay":true,"team":{"id":"362"},"athletesInvolved":[{"shortName":"N. Jackson"}]},{"scoringPlay":false,"yellowCard":true,"team":{"id":"357"}},
        {"scoringPlay":true,"ownGoal":true,"team":{"id":"362"},"athletesInvolved":[{"shortName":"I. Gruev"}]}]}]}]}
        """
        check("scorers are read from the feed, own goals for the right side",
              ScoresService.parse(Data(details.utf8), league: .premierLeague)?.first?.goals.map(\.label) == ["Jackson", "Gruev (OG)"]
              && ScoresService.parse(Data(details.utf8), league: .premierLeague)?.first?.latestGoal(home: true)?.kind == .own)
        check("the island makes room for a long name, within reason", ScoreAlert.sideWidth(scored(pl(1, 0), saka), .goal(home: true)) == 100
              && (101...152).contains(ScoreAlert.sideWidth(scored(pl(1, 0), Goal(home: true, player: "Calvert-Lewin")), .goal(home: true))))
        var abandoned = pl(0, 0, .over); abandoned.completed = false
        check("an abandoned game isn't called final", moment(pl(0, 0), abandoned) == nil)
        let clock = Date(), mine = ["football:ARS"]
        func wait(_ g: [Game], _ stars: [String], open: Bool = false) -> TimeInterval? { ScoresService.delay(games: g, starred: stars, watching: open, now: clock) }
        check("a starred live game is checked every 15 s", wait([pl(0, 0)], mine) == 15)
        check("before kick-off it sleeps until then", wait([pl(0, 0, .upcoming, start: clock + 3600)], mine) == 3600)
        check("with no starred teams nothing is fetched", wait([pl(0, 0)], []) == nil)
        check("an unstarred live game is only followed while the tab is open", wait([pl(0, 0)], ["football:LIV"]) == 3 * 3600 && wait([pl(0, 0)], [], open: true) == 20)
        check("starred live games come first", ScoresService.ordered([pl(0, 0, .over), hoops, pl(1, 1)], starred: mine).map(\.state) == [.live, .live, .over]
              && ScoresService.ordered([hoops, pl(1, 1)], starred: mine).first?.league == .premierLeague)
        check("one star follows a club in every competition", sampleGame(.championsLeague, "ARS", "RMA", 0, 0, .live, "").involves(mine)
              && !sampleGame(.nba, "ARS", "RMA", 0, 0, .live, "").involves(mine))
        let days = [1_797_840_000.0, 1_798_876_800, 1_798_963_200].map(Date.init(timeIntervalSince1970:))   // Dec 21, Jan 2 and Jan 3, 08:00 UTC
        check("between match days the next one is loaded", ScoresService.matchDay(in: days, now: days[0] + 3 * 86400) == "20270102")
        check("late games still belong to the night they started", ScoresService.matchDay(in: days, now: days[1] + 23 * 3600) == "20270102"
              && ScoresService.matchDay(in: days, now: days[1] + 25 * 3600) == "20270103" && ScoresService.matchDay(in: [], now: clock) == nil)
        let two = ScoresService.following([hoops, pl(1, 1), sampleGame(.nba, "NY", "MIA", 1, 1, .live, "")], starred: ["football:ARS", "nba:BOS", "nba:LAL"])
        check("several starred games take turns, in starred order", two.map(\.id) == ["ARS-CHE", "LAL-BOS"]
              && ScoresService.next(after: "ARS-CHE", in: two)?.id == "LAL-BOS" && ScoresService.next(after: "LAL-BOS", in: two)?.id == "ARS-CHE")
        check("one game stays put, and none shows nothing", ScoresService.next(after: "ARS-CHE", in: [two[0]])?.id == "ARS-CHE"
              && ScoresService.next(after: "gone", in: two)?.id == "ARS-CHE" && ScoresService.next(after: nil, in: []) == nil)
        let st = AppSettings.shared, svc = ScoresService(), wasOn = st.scoresEnabled
        let gameVM = NotchViewModel(settings: st, media: NowPlayingService(), timer: TimerService(), scores: svc)
        gameVM.hasPhysicalNotch = true; gameVM.notchSize = CGSize(width: 179, height: 32)
        st.scoresEnabled = true; svc.preview([hoops], featured: hoops)
        check("a live game sits beside the notch", gameVM.layout().mode == .score(.nba))
        gameVM.expand()
        check("opening the island during a game doesn't jump to Scores", gameVM.tab == .home)
        gameVM.tab = .timer; gameVM.collapse(); gameVM.expand()
        check("it opens on the tab used last", gameVM.tab == .timer && gameVM.isExpanded)
        let wasStarred = st.starredTeams
        st.starredTeams = ["nba:LAL"]; svc.preview([hoops, pl(1, 1)], featured: hoops)
        check("the star filter lists only starred teams' games", svc.starredGames.map(\.id) == ["LAL-BOS"] && svc.ordered(nil).count == 2)
        st.starredTeams = wasStarred
        gameVM.collapse(); svc.preview([hoops], featured: hoops); st.scoresEnabled = false
        check("turning scores off clears the notch", gameVM.layout().mode == .idle)
        st.scoresEnabled = wasOn
        let cup = [1_800_380_700.0, 1_800_388_800, 1_800_475_200].map { sampleGame(.championsLeague, "INT", "LIV", 0, 0, .upcoming, "", start: Date(timeIntervalSince1970: $0)) }
        check("cup match days come from the fixtures", ScoresService.days(of: cup).map { ScoresService.matchDay(in: [$0], now: $0) } == ["20270119", "20270120"])
        check("fixtures are looked up across the new year", ScoresService.months(from: days[0]) == ["202612", "202701", "202702"])
        // The real thing, all four competitions at once.
        let before = (st.scoresNBA, st.scoresPremierLeague, st.scoresLaLiga, st.scoresChampionsLeague)
        (st.scoresNBA, st.scoresPremierLeague, st.scoresLaLiga, st.scoresChampionsLeague) = (true, true, true, true)
        let real = ScoresService()
        real.start(); real.watching = true
        let deadline = Date() + 20
        while real.games.count < 4, Date() < deadline { RunLoop.main.run(until: Date() + 0.2) }
        for league in League.allCases {
            let found = real.games[league] ?? []
            let soonest = found.map(\.start).min().map { $0.formatted(.iso8601.year().month().day()) } ?? "none"
            check("the live \(league.title) feed reads (\(found.count) games, from \(soonest))",
                  !found.isEmpty && found.contains { $0.state != .over || $0.start > Date() - 2 * 86400 })
        }
        real.stop()
        (st.scoresNBA, st.scoresPremierLeague, st.scoresLaLiga, st.scoresChampionsLeague) = before

        print(failures == 0 ? "all passed" : "\(failures) failed")
        return failures == 0 ? 0 : 1
    }
}
