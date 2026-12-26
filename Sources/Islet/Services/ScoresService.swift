import AppKit
import Combine

enum League: String, CaseIterable, Identifiable {
    case nba, premierLeague = "epl", laLiga = "laliga", championsLeague = "ucl"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nba: "NBA"
        case .premierLeague: "Premier League"
        case .laLiga: "La Liga"
        case .championsLeague: "Champions League"
        }
    }
    var short: String {
        switch self {
        case .nba: "NBA"
        case .premierLeague: "PL"
        case .laLiga: "La Liga"
        case .championsLeague: "UCL"
        }
    }
    var path: String {
        switch self {
        case .nba: "basketball/nba"
        case .premierLeague: "soccer/eng.1"
        case .laLiga: "soccer/esp.1"
        case .championsLeague: "soccer/uefa.champions"
        }
    }
    var isFootball: Bool { self != .nba }
    /// Football clubs keep one id in every competition, so one star follows them everywhere.
    var teamPrefix: String { isFootball ? "football:" : "nba:" }
    /// Football lists the home side first; the NBA lists the visitors first.
    var homeFirst: Bool { isFootball }
}

struct Team: Equatable, Identifiable {
    var id: String          // "nba:13", "football:364"
    var abbreviation: String
    var name: String
    var logo: URL?
    var color: String?      // "c8102e"
}

struct Goal: Equatable {
    enum Kind { case open, penalty, own }
    /// The side it counts for, which for an own goal isn't the scorer's.
    var home: Bool
    /// "Maddison"; empty until the feed knows.
    var player: String
    var kind = Kind.open

    var label: String {
        switch kind {
        case .open: player
        case .penalty: "\(player) (P)"
        case .own: "\(player) (OG)"
        }
    }

    /// "J. Maddison" → "Maddison"; single names stay as they are.
    static func surname(_ short: String) -> String {
        guard let dot = short.range(of: ". "), short.distance(from: short.startIndex, to: dot.lowerBound) <= 3 else { return short }
        return String(short[dot.upperBound...])
    }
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

    /// The match time as the island shows it, a line each: ["67'"], ["45+2'"], ["HT"], ["Q2", "10:10"].
    var clock: [String] {
        guard state == .live, !status.isEmpty else { return [] }
        if league.isFootball { return [status.replacingOccurrences(of: "'+", with: "+")] }
        return status.split(separator: " ", maxSplits: 1).map(String.init)
    }

    /// Football only, in the order they were scored.
    var goals: [Goal] = []

    /// Who scored a side's latest goal, or nil while the feed hasn't caught up with the score.
    func latestGoal(home: Bool) -> Goal? {
        let mine = goals.filter { $0.home == home }
        guard mine.count == (home ? homeScore : awayScore), let goal = mine.last, !goal.player.isEmpty else { return nil }
        return goal
    }

    var first: (team: Team, score: Int) { league.homeFirst ? (home, homeScore) : (away, awayScore) }
    var second: (team: Team, score: Int) { league.homeFirst ? (away, awayScore) : (home, homeScore) }
    func involves(_ teams: [String]) -> Bool { teams.contains(home.id) || teams.contains(away.id) }
}

/// Live scores for the NBA and football, from ESPN's public scoreboard feed.
///
/// The feed is unofficial: if it changes, scores disappear and nothing else is affected. Requests
/// name only the league, never the starred teams, and carry no cookies. Islet asks often only while
/// a starred team is playing or the Scores tab is open; otherwise it sleeps until the next start time,
/// and with no starred teams it doesn't ask at all.
final class ScoresService: ObservableObject {
    enum Moment: Equatable {
        case start, goal(home: Bool), pause, final
        /// The name behind a goal that was announced without one.
        case scorer(home: Bool)
    }

    @Published private(set) var games: [League: [Game]] = [:]
    /// The starred game to show beside the notch. Several take turns.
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
    /// Each competition's match days, from the feed.
    private var calendar: [League: [Date]] = [:]
    private var lookedUp: [League: Date] = [:]
    private var playing: [Game] = []
    /// Goals whose scorer has been shown, so a hiccup in the feed can't announce one twice.
    private var named = Set<String>()
    private var rotation: Timer?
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
        pause()
        playing = []
        games = [:]; featured = nil; updated = [:]; due = [:]
    }

    /// Nothing is fetched while the display sleeps.
    func pause() {
        timer?.invalidate(); timer = nil
        rotation?.invalidate(); rotation = nil
    }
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

    var enabled: [League] {
        League.allCases.filter {
            switch $0 {
            case .nba: settings.scoresNBA
            case .premierLeague: settings.scoresPremierLeague
            case .laLiga: settings.scoresLaLiga
            case .championsLeague: settings.scoresChampionsLeague
            }
        }
    }

    /// Every game, the most interesting first.
    func ordered(_ league: League?) -> [Game] {
        let leagues = enabled.filter { league == nil || $0 == league }
        let recent = Date().addingTimeInterval(-2 * 86400)   // no old results between match days
        let games: [Game] = leagues.flatMap { self.games[$0] ?? [] }.filter { $0.state != .over || $0.start > recent }
        return Self.ordered(games, starred: settings.starredTeams)
    }

    /// Every starred team's games, live ones first.
    var starredGames: [Game] { ordered(nil).filter { $0.involves(settings.starredTeams) } }

    static func ordered(_ games: [Game], starred: [String]) -> [Game] {
        func rank(_ g: Game) -> Int {
            let base = g.state == .live ? 0 : g.state == .upcoming ? 2 : 4
            return base + (g.involves(starred) ? 0 : 1)
        }
        return games.sorted { x, y in
            let a = rank(x), b = rank(y)
            if a != b { return a < b }
            if x.start != y.start { return x.start < y.start }
            return x.id < y.id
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

    private func starred(in league: League) -> [String] { settings.starredTeams.filter { $0.hasPrefix(league.teamPrefix) } }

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

    /// The match day under way, or else the next one, as the feed names it ("20270102"). Left to
    /// itself the feed can stay on the last match day until close to the next kick-off.
    static func matchDay(in days: [Date], now: Date) -> String? {
        // Entries mark the start of a day in the US, where "tonight's" games run past midnight UTC.
        days.first { $0.addingTimeInterval(86400) > now }.map(dayNames.string(from:))
    }

    private func fetch(_ league: League) {
        loading.insert(league)
        let day = Self.matchDay(in: calendar[league] ?? [], now: Date())
        var c = URLComponents(url: Self.url(league, "scoreboard"), resolvingAgainstBaseURL: false)!
        if let day { c.queryItems = [.init(name: "dates", value: day)] }
        session.dataTask(with: c.url!) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let parsed = ok ? data.flatMap { Self.parseFeed($0, league: league) } : nil
            DispatchQueue.main.async { self?.received(parsed, for: league, day: day) }
        }.resume()
    }

    /// Cups list only their rounds, so their match days come from the fixtures, a month at a time.
    private func lookUpDays(_ league: League, months: [String]) {
        guard let month = months.first else { return fetch(league) }   // none coming up: show what the feed has
        loading.insert(league)
        var c = URLComponents(url: Self.url(league, "scoreboard"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "dates", value: month)]
        session.dataTask(with: c.url!) { [weak self] data, _, _ in
            let games = data.flatMap { Self.parse($0, league: league) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading.remove(league)
                guard self.running, self.enabled.contains(league) else { return }
                guard let games else { self.lookedUp[league] = nil; return self.received(nil, for: league, day: nil) }
                let days = Self.days(of: games)
                if Self.matchDay(in: days, now: Date()) != nil {
                    self.calendar[league] = days
                    self.fetch(league)
                } else {
                    self.lookUpDays(league, months: Array(months.dropFirst()))
                }
            }
        }.resume()
    }

    /// This month and the next two, as "202701".
    static func months(from now: Date) -> [String] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return (0..<3).compactMap { utc.date(byAdding: .month, value: $0, to: now) }.map { String(dayNames.string(from: $0).prefix(6)) }
    }

    /// The match days (from 08:00 UTC, like the feed's own) these games fall on.
    static func days(of games: [Game]) -> [Date] {
        let offset = 8 * 3600.0
        return Set(games.map { (($0.start.timeIntervalSince1970 - offset) / 86400).rounded(.down) }).sorted()
            .map { Date(timeIntervalSince1970: $0 * 86400 + offset) }
    }

    private func received(_ feed: (games: [Game], days: [Date])?, for league: League, day: String?) {
        loading.remove(league)
        guard running, enabled.contains(league) else { return }
        let now = Date()
        if let feed, day == nil, !feed.days.isEmpty, Self.matchDay(in: feed.days, now: now) != nil {
            calendar[league] = feed.days   // now ask for the right day
            return fetch(league)
        }
        if feed != nil, day == nil, feed!.days.isEmpty, lookedUp[league].map({ now.timeIntervalSince($0) > 86400 }) ?? true {
            lookedUp[league] = now
            return lookUpDays(league, months: Self.months(from: now))
        }
        if let new = feed?.games {
            if let days = feed?.days, !days.isEmpty { calendar[league] = days }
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
                switch moment {
                case .goal(let home), .scorer(let home):
                    if game.latestGoal(home: home) != nil {
                        let isNew = named.insert("\(game.id) \(home) \(home ? game.homeScore : game.awayScore)").inserted
                        if case .scorer = moment, !isNew { continue }
                    }
                default: break
                }
                stay(with: game)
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
        if new.league.isFootball {
            if new.homeScore > old.homeScore { return .goal(home: true) }
            if new.awayScore > old.awayScore { return .goal(home: false) }
            for home in [true, false] where (home ? new.homeScore == old.homeScore : new.awayScore == old.awayScore)
                && old.latestGoal(home: home) == nil && new.latestGoal(home: home) != nil { return .scorer(home: home) }
        }
        return new.paused && !old.paused ? .pause : nil
    }

    private func pickFeatured() {
        let now = Date()
        // A score that hasn't been confirmed for a few minutes is worse than none.
        let live = enabled.filter { updated[$0].map { now.timeIntervalSince($0) < 300 } ?? false }
            .flatMap { games[$0] ?? [] }.filter { $0.state == .live }
        let playing = Self.following(live, starred: settings.starredTeams)
        // Keep showing the same game, with its new score, until its turn is over.
        feature(playing.first { $0.id == featured?.id } ?? playing.first)
        if playing.count > 1 {
            if rotation == nil {
                let t = Timer(timeInterval: Self.turn, repeats: true) { [weak self] _ in self?.showNextGame() }
                t.tolerance = 1
                RunLoop.main.add(t, forMode: .common)
                rotation = t
            }
        } else {
            rotation?.invalidate(); rotation = nil
        }
        self.playing = playing
    }

    /// How long each game keeps the notch when several starred teams are playing.
    static let turn: TimeInterval = 30

    /// Live games with a starred team, in the order the teams were starred.
    static func following(_ live: [Game], starred: [String]) -> [Game] {
        func order(_ g: Game) -> Int { starred.firstIndex { g.involves([$0]) } ?? .max }
        return live.filter { $0.involves(starred) }.sorted { order($0) < order($1) }
    }

    static func next(after id: String?, in games: [Game]) -> Game? {
        guard let i = games.firstIndex(where: { $0.id == id }) else { return games.first }
        return games[(i + 1) % games.count]
    }

    private func showNextGame() { feature(Self.next(after: featured?.id, in: playing)) }

    private func feature(_ game: Game?) { if game != featured { featured = game } }

    /// Stay with a game that something just happened in, for a full turn.
    private func stay(with game: Game) {
        guard playing.contains(where: { $0.id == game.id }) else { return }
        feature(game)
        rotation?.fireDate = Date() + Self.turn
    }

    // MARK: Parsing

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"
        return f
    }()

    private static let dayNames: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    static func parse(_ data: Data, league: League) -> [Game]? { parseFeed(data, league: league)?.games }

    static func parseFeed(_ data: Data, league: League) -> (games: [Game], days: [Date])? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let events = json["events"] as? [[String: Any]] else { return nil }
        let days = ((json["leagues"] as? [[String: Any]])?.first?["calendar"] as? [Any] ?? [])
            .compactMap { ($0 as? String).flatMap(dates.date(from:)) }.sorted()
        let games: [Game] = events.compactMap { event in
            guard let id = event["id"] as? String,
                  let start = (event["date"] as? String).flatMap(dates.date(from:)),
                  let status = event["status"] as? [String: Any], let type = status["type"] as? [String: Any],
                  let state = (type["state"] as? String).flatMap(Game.State.init(rawValue:)),
                  let competition = (event["competitions"] as? [[String: Any]])?.first,
                  let sides = competition["competitors"] as? [[String: Any]],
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
                                     description: type["description"] as? String ?? ""),
                        goals: league.isFootball ? goals(competition["details"], home: homeTeam, away: awayTeam, league) : [])
        }
        return (games, days)
    }

    static func text(league: League, state: Game.State, name: String, completed: Bool, clock: String, period: Int,
                     description: String) -> String {
        switch state {
        case .upcoming: return name == "STATUS_SCHEDULED" ? "" : description
        case .over:
            guard completed else { return description }
            if league == .nba { return period > 4 ? "Final OT" : "Final" }
            return name.hasSuffix("_PEN") ? "Pens" : name.hasSuffix("_AET") ? "AET" : "FT"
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
        return Team(id: league.teamPrefix + id, abbreviation: short, name: t["shortDisplayName"] as? String ?? short,
                    logo: logo.flatMap(smallLogo), color: t["color"] as? String)
    }

    /// ESPN's resizer turns a 500-pixel logo into one the size the island needs. The island is black,
    /// so this asks for the version made for dark backgrounds.
    static func smallLogo(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme == "https", url.host == "a.espncdn.com" else { return nil }
        var c = URLComponents(string: "https://a.espncdn.com/combiner/i")!
        c.queryItems = [.init(name: "img", value: url.path.replacingOccurrences(of: "/500/", with: "/500-dark/")), .init(name: "w", value: "80"), .init(name: "h", value: "80")]
        return c.url
    }

    private func loadLogos(_ games: [Game]) {
        for url in Set(games.flatMap { [$0.home.logo, $0.away.logo] }.compactMap { $0 })
        where logos[url] == nil && !loadingLogos.contains(url) {
            loadingLogos.insert(url)
            loadLogo(from: url) { [weak self] image in
                if let image { return self?.finish(url, image) ?? () }
                // A few clubs have no dark version.
                guard let normal = Self.normalLogo(url) else { return self?.finish(url, nil) ?? () }
                self?.loadLogo(from: normal) { self?.finish(url, $0) }
            }
        }
    }

    static func normalLogo(_ url: URL) -> URL? {
        let s = url.absoluteString
        return s.contains("/500-dark/") ? URL(string: s.replacingOccurrences(of: "/500-dark/", with: "/500/")) : nil
    }

    private func finish(_ url: URL, _ image: NSImage?) {
        loadingLogos.remove(url)
        if let image { logos[url] = image }
    }

    private func loadLogo(from url: URL, then: @escaping (NSImage?) -> Void) {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad   // logos don't change
        session.dataTask(with: request) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
            let image = ok ? data.flatMap(NSImage.init(data:)) : nil
            DispatchQueue.main.async { then(image) }
        }.resume()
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

    private static func goals(_ any: Any?, home: Team, away: Team, _ league: League) -> [Goal] {
        (any as? [[String: Any]] ?? []).compactMap { d in
            guard d["scoringPlay"] as? Bool == true, d["shootout"] as? Bool != true,
                  let id = (d["team"] as? [String: Any])?["id"] as? String else { return nil }
            let side = league.teamPrefix + id
            guard side == home.id || side == away.id else { return nil }
            let who = (d["athletesInvolved"] as? [[String: Any]])?.first
            let name = who?["shortName"] as? String ?? who?["displayName"] as? String ?? ""
            return Goal(home: side == home.id, player: Goal.surname(name),
                        kind: d["ownGoal"] as? Bool == true ? .own : d["penaltyKick"] as? Bool == true ? .penalty : .open)
        }
    }

    /// Snapshots and tests only.
    func preview(_ list: [Game], featured: Game?) {
        games = Dictionary(grouping: list, by: \.league)
        self.featured = featured
    }
}
