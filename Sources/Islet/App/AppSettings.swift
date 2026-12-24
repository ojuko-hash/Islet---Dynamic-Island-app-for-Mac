import SwiftUI
import ServiceManagement

/// User preferences, persisted in UserDefaults.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // Features
    @Published var mediaEnabled: Bool { didSet { d.set(mediaEnabled, forKey: "mediaEnabled") } }
    @Published var calendarEnabled: Bool { didSet { d.set(calendarEnabled, forKey: "calendarEnabled") } }
    @Published var shelfEnabled: Bool { didSet { d.set(shelfEnabled, forKey: "shelfEnabled") } }
    @Published var clipboardEnabled: Bool { didSet { d.set(clipboardEnabled, forKey: "clipboardEnabled") } }
    @Published var clipboardImages: Bool { didSet { d.set(clipboardImages, forKey: "clipboardImages") } }
    @Published var timerEnabled: Bool { didSet { d.set(timerEnabled, forKey: "timerEnabled") } }
    @Published var mirrorEnabled: Bool { didSet { d.set(mirrorEnabled, forKey: "mirrorEnabled") } }

    // Live activities
    @Published var batteryHUD: Bool { didSet { d.set(batteryHUD, forKey: "batteryHUD") } }
    @Published var volumeHUD: Bool { didSet { d.set(volumeHUD, forKey: "volumeHUD") } }
    @Published var bluetoothHUD: Bool { didSet { d.set(bluetoothHUD, forKey: "bluetoothHUD") } }
    @Published var brightnessHUD: Bool { didSet { d.set(brightnessHUD, forKey: "brightnessHUD") } }
    @Published var airDropHUD: Bool { didSet { d.set(airDropHUD, forKey: "airDropHUD") } }
    @Published var captureHUD: Bool { didSet { d.set(captureHUD, forKey: "captureHUD") } }
    @Published var showVisualizer: Bool { didSet { d.set(showVisualizer, forKey: "showVisualizer") } }

    // Behaviour
    @Published var hideForVideo: Bool { didSet { d.set(hideForVideo, forKey: "hideForVideo") } }
    @Published var expandOnHover: Bool { didSet { d.set(expandOnHover, forKey: "expandOnHover") } }
    @Published var hoverDelay: Double { didSet { d.set(hoverDelay, forKey: "hoverDelay") } }
    @Published var haptics: Bool { didSet { d.set(haptics, forKey: "haptics") } }
    @Published var hideIdleNotch: Bool { didSet { d.set(hideIdleNotch, forKey: "hideIdleNotch") } }
    /// Seconds the last activity (music, timer, alert) stays on the island before it goes idle.
    @Published var lingerSeconds: Double { didSet { d.set(lingerSeconds, forKey: "lingerSeconds") } }

    /// Fine-tuning of the resting island, -2...2 points around this Mac's notch.
    @Published var islandWidthOffset: Double { didSet { d.set(islandWidthOffset, forKey: "islandWidthOffset") } }
    @Published var islandHeightOffset: Double { didSet { d.set(islandHeightOffset, forKey: "islandHeightOffset") } }

    // Meeting alerts
    @Published var meetingAlerts: Bool { didSet { d.set(meetingAlerts, forKey: "meetingAlerts") } }
    @Published var meetingLeadMinutes: Double { didSet { d.set(meetingLeadMinutes, forKey: "meetingLeadMinutes") } }

    // Downloads
    @Published var downloadsEnabled: Bool { didSet { d.set(downloadsEnabled, forKey: "downloadsEnabled") } }
    @Published var downloadsToShelf: Bool { didSet { d.set(downloadsToShelf, forKey: "downloadsToShelf") } }

    // Pomodoro (minutes)
    @Published var pomodoroFocus: Double { didSet { d.set(pomodoroFocus, forKey: "pomodoroFocus") } }
    @Published var pomodoroShortBreak: Double { didSet { d.set(pomodoroShortBreak, forKey: "pomodoroShortBreak") } }
    @Published var pomodoroLongBreak: Double { didSet { d.set(pomodoroLongBreak, forKey: "pomodoroLongBreak") } }
    @Published var pomodoroRounds: Double { didSet { d.set(pomodoroRounds, forKey: "pomodoroRounds") } }
    @Published var pomodoroAutoStart: Bool { didSet { d.set(pomodoroAutoStart, forKey: "pomodoroAutoStart") } }

    // Weather
    @Published var weatherEnabled: Bool { didSet { d.set(weatherEnabled, forKey: "weatherEnabled") } }
    /// "auto", "c" or "f".
    @Published var weatherUnit: String { didSet { d.set(weatherUnit, forKey: "weatherUnit") } }
    /// Empty = use this Mac's location.
    @Published var weatherCity: String { didSet { d.set(weatherCity, forKey: "weatherCity") } }

    // Scores
    @Published var scoresEnabled: Bool { didSet { d.set(scoresEnabled, forKey: "scoresEnabled") } }
    @Published var scoresBesideNotch: Bool { didSet { d.set(scoresBesideNotch, forKey: "scoresBesideNotch") } }
    @Published var scoreAlerts: Bool { didSet { d.set(scoreAlerts, forKey: "scoreAlerts") } }
    @Published var scoresNBA: Bool { didSet { d.set(scoresNBA, forKey: "scoresNBA") } }
    @Published var scoresPremierLeague: Bool { didSet { d.set(scoresPremierLeague, forKey: "scoresPremierLeague") } }
    @Published var scoresLaLiga: Bool { didSet { d.set(scoresLaLiga, forKey: "scoresLaLiga") } }
    @Published var scoresChampionsLeague: Bool { didSet { d.set(scoresChampionsLeague, forKey: "scoresChampionsLeague") } }
    /// "nba:13" and "football:364" style ids; the first one playing gets the notch.
    @Published var starredTeams: [String] { didSet { d.set(starredTeams, forKey: "starredTeams") } }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("Islet: launch at login failed: \(error)")
            }
        }
    }

    private init() {
        d.register(defaults: [
            "mediaEnabled": true, "calendarEnabled": true, "shelfEnabled": true,
            "clipboardEnabled": true, "clipboardImages": true, "timerEnabled": true, "mirrorEnabled": true,
            "batteryHUD": true, "volumeHUD": true, "bluetoothHUD": true, "captureHUD": true, "brightnessHUD": true, "airDropHUD": true, "islandWidthOffset": 0.0, "islandHeightOffset": 0.0, "showVisualizer": true,
            "expandOnHover": true, "hideForVideo": true, "hoverDelay": 0.12, "haptics": true, "hideIdleNotch": false, "lingerSeconds": 8.0,
            "meetingAlerts": true, "meetingLeadMinutes": 5.0,
            "downloadsEnabled": true, "downloadsToShelf": true,
            "pomodoroFocus": 25.0, "pomodoroShortBreak": 5.0, "pomodoroLongBreak": 15.0,
            "pomodoroRounds": 4.0, "pomodoroAutoStart": true,
            "weatherEnabled": true, "weatherUnit": "auto", "weatherCity": "",
            "scoresEnabled": false, "scoresBesideNotch": true, "scoreAlerts": true, "scoresNBA": true, "scoresPremierLeague": true, "scoresLaLiga": true, "scoresChampionsLeague": true,
        ])
        mediaEnabled = d.bool(forKey: "mediaEnabled")
        calendarEnabled = d.bool(forKey: "calendarEnabled")
        shelfEnabled = d.bool(forKey: "shelfEnabled")
        clipboardEnabled = d.bool(forKey: "clipboardEnabled")
        clipboardImages = d.bool(forKey: "clipboardImages")
        timerEnabled = d.bool(forKey: "timerEnabled")
        mirrorEnabled = d.bool(forKey: "mirrorEnabled")
        batteryHUD = d.bool(forKey: "batteryHUD")
        volumeHUD = d.bool(forKey: "volumeHUD")
        bluetoothHUD = d.bool(forKey: "bluetoothHUD")
        brightnessHUD = d.bool(forKey: "brightnessHUD")
        airDropHUD = d.bool(forKey: "airDropHUD")
        captureHUD = d.bool(forKey: "captureHUD")
        islandWidthOffset = d.double(forKey: "islandWidthOffset")
        islandHeightOffset = d.double(forKey: "islandHeightOffset")
        showVisualizer = d.bool(forKey: "showVisualizer")
        hideForVideo = d.bool(forKey: "hideForVideo")
        expandOnHover = d.bool(forKey: "expandOnHover")
        hoverDelay = d.double(forKey: "hoverDelay")
        haptics = d.bool(forKey: "haptics")
        hideIdleNotch = d.bool(forKey: "hideIdleNotch")
        lingerSeconds = d.double(forKey: "lingerSeconds")
        meetingAlerts = d.bool(forKey: "meetingAlerts")
        meetingLeadMinutes = d.double(forKey: "meetingLeadMinutes")
        downloadsEnabled = d.bool(forKey: "downloadsEnabled")
        downloadsToShelf = d.bool(forKey: "downloadsToShelf")
        pomodoroFocus = d.double(forKey: "pomodoroFocus")
        pomodoroShortBreak = d.double(forKey: "pomodoroShortBreak")
        pomodoroLongBreak = d.double(forKey: "pomodoroLongBreak")
        pomodoroRounds = d.double(forKey: "pomodoroRounds")
        pomodoroAutoStart = d.bool(forKey: "pomodoroAutoStart")
        weatherEnabled = d.bool(forKey: "weatherEnabled")
        weatherUnit = d.string(forKey: "weatherUnit") ?? "auto"
        weatherCity = d.string(forKey: "weatherCity") ?? ""
        scoresEnabled = d.bool(forKey: "scoresEnabled")
        scoresBesideNotch = d.bool(forKey: "scoresBesideNotch")
        scoreAlerts = d.bool(forKey: "scoreAlerts")
        scoresNBA = d.bool(forKey: "scoresNBA")
        scoresPremierLeague = d.bool(forKey: "scoresPremierLeague")
        scoresLaLiga = d.bool(forKey: "scoresLaLiga")
        scoresChampionsLeague = d.bool(forKey: "scoresChampionsLeague")
        // Stars used to belong to one league ("epl:364").
        starredTeams = (d.stringArray(forKey: "starredTeams") ?? []).map { $0.replacingOccurrences(of: "epl:", with: "football:") }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
