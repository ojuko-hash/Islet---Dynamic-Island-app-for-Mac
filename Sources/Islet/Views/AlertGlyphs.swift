import SwiftUI

// Small animated symbols for the alerts. Each plays once when its alert appears, or follows the
// value it shows; nothing keeps running afterwards. With Reduce Motion they appear in their final
// state.

/// A symbol that hops once (or a few times) as its alert arrives.
struct PopSymbol: View {
    let name: String
    let tint: Color
    var times = 1
    @State private var popped = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, options: .repeat(times), value: popped)
            .task {
                guard !reduceMotion else { return }
                try? await Task.sleep(for: .milliseconds(180))   // let the island open first
                popped = true
            }
    }
}

/// A sun whose rays grow and turn as the display gets brighter, and draw in as it dims.
struct SunGlyph: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let l = CGFloat(min(max(level, 0), 1))
        ZStack {
            Circle().frame(width: 5.5 + 2 * l, height: 5.5 + 2 * l)
            ForEach(0..<8, id: \.self) { i in
                Capsule()
                    .frame(width: 1.6, height: 1.6 + 2.6 * l)
                    .offset(y: -(5.2 + 2.2 * l))
                    .rotationEffect(.degrees(Double(i) * 45))
            }
            .opacity(0.35 + 0.65 * Double(l))
        }
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(l) * 90))
        .foregroundStyle(Color(red: 1, green: 0.84 + 0.1 * Double(1 - l), blue: 0.35 + 0.5 * Double(1 - l)))
        .frame(width: 19, height: 19)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.65), value: level)
    }
}

/// Level bar for volume and brightness. It gives slightly when it reaches either end.
struct LevelBar: View {
    let level: Float
    var tint: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let l = CGFloat(min(max(level, 0), 1))
        let end = l > 0.999 ? 1 : l < 0.001 ? -1 : 0
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.2))
            Capsule().fill(tint).frame(width: 44 * l)
        }
        .frame(width: 44, height: 5)
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: level)
        .phaseAnimator([CGFloat(1), reduceMotion || end == 0 ? 1 : 1.5, 1], trigger: end) { bar, stretch in
            bar.scaleEffect(x: 1 + (stretch - 1) * 0.12, y: stretch, anchor: end >= 0 ? .leading : .trailing)
        } animation: { _ in .spring(response: 0.2, dampingFraction: 0.5) }
    }
}

/// A battery that fills up to its level when the charger goes in.
struct ChargeGlyph: View {
    let level: Int
    let pluggedIn: Bool
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.staticBars) private var still

    var body: some View {
        let low = !pluggedIn && level <= 20
        let tint: Color = pluggedIn ? .green : low ? .red : .white
        let filled = shown || reduceMotion || still
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5).stroke(Color.white.opacity(0.45), lineWidth: 1)
                RoundedRectangle(cornerRadius: 2).fill(tint)
                    .frame(width: filled ? max(2, 18 * CGFloat(level) / 100) : pluggedIn ? 0 : 18, height: 7)
                    .padding(.leading, 2)
                if pluggedIn {
                    Image(systemName: "bolt.fill").font(.system(size: 9, weight: .black)).foregroundStyle(.white)
                        .shadow(color: .black, radius: 1)
                        .scaleEffect(filled ? 1 : 0.2).opacity(filled ? 1 : 0)
                        .frame(width: 22)
                }
            }
            .frame(width: 22, height: 11)
            Capsule().fill(Color.white.opacity(0.45)).frame(width: 1.5, height: 4)
        }
        // Low battery blinks twice.
        .phaseAnimator(low && !reduceMotion && !still ? [1, 0.3, 1, 0.3, 1] : [1.0], trigger: shown) { view, opacity in
            view.opacity(opacity)
        } animation: { _ in .easeInOut(duration: 0.28) }
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.spring(response: 0.7, dampingFraction: 0.75)) { shown = true }
        }
    }
}

/// One disc of the AirDrop logo, with the wedge cut out of the bottom.
struct AirDropDisc: Shape {
    func path(in rect: CGRect) -> Path {
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.move(to: centre)
        p.addArc(center: centre, radius: rect.width / 2, startAngle: .degrees(90 + 32), endAngle: .degrees(90 - 32), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// The AirDrop logo, drawn to the proportions of macOS's icon because there is no system symbol for
/// it. Sending: the rings spread from the dot, over and over. Received: they close in on it. Either
/// way it ends as the whole logo, with a small pulse once the transfer is done.
struct AirDropGlyph: View {
    let event: AirDropService.Event
    /// How many parts of the logo have appeared (3 = all).
    @State private var step = 0
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.staticBars) private var still

    var body: some View {
        let tint: Color = event == .failed ? .red : Color(red: 0.16, green: 0.56, blue: 1)
        ZStack {
            disc(size: 21, order: inward ? 1 : 3).foregroundStyle(tint.opacity(0.45))
            disc(size: 13.5, order: 2).foregroundStyle(tint)
            Circle().fill(.white).frame(width: 5.5, height: 5.5)
                .scaleEffect(shows(inward ? 3 : 1) ? 1 : 0.1)
                .opacity(shows(inward ? 3 : 1) ? 1 : 0)
        }
        .frame(width: 21, height: 21)
        .scaleEffect(pulse ? 1.18 : 1)
        .task(id: event) { await play() }
    }

    private var inward: Bool { if case .received = event { true } else { false } }
    private func shows(_ order: Int) -> Bool { reduceMotion || still || step >= order }

    private func disc(size: CGFloat, order: Int) -> some View {
        AirDropDisc()
            .frame(width: size, height: size)
            .scaleEffect(shows(order) ? 1 : inward ? 1.45 : 0.35)
            .opacity(shows(order) ? 1 : 0)
    }

    /// Cancelled by SwiftUI as soon as the alert goes away.
    private func play() async {
        guard !reduceMotion, !still else { return }
        func rest(_ ms: Int) async -> Bool {
            do { try await Task.sleep(for: .milliseconds(ms)); return true } catch { return false }
        }
        switch event {
        case .sending:
            for round in 0..<4 {
                if round > 0 { withAnimation(.easeIn(duration: 0.2)) { step = 1 } } else { step = 1 }
                guard await rest(240) else { return }
                for next in 2...3 {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { step = next }
                    guard await rest(200) else { return }
                }
                guard await rest(420) else { return }
            }
        case .received:
            step = 0
            guard await rest(150) else { return }
            for next in 1...3 {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { step = next }
                guard await rest(210) else { return }
            }
            await finish()
        case .sent, .failed:
            step = 3
            guard await rest(150) else { return }
            await finish()
        }
    }

    private func finish() async {
        withAnimation(.easeOut(duration: 0.14)) { pulse = true }
        try? await Task.sleep(for: .milliseconds(140))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.45)) { pulse = false }
    }
}
