import AppKit
import Combine

enum League: String, CaseIterable, Identifiable {
    case nba, premierLeague = "epl"
    var id: String { rawValue }
    var title: String { self == .nba ? "NBA" : "Premier League" }
    var short: String { self == .nba ? "NBA" : "PL" }
    var path: String { self == .nba ? "basketball/nba" : "soccer/eng.1" }
    /// Football lists the home side first; the NBA lists the visitors first.
    var homeFirst: Bool { self != .nba }
}

struct Team: Equatable, Identifiable {
    var id: String          // "nba:13", unique across leagues
    var abbreviation: String
    var name: String
    var logo: URL?
    var color: String?      // "c8102e"
}

struct Game: Equatable, Identifiable {
    enum State: String { case upcoming = "pre", live = "in", over = "post" }
    var id: String
    var league: League
    var start: Date
    var state: State
    /// Finished normally (not postponed or abandoned).
    var completed: Bool
    /// Half-time, or between quarters.
    var paused: Bool
    var home: Team
    var away: Team
    var homeScore: Int
    var awayScore: Int
    /// "Q2 10:10", "67'", "HT", "FT", "Postponed". Empty for games that haven't started.
    var status: String

    var first: (team: Team, score: Int) { league.homeFirst ? (home, homeScore) : (away, awayScore) }
    var second: (team: Team, score: Int) { league.homeFirst ? (away, awayScore) : (home, homeScore) }
    func involves(_ teams: [String]) -> Bool { teams.contains(home.id) || teams.contains(away.id) }
}

/// Live scores for the NBA and Premier League, from ESPN's public scoreboard feed.
///
/// The feed is unofficial: if it changes, scores disappear and nothing else is affected. Requests
/// name only the league, never the starred teams, and carry no cookies. Islet asks often only while
/// a starred team is playing or the Scores tab is open; otherwise it sleeps until the next start time,
/// and with no starred teams it doesn't ask at all.
final class ScoresService: ObservableObject {
    enum Moment: Equatable { case start, goal(home: Bool), pause, final }

    @Published private(set) var games: [League: [Game]] = [:]
    /// The starred game to show beside the notch.
    @Published private(set) var featured: Game?
    @Published private(set) var logos: [URL: NSImage] = [:]
    @Published private(set) var teams: [League: [Team]] = [:]
    @Published private(set) var offline = false

    /// Something worth an alert happened in a starred team's game.
    var onMoment: ((Game, Moment) -> Void)?

    /// The Scores tab is open.
    var watching = false { didSet { if watching != oldValue { reschedule(refreshStale: watching) } } }

    private let settings = AppSettings.shared
    private var running = false
    private var timer: Timer?
    private var due: [League: Date] = [:]
    private var updated: [League: Date] = [:]
    private var failures: [League: Int] = [:]
    private var loading = Set<League>()
    private var loadingLogos = Set<URL>()
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.default
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 15
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    func start() { running = true; due = [:]; reschedule(refreshStale: true) }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        games = [:]; featured = nil; updated = [:]; due = [:]
    }

    /// Nothing is fetched while the display sleeps.
    func pause() { timer?.invalidate(); timer = nil }
    func resume() { if running { pickFeatured(); reschedule(refreshStale: true) } }

    /// Stars or leagues changed in Settings or the tab.
    func preferencesChanged() {
        guard running else { return }
        for league in League.allCases where !enabled.contains(league) { games[league] = nil }
        pickFeatured()
        reschedule(refreshStale: false)
    }

    func toggleStar(_ team: Team) {
        if let i = settings.starredTeams.firstIndex(of: team.id) { settings.starredTeams.remove(at: i) }
        else { settings.starredTeams.append(team.id) }
    }

    private var enabled: [League] { League.allCases.filter { $0 == .nba ? settings.scoresNBA : settings.scoresPremierLeague } }

    /// Every game, the most interesting first.
    func ordered(_ league: League?) -> [Game] {
        Self.ordered(enabled.filter { league == nil || $0 == league }.flatMap { games[$0] ?? [] }, starred: settings.starredTeams)
    }

    static func ordered(_ games: [Game], starred: [String]) -> [Game] {
        func rank(_ g: Game) -> Int { g.state == .live ? 0 : g.state == .upcoming ? 2 : 4 }
        return games.sorted {
            let a = rank($0) + ($0.involves(starred) ? 0 : 1), b = rank($1) + ($1.involves(starred) ? 0 : 1)
            return a != b ? a < b : $0.start != $1.start ? $0.start < $1.start : $0.id < $1.id
        }
    }

    // MARK: Scheduling

    /// Seconds until a league is worth asking about again, or nil for never.
    static func delay(games: [Game], starred: [String], watching: Bool, now: Date) -> TimeInterval? {
        let mine = games.filter { $0.involves(starred) }
        var delays: [TimeInterval] = []
        if mine.contains(where: { $0.state == .live && !$0.paused }) { delays.append(15) }
        if mine.contains(where: { $0.state == .live }) { delays.append(45) }
        for g in mine where g.state == .upcoming {
            let wait = g.start.timeIntervalSince(now)
            // Starts are often a few minutes late; give up on one that never begins.
            if wait > -3 * 3600 { delays.append(max(wait, 60)) }
        }
        if watching { delays.append(games.contains { $0.state == .live } ? 20 : 300) }
        if !starred.isEmpty { delays.append(3 * 3600) }   // the feed moves on to the next match day
        return delays.min()
    }

    private func starred(in league: League) -> [String] { settings.starredTeams.filter { $0.hasPrefix(league.rawValue + ":") } }

    private func reschedule(refreshStale: Bool) {
        timer?.invalidate(); timer = nil
        guard running else { return }
        let now = Date()
        var next: Date?
        for league in enabled where !loading.contains(league) {
            let last = updated[league]
            guard let wait = Self.delay(games: games[league] ?? [], starred: starred(in: league), watching: watching, now: last ?? now) else {
                due[league] = nil
                continue
            }
            if (failures[league] ?? 0) > 0, !refreshStale, due[league] != nil {
                // Keep the retry time.
            } else if let last, !(refreshStale && now.timeIntervalSince(last) > 15) {
                due[league] = max(last.addingTimeInterval(wait), now)
            } else {
                due[league] = now
            }
            if let d = due[league] { next = min(next ?? d, d) }
        }
        guard let next else { return }
        let wait = max(next.timeIntervalSince(now), 0.05)
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in self?.fetchDue() }
        t.tolerance = wait * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func fetchDue() {
        let now = Date().addingTimeInterval(1)
        for league in enabled where due[league].map({ $0 <= now }) == true && !loading.contains(league) { fetch(league) }
    }

    // MARK: Network

    private static func url(_ league: League, _ what: String) -> URL {
        URL(string: "https://site.api.espn.com/apis/site/v2/sports/\(league.path)/\(what)")!
    }

    private func fetch(_ league: League) {
        loading.insert(league)
        session.dataTask(with: Self.url(league, "scoreboard")) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let parsed = ok ? data.flatMap { Self.parse($0, league: league) } : nil
            DispatchQueue.main.async { self?.received(parsed, for: league) }
        }.resume()
    }

    private func received(_ new: [Game]?, for league: League) {
        loading.remove(league)
        guard running, enabled.contains(league) else { return }
        let now = Date()
        if let new {
            // After a sleep or an outage the changes are old news: update without alerts.
            let recent = updated[league].map { now.timeIntervalSince($0) < 180 } ?? false
            let old = games[league] ?? []
            updated[league] = now
            failures[league] = 0
            if offline { offline = false }
            if new != old { games[league] = new }
            loadLogos(new)
            pickFeatured()
            for game in new where game.involves(settings.starredTeams) {
                guard let before = old.first(where: { $0.id == game.id }), let moment = Self.moment(from: before, to: game),
                      recent || (moment == .start && now.timeIntervalSince(game.start) < 900) else { continue }
                onMoment?(game, moment)
            }
        } else {
            let n = (failures[league] ?? 0) + 1
            failures[league] = n
            due[league] = now.addingTimeInterval(min(30 * pow(2, Double(n - 1)), 900))
            if !offline { offline = true }
            pickFeatured()
        }
        reschedule(refreshStale: false)
    }

    /// What happened between two looks at the same game. Baskets are too frequent to announce.
    static func moment(from old: Game, to new: Game) -> Moment? {
        if new.state == .over { return old.state == .live && new.completed ? .final : nil }
        guard new.state == .live else { return nil }
        if old.state == .upcoming { return .start }
        if new.league == .premierLeague {
            if new.homeScore > old.homeScore { return .goal(home: true) }
            if new.awayScore > old.awayScore { return .goal(home: false) }
        }
        return new.paused && !old.paused ? .pause : nil
    }

    private func pickFeatured() {
        let now = Date()
        // A score that hasn't been confirmed for a few minutes is worse than none.
        let live = enabled.filter { updated[$0].map { now.timeIntervalSince($0) < 300 } ?? false }
            .flatMap { games[$0] ?? [] }.filter { $0.state == .live }
        var pick: Game?
        for team in settings.starredTeams where pick == nil { pick = live.first { $0.involves([team]) } }
        if pick != featured { featured = pick }
    }

    // MARK: Parsing

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return f
    }()

    static func parse(_ data: Data, league: League) -> [Game]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return nil }
        return events.compactMap { event in
            guard let id = event["id"] as? String,
                  let start = (event["date"] as? String).flatMap(dates.date(from:)),
                  let status = event["status"] as? [String: Any], let type = status["type"] as? [String: Any],
                  let state = (type["state"] as? String).flatMap(Game.State.init(rawValue:)),
                  let sides = (event["competitions"] as? [[String: Any]])?.first?["competitors"] as? [[String: Any]],
                  let home = sides.first(where: { $0["homeAway"] as? String == "home" }),
                  let away = sides.first(where: { $0["homeAway"] as? String == "away" }),
                  let homeTeam = team(home["team"], league), let awayTeam = team(away["team"], league) else { return nil }
            let name = type["name"] as? String ?? ""
            let completed = type["completed"] as? Bool ?? (state == .over)
            func score(_ side: [String: Any]) -> Int { (side["score"] as? String).flatMap { Int($0) } ?? 0 }
            return Game(id: id, league: league, start: start, state: state, completed: completed,
                        paused: state == .live && (name == "STATUS_HALFTIME" || name == "STATUS_END_PERIOD"),
                        home: homeTeam, away: awayTeam, homeScore: score(home), awayScore: score(away),
                        status: text(league: league, state: state, name: name, completed: completed,
                                     clock: status["displayClock"] as? String ?? "",
                                     period: (status["period"] as? NSNumber)?.intValue ?? 0,
                                     description: type["description"] as? String ?? ""))
        }
    }

    static func text(league: League, state: Game.State, name: String, completed: Bool, clock: String, period: Int,
                     description: String) -> String {
        switch state {
        case .upcoming: return name == "STATUS_SCHEDULED" ? "" : description
        case .over: return completed ? (league == .nba ? (period > 4 ? "Final OT" : "Final") : "FT") : description
        case .live:
            if name == "STATUS_HALFTIME" { return league == .nba ? "Half" : "HT" }
            guard league == .nba else { return clock }
            let quarter = period <= 4 ? "Q\(max(period, 1))" : period == 5 ? "OT" : "\(period - 4)OT"
            return name == "STATUS_END_PERIOD" ? "End \(quarter)" : "\(quarter) \(clock)"
        }
    }

    private static func team(_ any: Any?, _ league: League) -> Team? {
        guard let t = any as? [String: Any], let id = t["id"] as? String, let short = t["abbreviation"] as? String else { return nil }
        let logo = t["logoDark"] as? String ?? t["logo"] as? String
            ?? (t["logos"] as? [[String: Any]])?.first?["href"] as? String
        return Team(id: "\(league.rawValue):\(id)", abbreviation: short, name: t["shortDisplayName"] as? String ?? short,
                    logo: logo.flatMap(smallLogo), color: t["color"] as? String)
    }

    /// ESPN's resizer turns a 500-pixel logo into one the size the island needs.
    static func smallLogo(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme == "https", url.host == "a.espncdn.com" else { return nil }
        var c = URLComponents(string: "https://a.espncdn.com/combiner/i")!
        c.queryItems = [.init(name: "img", value: url.path), .init(name: "w", value: "80"), .init(name: "h", value: "80")]
        return c.url
    }

    private func loadLogos(_ games: [Game]) {
        for url in Set(games.flatMap { [$0.home.logo, $0.away.logo] }.compactMap { $0 })
        where logos[url] == nil && !loadingLogos.contains(url) {
            loadingLogos.insert(url)
            var request = URLRequest(url: url)
            request.cachePolicy = .returnCacheDataElseLoad   // logos don't change
            session.dataTask(with: request) { [weak self] data, _, _ in
                let image = data.flatMap(NSImage.init(data:))
                DispatchQueue.main.async {
                    self?.loadingLogos.remove(url)
                    if let image { self?.logos[url] = image }
                }
            }.resume()
        }
    }

    /// The full team lists, for Settings.
    func loadTeams() {
        for league in League.allCases where teams[league] == nil {
            var c = URLComponents(url: Self.url(league, "teams"), resolvingAgainstBaseURL: false)!
            c.queryItems = [.init(name: "limit", value: "50")]
            session.dataTask(with: c.url!) { [weak self] data, _, _ in
                guard let data, let list = Self.parseTeams(data, league: league), !list.isEmpty else { return }
                DispatchQueue.main.async { self?.teams[league] = list }
            }.resume()
        }
    }

    static func parseTeams(_ data: Data, league: League) -> [Team]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let l = ((json["sports"] as? [[String: Any]])?.first?["leagues"] as? [[String: Any]])?.first,
              let list = l["teams"] as? [[String: Any]] else { return nil }
        return list.compactMap { team($0["team"], league) }.sorted { $0.name < $1.name }
    }

    /// Snapshots and tests only.
    func preview(_ list: [Game], featured: Game?) {
        games = Dictionary(grouping: list, by: \.league)
        self.featured = featured
    }
}
