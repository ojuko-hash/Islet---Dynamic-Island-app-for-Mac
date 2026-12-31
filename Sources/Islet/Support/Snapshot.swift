import SwiftUI
import EventKit

/// `Islet --snapshot <dir>` renders the main island states to PNGs (used for design checks).
@MainActor enum Snapshot {
    static func run(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let settings = AppSettings.shared
        let media = NowPlayingService(), timer = TimerService(), battery = BatteryService()
        let calendar = CalendarService(), shelf = ShelfStore(), clipboard = ClipboardService(), camera = CameraManager()
        let downloads = DownloadService(), weather = WeatherService(), scores = ScoresService()
        weather.preview(.init(temperature: 23.6, high: 27, low: 19, code: 2, isDay: true, place: "London", unit: "°C"))
        media.preview(title: "Midnight Drive", artist: "The Night Shift", playing: true)
        let store = EKEventStore()
        func event(_ title: String, dayOffset: Int, hour: Int, minutes: Int = 60) -> EKEvent {
            let e = EKEvent(eventStore: store)
            let day = Calendar.current.date(byAdding: .day, value: dayOffset, to: Calendar.current.startOfDay(for: .now))!
            e.title = title
            e.startDate = Calendar.current.date(byAdding: .hour, value: hour, to: day)!
            e.endDate = e.startDate.addingTimeInterval(Double(minutes) * 60)
            return e
        }
        func soon(_ title: String, inMinutes m: Double, zoom: Bool) -> EKEvent {
            let e = EKEvent(eventStore: store)
            e.title = title
            e.startDate = Date().addingTimeInterval(m * 60)
            e.endDate = e.startDate.addingTimeInterval(30 * 60)
            if zoom { e.notes = "Join Zoom Meeting https://us02web.zoom.us/j/8123456789" }
            return e
        }
        let regularEvents = [soon("Design review", inMinutes: 90, zoom: true), soon("1:1 with Sam", inMinutes: 150, zoom: false),
                             event("Standup", dayOffset: 1, hour: 9, minutes: 15), event("Dentist", dayOffset: 2, hour: 14)]
        calendar.preview(regularEvents)
        clipboard.copyPreview(["npm run dev", "https://example.com/some/long/link", "Meeting notes: ship v1 on Friday"])

        func shot(_ name: String, _ configure: (NotchViewModel) -> Void) {
            let vm = NotchViewModel(settings: settings, media: media, timer: timer, calendar: calendar, downloads: downloads, scores: scores)
            vm.notchSize = CGSize(width: 179, height: 32)
            vm.hasPhysicalNotch = true
            configure(vm)
            let view = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(white: 0.85), Color(white: 0.7)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(Color(white: 0.92)).frame(height: 32)
                NotchRootView(vm: vm)
            }
            .frame(width: 600, height: 230)
            .environmentObject(settings).environmentObject(media).environmentObject(timer)
            .environmentObject(battery).environmentObject(calendar).environmentObject(shelf)
            .environmentObject(clipboard).environmentObject(camera)
            .environmentObject(downloads).environmentObject(weather).environmentObject(scores)
            .environment(\.staticBars, true)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            }
        }
        shot("1-idle") { _ in }
        shot("2-media") { _ in }
        shot("2-media-h24") { $0.notchSize = CGSize(width: 179, height: 24) }
        shot("2-media-h37") { $0.notchSize = CGSize(width: 179, height: 37) }
        shot("3-volume") { $0.hud = .volume(level: 0.6, muted: false) }
        shot("4-charging") { $0.hud = .power(level: 82, pluggedIn: true) }
        shot("5-airpods") { $0.hud = .bluetooth(name: "AirPods Pro", connected: true, symbol: "airpodspro") }
        shot("5-camera") { $0.hud = .capture(camera: true, mic: true) }
        shot("5-bright-low") { $0.hud = .brightness(level: 0.15) }
        shot("5-bright-high") { $0.hud = .brightness(level: 1) }
        shot("5-lowbattery") { $0.hud = .lowBattery(level: 10) }
        shot("5-drop-sending") { $0.hud = .airDrop(.sending) }
        shot("5-drop-sent") { $0.hud = .airDrop(.sent) }
        shot("5-drop-received") { $0.hud = .airDrop(.received(name: "Holiday.jpg", count: 1)) }
        shot("5-drop-failed") { $0.hud = .airDrop(.failed) }
        shot("5-mic") { $0.hud = .capture(camera: false, mic: true) }
        shot("5-airpods-pill") { $0.hasPhysicalNotch = false; $0.hud = .bluetooth(name: "AirPods Pro", connected: true, symbol: "airpodspro") }
        shot("6-home") { $0.state = .expanded; $0.tab = .home }
        shot("7-shelf") { $0.state = .expanded; $0.tab = .shelf }
        shot("8-clipboard") { $0.state = .expanded; $0.tab = .clipboard }
        shot("9-timer") { $0.state = .expanded; $0.tab = .timer }
        timer.set(minutes: 25); timer.start()
        shot("a-media+timer") { _ in }
        shot("a-media+timer-h24") { $0.notchSize = CGSize(width: 179, height: 24) }
        shot("a-media+timer-h37") { $0.notchSize = CGSize(width: 179, height: 37) }
        shot("a-media+timer-notch") { $0.notchSize = CGSize(width: 179, height: 32); $0.hasPhysicalNotch = true }
        shot("b-home+timer") { $0.state = .expanded; $0.tab = .home }
        media.preview(title: "", artist: "", playing: false)
        shot("c-timer-only") { _ in }
        timer.reset()
        shot("0-idle-nomedia") { _ in }

        // New features
        shot("h-home-weather-join") { $0.state = .expanded; $0.tab = .home }
        calendar.preview(regularEvents + [soon("Product sync", inMinutes: 3, zoom: true)])
        calendar.updateMeetingAlert()
        shot("d-meeting") { $0.hasPhysicalNotch = false }
        shot("d-meeting-notch") { $0.hasPhysicalNotch = true }
        calendar.preview(regularEvents)
        calendar.updateMeetingAlert()
        downloads.preview(fraction: 0.42, name: "Islet-Design-Assets.zip")
        shot("e-download") { $0.hasPhysicalNotch = false }
        shot("e-download-notch") { _ in }
        downloads.preview(fraction: 0.42, name: "x"); downloads.stop()
        shot("j-hud-download") { $0.hud = .downloadDone(name: "report.pdf") }
        shot("i-hud-pomodoro") { $0.hud = .pomodoro(.shortBreak) }
        timer.setMode(.pomodoro); timer.start()
        shot("f-pomodoro") { _ in }
        shot("g-timer-pomodoro") { $0.state = .expanded; $0.tab = .timer }
        timer.pause(); timer.setMode(.timer)

        // Scores (made-up games)
        let nba = SelfTest.sampleGame(.nba, "PHX", "LAL", 101, 98, .live, "Q4 2:41"), pl = SelfTest.sampleGame(.premierLeague, "ARS", "CHE", 2, 1, .live, "67'")
        settings.scoresEnabled = true
        settings.starredTeams = [nba.home.id, pl.home.id]
        scores.preview([nba, pl, SelfTest.sampleGame(.nba, "BOS", "NY", 0, 0, .upcoming, ""), SelfTest.sampleGame(.premierLeague, "LIV", "MNC", 3, 1, .over, "FT")], featured: nba)
        shot("l-score-nba") { _ in }
        shot("l-score-alert-end") { var g = nba; g.status = "End Q3"; g.paused = true; $0.hud = .score(g, .pause) }
        shot("l-score-alert-final") { var g = nba; g.status = "Final OT"; $0.hud = .score(g, .final) }
        shot("m-scores-tab") { $0.state = .expanded; $0.tab = .scores }
        scores.preview([pl], featured: pl)
        shot("l-score-pl") { _ in }
        for (i, time) in ["8'", "45'+2'", "HT"].enumerated() {
            var g = pl; g.status = time; scores.preview([g], featured: g); shot("l-score-time-\(i)") { _ in }
        }
        for (i, time) in ["Q4 10:41", "End Q3", "Half"].enumerated() {
            var g = nba; g.status = time; scores.preview([g], featured: g); shot("l-score-time-nba-\(i)") { _ in }
        }
        scores.preview([pl], featured: pl)
        shot("l-score-goal-home") { $0.hud = .score(pl, .goal(home: true)) }
        shot("l-score-goal-away") { $0.hud = .score(pl, .goal(home: false)) }
        for (i, name) in ["Maddison", "Calvert-Lewin", "Fernandez-Pardo (OG)"].enumerated() {
            var g = pl; g.awayScore = 1; g.goals = [Goal(home: false, player: name)]
            shot("l-score-scorer-\(i)") { $0.hud = .score(g, .scorer(home: false)) }
        }
        shot("l-score-kickoff") { $0.hud = .score(pl, .start) }
        // The Settings window is AppKit-backed, so it needs a real (off-screen) window.
        scores.loadTeams()
        let host = NSHostingView(rootView: SettingsView(scores: scores).environmentObject(settings).frame(width: 480, height: 2300))
        let window = NSWindow(contentRect: NSRect(x: -5000, y: 0, width: 480, height: 2300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/n-settings.png"))
        }
        settings.scoresEnabled = false; settings.starredTeams = []

        // Event rows on their own (the calendar list scrolls, which the renderer can't draw).
        let rows = VStack(alignment: .leading, spacing: 5) {
            EventRow(event: soon("Design review", inMinutes: 90, zoom: true))
            EventRow(event: soon("1:1 with Sam", inMinutes: 150, zoom: false))
        }
        .padding(12).frame(width: 236).background(Color.black)
        .environment(\.colorScheme, .dark).foregroundStyle(.white)
        let r = ImageRenderer(content: rows); r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "\(dir)/k-event-rows.png"))
        }
    }
}
