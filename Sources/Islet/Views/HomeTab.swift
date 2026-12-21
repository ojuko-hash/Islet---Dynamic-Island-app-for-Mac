import SwiftUI
import EventKit

struct HomeTab: View {
    @ObservedObject var vm: NotchViewModel
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        HStack(spacing: 12) {
            if settings.mediaEnabled {
                MediaPlayerCard(onTimerTap: { vm.tab = .timer }).frame(maxWidth: .infinity)
            }
            if settings.mediaEnabled && settings.calendarEnabled {
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 6)
            }
            if settings.calendarEnabled {
                CalendarCard().frame(width: settings.mediaEnabled ? 190 : nil)
                    .frame(maxWidth: settings.mediaEnabled ? nil : .infinity)
            }
            if !settings.mediaEnabled && !settings.calendarEnabled {
                Text("Enable Media or Calendar in Settings")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Media

struct MediaPlayerCard: View {
    var onTimerTap: () -> Void = {}
    @EnvironmentObject var media: NowPlayingService
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var timer: TimerService

    var body: some View {
        if let info = media.info {
            HStack(spacing: 12) {
                Button { media.openSourceApp() } label: {
                    ArtworkThumb(size: 76, corner: 12)
                        .shadow(color: media.accent.opacity(0.45), radius: 9)
                }
                .buttonStyle(.plain)
                .help("Open player")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text(info.artist.isEmpty ? info.album : info.artist)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        HStack(spacing: 8) {
                            if settings.timerEnabled && timer.isActive {
                                Button(action: onTimerTap) {
                                    TimerCountdown(compact: true)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                                }
                                .buttonStyle(.plain)
                                .help("Open timer")
                            }
                            AudioBars(color: media.accent, playing: info.isPlaying, maxHeight: 13)
                        }
                        .padding(.top, 2)
                    }
                    Spacer(minLength: 0)
                    Scrubber(info: info, tint: media.accent) { media.seek(to: $0) }
                    HStack(spacing: 10) {
                        Spacer()
                        Button { media.previous() } label: {
                            Image(systemName: "backward.fill").font(.system(size: 13))
                        }.buttonStyle(IslandButtonStyle(size: 28))
                        Button { media.togglePlayPause() } label: {
                            Image(systemName: info.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 18))
                                .contentTransition(.symbolEffect(.replace))
                        }.buttonStyle(IslandButtonStyle(size: 32))
                        Button { media.next() } label: {
                            Image(systemName: "forward.fill").font(.system(size: 13))
                        }.buttonStyle(IslandButtonStyle(size: 28))
                        Spacer()
                    }
                }
                .frame(height: 96)
            }
        } else {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.07))
                    .frame(width: 76, height: 76)
                    .overlay(Image(systemName: "music.note").font(.system(size: 26)).foregroundStyle(.white.opacity(0.3)))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing playing").font(.system(size: 13, weight: .semibold))
                    Text("Play something in Music, Spotify or your browser.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Music") {
                        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Music.app"),
                                                           configuration: .init())
                    }
                    .buttonStyle(PillButtonStyle())
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct Scrubber: View {
    let info: NowPlayingInfo
    let tint: Color
    let onSeek: (Double) -> Void
    @State private var dragValue: Double?

    var body: some View {
        // Once a second while playing; still while paused.
        TimelineView(.animation(minimumInterval: 1, paused: !info.isPlaying)) { ctx in
            let elapsed = dragValue ?? info.elapsed(at: ctx.date)
            let fraction = info.duration > 0 ? min(1, elapsed / info.duration) : 0
            HStack(spacing: 8) {
                Text(elapsed.clockString).frame(width: 36, alignment: .leading)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.15))
                        Capsule().fill(tint).frame(width: geo.size.width * fraction)
                    }
                    .frame(height: dragValue == nil ? 5 : 8)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard info.duration > 0 else { return }
                            dragValue = min(max(0, v.location.x / geo.size.width), 1) * info.duration
                        }
                        .onEnded { _ in
                            if let d = dragValue { onSeek(d); Haptics.play(.alignment) }
                            dragValue = nil
                        })
                }
                .frame(height: 12)
                .animation(.easeOut(duration: 0.15), value: dragValue == nil)
                Text("-" + max(0, info.duration - elapsed).clockString).frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
    }
}

// MARK: - Calendar

struct CalendarCard: View {
    @EnvironmentObject var calendar: CalendarService
    @EnvironmentObject var weather: WeatherService
    @EnvironmentObject var settings: AppSettings
    @State private var selected = Calendar.current.startOfDay(for: .now)
    private let cal = Calendar.current

    var body: some View {
        let _ = calendar.revision   // re-query when the calendar database changes
        let today = cal.startOfDay(for: .now)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text(selected.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if selected != today {
                    Button("Today") { selected = today }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.red)
                        .buttonStyle(.plain)
                        .padding(.trailing, 2)
                }
                Button { shiftWeek(-1) } label: {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(IslandButtonStyle(size: 18))
                .help("Previous week")
                Button { shiftWeek(1) } label: {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(IslandButtonStyle(size: 18))
                .help("Next week")
            }
            WeekStrip(selected: $selected, busyDays: calendar.authorized ? calendar.busyDays(inWeekOf: selected) : [])

            if calendar.authorized {
                let events = calendar.events(on: selected)
                HStack(spacing: 6) {
                    Text(dayTitle)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                        .textCase(.uppercase)
                    Spacer(minLength: 0)
                    if selected == today, settings.weatherEnabled, let w = weather.conditions {
                        Text("\(w.summary) · \(w.rangeText)")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
                if events.isEmpty {
                    Label(selected == today ? "No more events today" : "No events",
                          systemImage: "checkmark.circle")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(events, id: \.calendarItemIdentifier) { EventRow(event: $0) }
                        }
                    }
                }
            } else if calendar.status == .notDetermined {
                Button("Show my events") { calendar.requestAccess() }
                    .buttonStyle(PillButtonStyle(tint: .blue))
            } else {
                Text("Calendar access is off. Enable it in System Settings › Privacy › Calendars.")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.15), value: selected)
        .onAppear { calendar.reload() }
    }

    private var dayTitle: String {
        if cal.isDateInToday(selected) { return "Today" }
        if cal.isDateInTomorrow(selected) { return "Tomorrow" }
        if cal.isDateInYesterday(selected) { return "Yesterday" }
        return selected.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    private func shiftWeek(_ weeks: Int) {
        if let d = cal.date(byAdding: .weekOfYear, value: weeks, to: selected) { selected = cal.startOfDay(for: d) }
    }
}

struct WeekStrip: View {
    @Binding var selected: Date
    var busyDays: Set<Date>
    private let cal = Calendar.current

    var body: some View {
        let today = cal.startOfDay(for: .now)
        let weekStart = cal.dateInterval(of: .weekOfYear, for: selected)?.start ?? selected
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: weekStart) }
        HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                let isToday = day == today
                let isSelected = day == selected
                Button { selected = day } label: {
                    VStack(spacing: 1) {
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                        Text("\(cal.component(.day, from: day))")
                            .font(.system(size: 11, weight: isToday || isSelected ? .bold : .medium, design: .rounded))
                            .frame(width: 19, height: 19)
                            .background(Circle().fill(circleColor(isToday: isToday, isSelected: isSelected)))
                            .foregroundStyle(numberColor(day: day, today: today, isToday: isToday, isSelected: isSelected))
                        Circle()
                            .fill(busyDays.contains(day) ? Color.white.opacity(isSelected ? 0.9 : 0.5) : .clear)
                            .frame(width: 3, height: 3)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(day.formatted(date: .complete, time: .omitted))
            }
        }
    }

    private func circleColor(isToday: Bool, isSelected: Bool) -> Color {
        if isSelected { return isToday ? .red : .white }
        return .clear
    }

    private func numberColor(day: Date, today: Date, isToday: Bool, isSelected: Bool) -> Color {
        if isSelected { return isToday ? .white : .black }
        if isToday { return .red }
        return day < today ? .white.opacity(0.35) : .white
    }
}

struct EventRow: View {
    let event: EKEvent

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(cgColor: event.calendar?.cgColor ?? CGColor(gray: 0.6, alpha: 1)))
                .frame(width: 3, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title ?? "Event").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                Text(timeText).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 0)
            if let link = event.meetingURL, event.endDate > Date() {
                Button { NSWorkspace.shared.open(link) } label: {
                    Label("Join", systemImage: "video.fill").labelStyle(.titleAndIcon)
                }
                .buttonStyle(PillButtonStyle(tint: .green))
                .help(link.host ?? "Join meeting")
            }
        }
    }

    private var timeText: String {
        if event.isAllDay { return "All day" }
        let now = Date()
        if event.startDate <= now && event.endDate > now {
            return "Now · until " + event.endDate.formatted(date: .omitted, time: .shortened)
        }
        return event.startDate.formatted(date: .omitted, time: .shortened) + " – "
            + event.endDate.formatted(date: .omitted, time: .shortened)
    }
}
