import SwiftUI
import EventKit
import UniformTypeIdentifiers

/// False while the island is hidden (full-screen app, or hidden from the menu). Animated pieces
/// pause so a hidden island costs no CPU.
private struct IslandAnimatingKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var islandAnimating: Bool {
        get { self[IslandAnimatingKey.self] }
        set { self[IslandAnimatingKey.self] = newValue }
    }
}

struct NotchRootView: View {
    @ObservedObject var vm: NotchViewModel
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var media: NowPlayingService
    @EnvironmentObject var timer: TimerService
    @EnvironmentObject var shelf: ShelfStore
    @EnvironmentObject var scores: ScoresService

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Opening has a little life in it; closing settles straight back into the notch without
    /// bouncing past it. With Reduce Motion, both are short fades.
    private func motion(opening: Bool) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.18) }
        return opening ? .spring(response: 0.36, dampingFraction: 0.8) : .spring(response: 0.3, dampingFraction: 1)
    }

    /// Side content slides out from behind the notch, and back.
    private var emerge: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6))
    }

    private var unfold: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.8, anchor: .top)).animation(motion(opening: true).delay(0.03)),
            removal: .opacity.combined(with: .scale(scale: 0.8, anchor: .top)).animation(.easeOut(duration: 0.14)))
    }

    var body: some View {
        let layout = vm.layout()
        let shape = NotchShape(topRadius: layout.topRadius, bottomRadius: layout.bottomRadius)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                shape
                    .fill(Color.black)
                    .shadow(color: .black.opacity(vm.isExpanded ? 0.4 : 0), radius: vm.isExpanded ? 12 : 0, y: vm.isExpanded ? 5 : 0)

                content(layout)
                    .padding(.horizontal, layout.topRadius)
                    .frame(width: layout.size.width + layout.topRadius * 2, height: layout.size.height, alignment: .top)
                    .clipShape(shape)

                if vm.dropTargeted {
                    shape
                        .stroke(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .padding(1)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: layout.size.width + layout.topRadius * 2, height: layout.size.height)
            .opacity(layout.visible ? 1 : 0)
            // Coming back: it's visible almost at once (fast fade/scale), starts softly blurred,
            // and the blur clears gently. Stepping aside: everything is quick so it never lingers
            // over a full-screen app.
            .blur(radius: vm.revealed || reduceMotion ? 0 : 16)
            .animation(vm.revealed ? .easeOut(duration: 0.6) : .easeIn(duration: 0.12), value: vm.revealed)
            .opacity(vm.revealed ? 1 : 0)
            .scaleEffect(vm.revealed || reduceMotion ? 1 : 0.94, anchor: .top)
            .animation(vm.revealed ? .spring(response: 0.3, dampingFraction: 0.9) : .easeIn(duration: 0.12),
                       value: vm.revealed)
            .contentShape(shape)
            .simultaneousGesture(TapGesture().onEnded { if !vm.isExpanded { vm.expand() } })
            .onDrop(of: [.fileURL], isTargeted: Binding(
                get: { vm.dropTargeted },
                set: { targeted in
                    if targeted, !vm.dropTargeted, settings.shelfEnabled { Haptics.play(.alignment) }
                    vm.dropTargeted = targeted
                    if targeted && settings.shelfEnabled { vm.expand(to: .shelf) }
                }), perform: handleDrop)

            Spacer(minLength: 0)
        }
        .offset(x: vm.centerNudge)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(motion(opening: layout.mode != .idle), value: layout)
        .animation(motion(opening: true), value: vm.tab)
        .environment(\.islandAnimating, vm.revealed)
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func content(_ layout: NotchLayout) -> some View {
        switch layout.mode {
        case .expanded:
            ExpandedView(vm: vm)
                .transition(unfold)
        case .idle:
            Color.clear
        case .media:
            let withTimer = settings.timerEnabled && timer.isActive
            // Music and a timer at once: countdown and waveform side by side on the right, with the
            // island kept at its music-only size. Without a hardware notch the middle of the island
            // is free, so the pair can extend into it; with a notch the countdown shrinks to fit.
            let tight = vm.hasPhysicalNotch
            SideActivity(notchWidth: vm.notchSize.width, height: layout.size.height,
                         centerGap: withTimer && !tight ? 24 : nil) {
                ArtworkThumb(size: vm.notchSize.height - 12, corner: 5)
                    // A new song's cover pops in over the last one.
                    .id(media.info?.title)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
                    .animation(motion(opening: true), value: media.info?.title)
            } trailing: {
                HStack(spacing: withTimer && tight ? 3 : 6) {
                    if withTimer {
                        TimerCountdown(compact: false, shrinkToFit: tight)
                            .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .trailing)))
                    }
                    mediaIndicator(compact: withTimer && tight)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: withTimer)
            .transition(emerge)
        case .timer:
            SideActivity(notchWidth: vm.notchSize.width, height: layout.size.height) {
                Image(systemName: timer.symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(timer.tint)
            } trailing: {
                TimerCountdown(compact: false)
            }
            .transition(emerge)
        case .meeting:
            if let event = vm.calendar?.meetingAlert {
                MeetingActivity(event: event, notchWidth: vm.notchSize.width, height: layout.size.height,
                                roomy: !vm.hasPhysicalNotch)
                    .transition(emerge)
            }
        case .download:
            if let downloads = vm.downloads {
                DownloadActivity(downloads: downloads, notchWidth: vm.notchSize.width, height: layout.size.height,
                                 roomy: !vm.hasPhysicalNotch)
                    .transition(emerge)
            }
        case .score:
            if let game = scores.featured {
                // When several starred teams play, one game rolls up and the next rolls in.
                ZStack {
                    ScoreActivity(game: game, notchWidth: vm.notchSize.width, height: layout.size.height)
                        .id(game.id)
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)))
                }
                .animation(reduceMotion ? .easeInOut(duration: 0.18) : .spring(response: 0.5, dampingFraction: 0.85), value: game.id)
                .transition(emerge)
            }
        case .hud(.score(let game, let moment)):
            ScoreAlert(game: game, moment: moment, notchWidth: vm.notchSize.width, height: layout.size.height)
                .id("\(game.id) \(game.homeScore)-\(game.awayScore) \(game.status)")
                .transition(emerge)
        case .hud(let kind):
            HUDActivity(kind: kind, notchWidth: vm.notchSize.width, height: layout.size.height)
                .transition(emerge)
        }
    }

    /// Waveform while playing; a still pause glyph while the paused track lingers.
    /// `compact` is the slimmer version that fits beside the cover art.
    @ViewBuilder private func mediaIndicator(compact: Bool) -> some View {
        if !media.isPlaying {
            Image(systemName: "pause.fill")
                .font(.system(size: compact ? 9 : 11, weight: .bold))
                .foregroundStyle(media.accent.opacity(0.75))
        } else if settings.showVisualizer {
            AudioBars(color: media.accent, playing: media.isPlaying, barCount: compact ? 3 : 4,
                      maxHeight: compact ? 12 : 14, barWidth: compact ? 2 : 3, spacing: compact ? 1.5 : 2)
        } else {
            Image(systemName: "waveform").font(.system(size: compact ? 10 : 12, weight: .bold)).foregroundStyle(media.accent)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard settings.shelfEnabled else { return false }
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers where p.canLoadObject(ofClass: NSURL.self) {
            group.enter()
            _ = p.loadObject(ofClass: NSURL.self) { obj, _ in
                if let url = obj as? URL { DispatchQueue.main.async { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty else { return }
            shelf.add(urls)
            Haptics.play(.levelChange)
            vm.expand(to: .shelf)
        }
        return true
    }
}

/// Content that sits on either side of the hardware notch.
struct SideActivity<Leading: View, Trailing: View>: View {
    let notchWidth: CGFloat
    let height: CGFloat
    /// Space kept clear in the middle. Defaults to the notch width; Macs without a hardware notch
    /// can pass less so content may use the middle of the island without making it wider.
    var centerGap: CGFloat? = nil
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 7)
            // The full notch: anything under it would be hidden by the hardware.
            Color.clear.frame(width: centerGap ?? notchWidth)
            trailing.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 8).padding(.leading, 2)
        }
        .frame(height: height)
    }
}

struct HUDActivity: View {
    let kind: HUDKind
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        SideActivity(notchWidth: notchWidth, height: height) {
            glyph
        } trailing: {
            trailing
        }
    }

    private func airDropText(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(color).lineLimit(1)
    }

    /// The animated symbol on the left.
    @ViewBuilder private var glyph: some View {
        switch kind {
        case .brightness(let level): SunGlyph(level: level)
        case .volume(let level, let muted):
            // The waves fill in and out with the level.
            Image(systemName: muted || level == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(level))
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .animation(.easeOut(duration: 0.2), value: level)
        case .power(let level, let plugged): ChargeGlyph(level: level, pluggedIn: plugged).id(plugged)
        case .lowBattery(let level): ChargeGlyph(level: level, pluggedIn: false).id("low")
        case .airDrop(let event): AirDropGlyph(event: event)
        case .timerDone: PopSymbol(name: symbol, tint: tint, times: 3)
        default: PopSymbol(name: symbol, tint: tint).id(symbol)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch kind {
        case .volume(let level, let muted):
            LevelBar(level: muted ? 0 : level)
        case .brightness(let level):
            LevelBar(level: level, tint: Color(red: 1, green: 0.9, blue: 0.55))
        case .airDrop(let event):
            switch event {
            case .sending: airDropText("AirDrop", .white)
            case .sent: airDropText("Sent", .blue)
            case .failed: airDropText("Not sent", .red)
            case .received(let name, let count):
                VStack(alignment: .trailing, spacing: 0) {
                    Text(count > 1 ? "\(count) items" : name).font(.system(size: 10, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Text("Received").font(.system(size: 9, weight: .medium)).foregroundStyle(.blue)
                }
            }
        case .power(let level, let plugged):
            Text("\(level)%").font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(plugged ? .green : .white)
        case .lowBattery(let level):
            Text("\(level)%").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.red)
        case .bluetooth(let name, let connected, _):
            VStack(alignment: .trailing, spacing: 0) {
                Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                Text(connected ? "Connected" : "Disconnected")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(connected ? .green : .secondary)
            }
        case .timerDone:
            Text("Done").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.orange)
        case .shelf(let count):
            Text("+\(count)").font(.system(size: 12, weight: .semibold, design: .rounded)).foregroundStyle(.blue)
        case .downloadDone(let name):
            VStack(alignment: .trailing, spacing: 0) {
                Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text("Downloaded").font(.system(size: 9, weight: .medium)).foregroundStyle(.green)
            }
        case .pomodoro(let phase):
            Text(phase.title).font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
        case .capture(let camera, let mic):
            Text(camera || mic ? "In use" : "Off").font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(tint).lineLimit(1)
        case .score: EmptyView()   // drawn by ScoreAlert
        }
    }

    private var symbol: String {
        switch kind {
        case .volume, .brightness, .airDrop, .power, .lowBattery, .score: return ""   // drawn by their own glyphs
        case .bluetooth(_, _, let symbol): return symbol
        case .timerDone: return "timer"
        case .shelf: return "tray.and.arrow.down.fill"
        case .downloadDone: return "checkmark.circle.fill"
        case .pomodoro(let phase): return phase.symbol
        case .capture(let camera, let mic): return camera ? "video.fill" : mic ? "mic.fill" : "video.slash.fill"
        }
    }

    private var tint: Color {
        switch kind {
        case .power(_, let plugged): return plugged ? .green : .white
        case .lowBattery: return .red
        case .timerDone: return .orange
        case .shelf: return .blue
        case .downloadDone: return .green
        // The same colours as macOS's own camera and microphone dots.
        case .capture(let camera, let mic): return camera ? .green : mic ? .orange : .white.opacity(0.6)
        case .pomodoro(let phase):
            return phase.isBreak ? Color(red: 0.32, green: 0.86, blue: 0.56) : Color(red: 1, green: 0.4, blue: 0.33)
        default: return .white
        }
    }
}

struct ArtworkThumb: View {
    @EnvironmentObject var media: NowPlayingService
    var size: CGFloat
    var corner: CGFloat

    var body: some View {
        Group {
            if let art = media.artwork {
                Image(nsImage: art).resizable().aspectRatio(contentMode: media.artworkIsAppIcon ? .fit : .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [.pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Snapshot rendering can't draw AppKit views, so it asks for still SwiftUI bars instead.
private struct StaticBarsKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var staticBars: Bool {
        get { self[StaticBarsKey.self] }
        set { self[StaticBarsKey.self] = newValue }
    }
}

/// Animated equaliser bars tinted with the artwork colour.
///
/// The bars are Core Animation layers with repeating animations, so the window server animates
/// them on its own — Islet does no per-frame work. They animate a scale *transform*, not their
/// height: changing a layer's bounds made SwiftUI re-render the whole island every frame (~13% CPU),
/// while a transform is pure compositing (~1%). They stop whenever music pauses or the island hides.
struct AudioBars: View {
    var color: Color
    var playing: Bool
    var barCount = 4
    var maxHeight: CGFloat = 14
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2
    @Environment(\.islandAnimating) private var animating
    @Environment(\.staticBars) private var staticBars
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * spacing
        Group {
            if staticBars || reduceMotion {
                HStack(spacing: spacing) {
                    ForEach(0..<barCount, id: \.self) { i in
                        Capsule().fill(color).frame(width: barWidth, height: maxHeight * [0.5, 0.95, 0.65, 0.4][i % 4])
                    }
                }
            } else {
                LayerBars(color: NSColor(color), count: barCount, barWidth: barWidth, spacing: spacing,
                          maxHeight: maxHeight, animating: playing && animating)
            }
        }
        .frame(width: width, height: maxHeight)
    }
}

private struct LayerBars: NSViewRepresentable {
    let color: NSColor
    let count: Int
    let barWidth: CGFloat
    let spacing: CGFloat
    let maxHeight: CGFloat
    let animating: Bool

    func makeNSView(context: Context) -> LayerBarsView { LayerBarsView() }

    func updateNSView(_ view: LayerBarsView, context: Context) {
        view.update(color: color, count: count, barWidth: barWidth, spacing: spacing,
                    maxHeight: maxHeight, animating: animating)
    }
}

final class LayerBarsView: NSView {
    private var bars: [CALayer] = []
    private var geometry: [CGFloat] = []
    private var maxHeight: CGFloat = 14
    private var animating = false
    // Different periods per bar so the motion never visibly repeats in lockstep.
    private let periods: [CFTimeInterval] = [0.41, 0.29, 0.36, 0.26, 0.33]

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(color: NSColor, count: Int, barWidth: CGFloat, spacing: CGFloat, maxHeight: CGFloat, animating: Bool) {
        let newGeometry = [CGFloat(count), barWidth, spacing, maxHeight]
        var rebuilt = false
        if newGeometry != geometry {
            geometry = newGeometry
            self.maxHeight = maxHeight
            bars.forEach { $0.removeFromSuperlayer() }
            bars = (0..<count).map { _ in
                let bar = CALayer()
                bar.cornerRadius = barWidth / 2
                bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: maxHeight)
                bar.transform = CATransform3DMakeScale(1, 0.22, 1)
                layer?.addSublayer(bar)
                return bar
            }
            positionBars()
            rebuilt = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
        if rebuilt || animating != self.animating {
            self.animating = animating
            animating ? start() : stop()
        }
    }

    override func layout() {
        super.layout()
        positionBars()
    }

    private func positionBars() {
        guard geometry.count == 4 else { return }
        let barWidth = geometry[1], spacing = geometry[2]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            bar.position = CGPoint(x: CGFloat(i) * (barWidth + spacing) + barWidth / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    private func start() {
        let now = CACurrentMediaTime()
        for (i, bar) in bars.enumerated() {
            let a = CABasicAnimation(keyPath: "transform.scale.y")
            a.fromValue = 0.28
            a.toValue = 1.0
            a.duration = periods[i % periods.count]
            a.autoreverses = true
            a.repeatCount = .infinity
            // Smooth enough for bars this small, at half the display's work.
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.beginTime = now - Double(i) * 0.13
            bar.add(a, forKey: "bounce")
        }
    }

    private func stop() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        for bar in bars {
            bar.removeAnimation(forKey: "bounce")
            bar.transform = CATransform3DMakeScale(1, 0.22, 1)
        }
        CATransaction.commit()
    }
}

/// Orange countdown used beside the notch. Dimmed while the timer is paused.
struct TimerCountdown: View {
    @EnvironmentObject var timer: TimerService
    var compact: Bool
    /// Shrink the digits to fit a narrow slot instead of growing past it.
    var shrinkToFit = false

    var body: some View {
        HStack(spacing: 3) {
            if compact {
                Image(systemName: timer.isRunning ? timer.symbol : "pause.fill")
                    .font(.system(size: 9, weight: .bold))
            }
            Text(timer.remaining.clockString)
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .minimumScaleFactor(shrinkToFit ? 0.45 : 1)
                .contentTransition(.numericText(countsDown: true))
                .animation(.default, value: timer.remaining)
        }
        .foregroundStyle(timer.tint.opacity(timer.isRunning ? 1 : 0.55))
        .lineLimit(1)
        .fixedSize(horizontal: !shrinkToFit, vertical: false)
    }
}

// MARK: - Meeting & download activities

/// "Standup · in 5m" beside the notch. Without a hardware notch the title can use the middle.
struct MeetingActivity: View {
    let event: EKEvent
    let notchWidth: CGFloat
    let height: CGFloat
    let roomy: Bool

    var body: some View {
        let color = Color(cgColor: event.calendar?.cgColor ?? CGColor(gray: 0.7, alpha: 1))
        SideActivity(notchWidth: notchWidth, height: height, centerGap: roomy ? 24 : nil) {
            HStack(spacing: 5) {
                Image(systemName: event.meetingURL != nil ? "video.fill" : "calendar")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(color)
                if roomy {
                    Text(event.title ?? "Meeting")
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                }
            }
        } trailing: {
            TimelineView(.periodic(from: .now, by: 10)) { ctx in
                let minutes = Int(ceil(event.startDate.timeIntervalSince(ctx.date) / 60))
                Text(minutes > 0 ? "in \(minutes)m" : "Now")
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(minutes > 0 ? color : .green)
            }
        }
    }
}

/// Progress ring + percentage while something downloads.
struct DownloadActivity: View {
    @ObservedObject var downloads: DownloadService
    let notchWidth: CGFloat
    let height: CGFloat
    let roomy: Bool

    var body: some View {
        let fraction = downloads.overallFraction
        SideActivity(notchWidth: notchWidth, height: height, centerGap: roomy ? 24 : nil) {
            HStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.2), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: fraction < 0 ? 0.25 : max(0.02, fraction))
                        .stroke(Color.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.3), value: fraction)
                    Image(systemName: "arrow.down").font(.system(size: 7, weight: .black)).foregroundStyle(.blue)
                }
                .frame(width: 16, height: 16)
                if roomy {
                    Text(downloads.items.count > 1 ? "\(downloads.items.count) downloads" : (downloads.items.first?.name ?? "Downloading"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        } trailing: {
            Text(fraction < 0 ? "…" : "\(Int(fraction * 100))%")
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.blue)
        }
    }
}
