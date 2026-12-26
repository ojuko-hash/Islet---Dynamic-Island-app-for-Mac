import SwiftUI

extension Team {
    /// The team's colour, lifted enough to read on black.
    var tint: Color {
        guard let color, color.count == 6, let v = Int(color, radix: 16) else { return .white }
        let c = NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return b < 0.15 ? .white : Color(hue: h, saturation: min(s, 0.8), brightness: max(b, 0.9))
    }
}

struct TeamLogo: View {
    let team: Team
    let size: CGFloat
    @EnvironmentObject var scores: ScoresService

    var body: some View {
        Group {
            if let url = team.logo, let image = scores.logos[url] {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Circle().fill(team.tint.opacity(0.35))
                    .overlay(Text(team.abbreviation.prefix(1)).font(.system(size: size * 0.55, weight: .bold, design: .rounded)))
            }
        }
        .frame(width: size, height: size)
        .help(team.name)
    }
}

/// A score whose digits roll over when it changes.
private struct ScoreText: View {
    let value: Int
    var size: CGFloat = 13
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("\(value)")
            .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            .contentTransition(reduceMotion ? .opacity : .numericText(value: Double(value)))
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: value)
            .lineLimit(1).fixedSize()
    }
}

/// A starred team's live game: one team on each side of the notch.
struct ScoreActivity: View {
    let game: Game
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        let a = game.first, b = game.second
        SideActivity(notchWidth: notchWidth, height: height) {
            HStack(spacing: 4) { TeamLogo(team: a.team, size: 18); ScoreText(value: a.score) }
        } trailing: {
            HStack(spacing: 4) {
                MatchClock(lines: game.clock).padding(.trailing, 1)
                ScoreText(value: b.score)
                TeamLogo(team: b.team, size: 18)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(a.team.name) \(a.score), \(b.team.name) \(b.score), \(game.status)")
    }
}

extension ScoreActivity {
    /// Room for the logo, the score and the match time. In steps, so the island keeps still as the clock runs.
    static func sideWidth(_ game: Game) -> CGFloat {
        let clock = game.clock
        guard let longest = clock.map(\.count).max() else { return game.league.isFootball ? 46 : 56 }
        if !game.league.isFootball { return 84 }   // three-digit scores
        return longest <= 3 ? 64 : 76              // "67'", or "45+2'"
    }
}

/// How far a live game is, small and quiet beside the score.
private struct MatchClock: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .trailing, spacing: -1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Text(line) }
        }
        .font(.system(size: lines.count > 1 ? 8.5 : 10, weight: .semibold, design: .rounded).monospacedDigit())
        .foregroundStyle(.white.opacity(0.65))
        .lineLimit(1).fixedSize()
    }
}

/// Kick-off, a goal, the end of a period or the final score.
struct ScoreAlert: View {
    let game: Game
    let moment: ScoresService.Moment
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        let a = game.first, b = game.second
        SideActivity(notchWidth: notchWidth, height: height) {
            HStack(spacing: 5) {
                logo(a.team)
                ScoreText(value: a.score).opacity(lost(a.score, b.score) ? 0.5 : 1)
                if scorer == a.team { goalCall(a.team) }
            }
        } trailing: {
            HStack(spacing: 5) {
                if scorer == b.team { goalCall(b.team) } else if scorer == nil {
                    Text(headline).font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(moment == .final ? .green : .white.opacity(0.7)).lineLimit(1).fixedSize()
                }
                ScoreText(value: b.score).opacity(lost(b.score, a.score) ? 0.5 : 1)
                logo(b.team)
            }
        }
    }

    /// The side that scored.
    private var scorer: Team? { Self.scoringHome(moment).map { $0 ? game.home : game.away } }
    private static func scoringHome(_ moment: ScoresService.Moment) -> Bool? {
        switch moment {
        case .goal(let home), .scorer(let home): home
        case .start, .pause, .final: nil
        }
    }

    private func goalCall(_ team: Team) -> some View {
        var justName = false
        if case .scorer = moment { justName = true }
        return GoalCall(name: Self.scoringHome(moment).flatMap { game.latestGoal(home: $0)?.label }, tint: team.tint, justName: justName)
    }

    /// Wide enough for the scorer's name, within reason: a longer one is scaled down.
    static func sideWidth(_ game: Game, _ moment: ScoresService.Moment) -> CGFloat {
        guard let home = scoringHome(moment), let name = game.latestGoal(home: home)?.label else { return 100 }
        let score = home ? game.homeScore : game.awayScore
        let text = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .bold)]).width
        return min(max(100, (text + (score > 9 ? 60 : 52)).rounded(.up)), 152)
    }
    private func lost(_ mine: Int, _ theirs: Int) -> Bool { moment == .final && mine < theirs }

    private var headline: String {
        switch moment {
        case .start: game.league == .nba ? "Tip-off" : "Kick-off"
        default: game.status
        }
    }

    @ViewBuilder private func logo(_ team: Team) -> some View {
        if scorer == team { CelebratingLogo(team: team) } else { TeamLogo(team: team, size: 18) }
    }
}

/// "GOAL", which then rolls up to show who scored it.
private struct GoalCall: View {
    let name: String?
    let tint: Color
    /// The goal was already called; this is only the name.
    let justName: Bool
    @State private var named = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let name, named || justName {
                Text(name).font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(tint)
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.65)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else {
                GoalText(tint: tint)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.45, dampingFraction: 0.8), value: named)
        .task {
            guard name != nil, !justName else { return }
            try? await Task.sleep(for: .seconds(2.2))
            named = true
        }
    }
}

/// "GOAL", landing letter by letter.
private struct GoalText: View {
    let tint: Color
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.staticBars) private var still

    var body: some View {
        let done = shown || reduceMotion || still
        HStack(spacing: 0.5) {
            ForEach(Array("GOAL".enumerated()), id: \.offset) { i, letter in
                Text(String(letter))
                    .scaleEffect(done ? 1 : 0.2).offset(y: done ? 0 : 9).opacity(done ? 1 : 0)
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.5).delay(0.25 + Double(i) * 0.07), value: shown)
            }
        }
        .font(.system(size: 12, weight: .heavy, design: .rounded))
        .foregroundStyle(tint)
        .fixedSize()
        .onAppear { shown = true }
    }
}

/// The scorer's logo jumps, with two rings of the team's colour spreading behind it. Plays once.
private struct CelebratingLogo: View {
    let team: Team
    @State private var burst = false
    @State private var jump = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.staticBars) private var still

    var body: some View {
        TeamLogo(team: team, size: 18)
            .phaseAnimator([CGFloat(1), 1.35, 0.92, 1], trigger: jump) { view, scale in view.scaleEffect(scale) }
                animation: { _ in .spring(response: 0.26, dampingFraction: 0.55) }
            .background {
                if !reduceMotion && !still {
                    ForEach(0..<2, id: \.self) { i in
                        Circle().stroke(team.tint, lineWidth: 1.5)
                            .scaleEffect(burst ? 1.9 : 0.6).opacity(burst ? 0 : 0.9)
                            .animation(.easeOut(duration: 0.9).delay(0.2 + Double(i) * 0.22), value: burst)
                    }
                }
            }
            .onAppear {
                guard !reduceMotion, !still else { return }
                burst = true
                jump += 1
            }
    }
}

// MARK: - Scores tab

struct ScoresTab: View {
    @EnvironmentObject var scores: ScoresService
    @EnvironmentObject var settings: AppSettings
    /// nil shows the starred teams' games.
    @State private var league: League?
    @Environment(\.staticBars) private var still

    var body: some View {
        let list = league == nil ? scores.starredGames : scores.ordered(league)
        HStack(spacing: 10) {
            VStack(spacing: 1) {
                filter(nil) { Image(systemName: "star.fill").font(.system(size: 9, weight: .bold)) }
                    .help("Your teams").accessibilityLabel("Your teams")
                ForEach(scores.enabled) { league in filter(league) { Text(league.short) }.help(league.title) }
            }
            if list.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: scores.offline ? "wifi.slash" : "sportscourt").font(.system(size: 20))
                    Text(emptyMessage).font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if still {
                Color.clear.overlay(alignment: .leading) { cards(list).fixedSize() }.clipped()   // the renderer can't draw scroll views
            } else {
                ScrollView(.horizontal, showsIndicators: false) { cards(list) }
            }
        }
        .onAppear {
            scores.watching = true
            if settings.starredTeams.isEmpty { league = scores.enabled.first }   // somewhere to star a team from
        }
        .onDisappear { scores.watching = false }
    }

    private func cards(_ list: [Game]) -> some View {
        LazyHStack(spacing: 8) { ForEach(list) { GameCard(game: $0) } }
    }

    private var emptyMessage: String {
        if scores.offline { return "Scores aren't available right now" }
        if league != nil { return "No games to show" }
        return settings.starredTeams.isEmpty ? "Star a team to see its games here" : "No games coming up for your teams"
    }

    private func filter(_ value: League?, @ViewBuilder label: () -> some View) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { league = value } } label: {
            label().font(.system(size: 9.5, weight: .semibold, design: .rounded)).lineLimit(1).fixedSize()
                .foregroundStyle(league == value ? (value == nil ? .yellow : .white) : .white.opacity(0.5))
                .frame(width: 44, height: 17)
                .background(Capsule().fill(Color.white.opacity(league == value ? 0.18 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct GameCard: View {
    let game: Game

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                if game.state == .live { Circle().fill(.red).frame(width: 5, height: 5) }
                Text(Self.heading(game))
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(game.state == .live ? .white : .white.opacity(0.5))
                Spacer(minLength: 0)
                Text(game.league.short).font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white.opacity(0.3))
            }
            .lineLimit(1)
            TeamRow(team: game.first.team, score: score(game.first.score), dim: loses(game.first.score, game.second.score))
            TeamRow(team: game.second.team, score: score(game.second.score), dim: loses(game.second.score, game.first.score))
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .frame(width: 128)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func score(_ n: Int) -> Int? { game.state == .upcoming || (game.state == .over && !game.completed) ? nil : n }
    private func loses(_ mine: Int, _ theirs: Int) -> Bool { game.state == .over && game.completed && mine < theirs }

    /// "7:30 PM" today, "Sat 12:30" this week, "Jan 2 9:00 PM" after that, otherwise the clock or result.
    static func heading(_ game: Game, now: Date = .now) -> String {
        guard game.status.isEmpty else { return game.status }
        let time = game.start.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(game.start, inSameDayAs: now) ? time
            : game.start.timeIntervalSince(now) < 6 * 86400 ? game.start.formatted(.dateTime.weekday(.abbreviated)) + " " + time
            : game.start.formatted(.dateTime.day().month(.abbreviated)) + " " + time
    }
}

private struct TeamRow: View {
    let team: Team
    let score: Int?
    let dim: Bool
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var scores: ScoresService
    @State private var hovering = false

    var body: some View {
        let starred = settings.starredTeams.contains(team.id)
        HStack(spacing: 5) {
            TeamLogo(team: team, size: 18)
            Text(team.abbreviation).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Button { scores.toggleStar(team) } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(starred ? .yellow : .white.opacity(hovering ? 0.8 : 0.25))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(starred ? "Stop following \(team.name)" : "Follow \(team.name) beside the notch")
            Spacer(minLength: 0)
            if let score { ScoreText(value: score) }
        }
        .opacity(dim ? 0.5 : 1)
        .frame(height: 22)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

// MARK: - Settings

struct ScoresSection: View {
    @EnvironmentObject var settings: AppSettings
    @ObservedObject var scores: ScoresService

    var body: some View {
        Section {
            Toggle(isOn: $settings.scoresEnabled) { Label("Live scores", systemImage: "sportscourt") }
            if settings.scoresEnabled {
                Toggle("Show live games beside the notch instead of music and timers", isOn: $settings.scoresBesideNotch)
                Toggle("Alerts for goals, breaks and final scores", isOn: $settings.scoreAlerts)
                Toggle("NBA", isOn: $settings.scoresNBA)
                if settings.scoresNBA { teams(.nba) }
                Toggle("Premier League", isOn: $settings.scoresPremierLeague)
                if settings.scoresPremierLeague { teams(.premierLeague) }
                Toggle("La Liga", isOn: $settings.scoresLaLiga)
                if settings.scoresLaLiga { teams(.laLiga) }
                Toggle("Champions League", isOn: $settings.scoresChampionsLeague)
                if settings.scoresChampionsLeague { teams(.championsLeague) }
            }
        } header: {
            Text("Scores")
        } footer: {
            Text("Only starred teams appear beside the notch; a starred club counts in every competition. Scores come from ESPN's unofficial feed, which is asked for whole leagues, never for the teams you star.")
        }
        .onAppear { if settings.scoresEnabled { scores.loadTeams() } }
        .onChange(of: settings.scoresEnabled) { _, on in if on { scores.loadTeams() } }
    }

    private func teams(_ league: League) -> some View {
        let count = scores.teams[league]?.filter { settings.starredTeams.contains($0.id) }.count ?? 0
        return DisclosureGroup("\(league.short) teams" + (count > 0 ? " · \(count) starred" : "")) {
            if let list = scores.teams[league] {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    ForEach(list) { team in
                        Toggle(team.name, isOn: Binding(get: { settings.starredTeams.contains(team.id) }, set: { _ in scores.toggleStar(team) }))
                            .toggleStyle(.checkbox)
                    }
                }
            } else {
                Text("Loading teams…").foregroundStyle(.secondary)
            }
        }
    }
}
