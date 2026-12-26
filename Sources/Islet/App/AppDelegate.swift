import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings.shared
    let media = NowPlayingService()
    let timer = TimerService()
    let battery = BatteryService()
    let volume = VolumeService()
    let bluetooth = BluetoothService()
    let capture = CaptureService()
    let brightness = BrightnessService()
    let calendar = CalendarService()
    let shelf = ShelfStore()
    let clipboard = ClipboardService()
    let camera = CameraManager()
    let downloads = DownloadService()
    let weather = WeatherService()
    let scores = ScoresService()

    private var vm: NotchViewModel!
    private var notch: NotchController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        vm = NotchViewModel(settings: settings, media: media, timer: timer, calendar: calendar, downloads: downloads, scores: scores)

        let root = NotchRootView(vm: vm)
            .environmentObject(settings)
            .environmentObject(media)
            .environmentObject(timer)
            .environmentObject(battery)
            .environmentObject(calendar)
            .environmentObject(shelf)
            .environmentObject(clipboard)
            .environmentObject(camera)
            .environmentObject(downloads)
            .environmentObject(weather)
            .environmentObject(scores)
        notch = NotchController(vm: vm, rootView: AnyView(root))

        wireLiveActivities()
        bindFeatureToggles()
        battery.start()
        volume.start()
        setupStatusItem()
        observeSleep()

        // For design checks: `Islet -debugAlerts YES` plays every alert, one after another.
        if UserDefaults.standard.bool(forKey: "debugAlerts") {
            let alerts: [HUDKind] = [
                .brightness(level: 0.3), .brightness(level: 0.65), .brightness(level: 1),
                .volume(level: 0.3, muted: false), .volume(level: 1, muted: false),
                .airDrop(.sending), .airDrop(.sent), .airDrop(.received(name: "Holiday.jpg", count: 1)),
                .power(level: 82, pluggedIn: true), .lowBattery(level: 10),
                .bluetooth(name: "AirPods Pro", connected: true, symbol: "airpodspro"),
                .downloadDone(name: "report.pdf"), .capture(camera: true, mic: true), .timerDone]
            for (i, alert) in alerts.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(i) * 1.6) { self.vm.showHUD(alert, duration: 1.7) }
            }
        }

        // For design checks: `Islet -debugScores YES` plays the score alerts with the next Premier League fixture.
        if UserDefaults.standard.bool(forKey: "debugScores") {
            scores.watching = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                // A game with real goals, if there is one, goal by goal.
                let list = self.scores.ordered(.premierLeague)
                guard var g = list.first(where: { !$0.goals.isEmpty }) ?? list.first else { return }
                let real = g.goals
                (g.homeScore, g.awayScore, g.goals, g.status) = (0, 0, [], "1'")
                var at = 0.0
                func show(_ game: Game, _ moment: ScoresService.Moment, _ seconds: Double) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + at) { self.vm.showHUD(.score(game, moment), duration: seconds - 0.1) }
                    at += seconds
                }
                show(g, .start, 3)
                for goal in real.isEmpty ? [Goal(home: true, player: ""), Goal(home: false, player: "")] : real {
                    if goal.home { g.homeScore += 1 } else { g.awayScore += 1 }
                    g.goals.append(goal)
                    show(g, .goal(home: goal.home), 6)
                }
                g.status = "FT"
                show(g, .final, 3)
                self.scores.watching = false
            }
        }

        // `Islet -debugGoal BHA-3` replays Brighton's third goal of the day.
        if let parts = UserDefaults.standard.string(forKey: "debugGoal")?.split(separator: "-"), parts.count == 2, let n = Int(parts[1]), n > 0 {
            scores.watching = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                self.scores.watching = false
                guard var g = self.scores.ordered(nil).first(where: { !$0.goals.isEmpty && [$0.home.abbreviation, $0.away.abbreviation].contains(String(parts[0])) }) else { return }
                let home = g.home.abbreviation == parts[0]
                let mine = g.goals.indices.filter { g.goals[$0].home == home }
                guard mine.count >= n else { return }
                g.goals = Array(g.goals[...mine[n - 1]])
                g.homeScore = g.goals.filter(\.home).count
                g.awayScore = g.goals.count - g.homeScore
                self.scores.onMoment?(g, .goal(home: home))
            }
        }

        // For design checks: `Islet -debugOpen timer` opens that tab and keeps it open.
        if let tab = UserDefaults.standard.string(forKey: "debugOpen").flatMap(NotchTab.init(rawValue:)) {
            vm.pinned = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.vm.expand(to: tab) }
        }

        if !UserDefaults.standard.bool(forKey: "didOnboard") {
            UserDefaults.standard.set(true, forKey: "didOnboard")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.vm.expand(to: .home) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        media.stop()
        camera.stop()
    }

    // MARK: Sleep & wake

    /// Nothing runs while the Mac or its display sleeps; everything is brought up to date on wake.
    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            center.publisher(for: name).sink { [weak self] _ in
                guard let self else { return }
                self.camera.stop()
                self.vm.collapse()
                self.clipboard.pause()
                self.scores.pause()
            }.store(in: &bag)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            center.publisher(for: name).debounce(for: .milliseconds(500), scheduler: RunLoop.main).sink { [weak self] _ in
                guard let self else { return }
                self.notch.reposition()
                self.battery.refresh()
                self.calendar.updateMeetingAlert()
                self.timer.resync()
                self.scores.resume()
                if self.settings.clipboardEnabled { self.clipboard.resume() }
                if self.settings.mediaEnabled { self.media.refresh() }
                if self.settings.weatherEnabled { self.weather.refresh() }
            }.store(in: &bag)
        }
        center.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in self?.clipboard.check() }.store(in: &bag)
    }

    // MARK: Wiring

    private func wireLiveActivities() {
        battery.onEvent = { [weak self] kind in
            guard let self, self.settings.batteryHUD else { return }
            self.vm.showHUD(kind, duration: 2.6)
        }
        volume.onChange = { [weak self] in
            guard let self, self.settings.volumeHUD else { return }
            self.vm.showHUD(.volume(level: self.volume.volume, muted: self.volume.muted), duration: 1.6)
        }
        bluetooth.onEvent = { [weak self] kind in
            guard let self, self.settings.bluetoothHUD else { return }
            self.vm.showHUD(kind, duration: 3)
        }
        brightness.onChange = { [weak self] level in
            guard let self, self.settings.brightnessHUD else { return }
            self.vm.showHUD(.brightness(level: level), duration: 1.6)
        }
        shelf.drop.onEvent = { [weak self] event in
            guard let self, self.settings.airDropHUD else { return }
            self.vm.showHUD(.airDrop(event), duration: event == .sending ? 5 : 3.5)
        }
        scores.onMoment = { [weak self] game, moment in
            guard let self, self.settings.scoreAlerts else { return }
            var seconds = 4.5
            if case .goal(let home) = moment {
                Haptics.play(.levelChange)
                seconds = game.latestGoal(home: home) == nil ? 6 : 7   // time to read the name too
            }
            self.vm.showHUD(.score(game, moment), duration: seconds)
        }
        capture.ownCameraInUse = { [weak self] in self?.camera.inUse ?? false }
        capture.onChange = { [weak self] camera, mic in
            self?.vm.showHUD(.capture(camera: camera, mic: mic), duration: camera || mic ? 3 : 1.6)
        }
        timer.onFinish = { [weak self] in
            NSSound(named: "Glass")?.play()
            self?.vm.showHUD(.timerDone, duration: 5)
        }
        timer.onPhaseChange = { [weak self] phase in
            NSSound(named: phase.isBreak ? "Glass" : "Hero")?.play()
            self?.vm.showHUD(.pomodoro(phase), duration: 4)
        }
        downloads.onFinish = { [weak self] url in
            guard let self else { return }
            if self.settings.downloadsToShelf && self.settings.shelfEnabled { self.shelf.add([url]) }
            if self.settings.airDropHUD, AirDropService.cameByAirDrop(url) { return }   // has its own alert
            self.vm.showHUD(.downloadDone(name: url.lastPathComponent), duration: 3.5)
        }
    }

    private func bindFeatureToggles() {
        settings.$mediaEnabled.removeDuplicates().sink { [weak self] on in
            on ? self?.media.start() : self?.media.stop()
        }.store(in: &bag)
        settings.$clipboardEnabled.removeDuplicates().sink { [weak self] on in
            on ? self?.clipboard.start() : self?.clipboard.stop()
        }.store(in: &bag)
        // Meeting alerts read the calendar too, so start it for either feature.
        settings.$calendarEnabled.combineLatest(settings.$meetingAlerts)
            .map { $0 || $1 }.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in self?.calendar.start() }.store(in: &bag)
        settings.$meetingAlerts.combineLatest(settings.$meetingLeadMinutes)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.calendar.updateMeetingAlert() }.store(in: &bag)
        settings.$downloadsEnabled.removeDuplicates().sink { [weak self] on in
            on ? self?.downloads.start() : self?.downloads.stop()
        }.store(in: &bag)
        settings.$weatherEnabled.removeDuplicates().sink { [weak self] on in
            on ? self?.weather.start() : self?.weather.stop()
        }.store(in: &bag)
        settings.$scoresEnabled.removeDuplicates().sink { [weak self] on in
            on ? self?.scores.start() : self?.scores.stop()
        }.store(in: &bag)
        settings.$starredTeams.map { _ in }.merge(with: settings.$scoresNBA.map { _ in }, settings.$scoresPremierLeague.map { _ in },
                                                  settings.$scoresLaLiga.map { _ in }, settings.$scoresChampionsLeague.map { _ in })
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main).sink { [weak self] _ in self?.scores.preferencesChanged() }.store(in: &bag)
        settings.$weatherCity.combineLatest(settings.$weatherUnit).dropFirst()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.weather.refresh(force: true) }.store(in: &bag)
        settings.$pomodoroFocus.combineLatest(settings.$pomodoroShortBreak, settings.$pomodoroLongBreak)
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.timer.settingsChanged() } }.store(in: &bag)
        settings.$bluetoothHUD.removeDuplicates().filter { $0 }.sink { [weak self] _ in
            self?.bluetooth.start()
        }.store(in: &bag)
        settings.$captureHUD.removeDuplicates().sink { [weak self] on in
            on ? self?.capture.start() : self?.capture.stop()
        }.store(in: &bag)
        settings.$brightnessHUD.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in self?.brightness.start() }.store(in: &bag)
        settings.$airDropHUD.removeDuplicates().sink { [weak self] on in
            on ? self?.shelf.drop.startWatching() : self?.shelf.drop.stopWatching()
        }.store(in: &bag)
        // Any toggle can change which tabs exist → refresh the island.
        settings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.vm.objectWillChange.send() }
        }.store(in: &bag)
    }

    // MARK: Menu bar item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Islet")
        statusItem.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.addItem(withTitle: "Open Island", action: #selector(openIsland), keyEquivalent: "").target = self
        let toggle = menu.addItem(withTitle: "Hide Island", action: #selector(toggleIsland(_:)), keyEquivalent: "")
        toggle.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Islet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func openIsland() {
        if !notch.isVisible { notch.setVisible(true) }
        vm.pinned = false
        vm.expand()
    }

    @objc private func toggleIsland(_ sender: NSMenuItem) {
        let show = !notch.isVisible
        notch.setVisible(show)
        sender.title = show ? "Hide Island" : "Show Island"
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView(scores: scores).environmentObject(settings).frame(height: 720))
            let window = NSWindow(contentViewController: host)
            window.title = "Islet Settings"
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        vm.collapse()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
