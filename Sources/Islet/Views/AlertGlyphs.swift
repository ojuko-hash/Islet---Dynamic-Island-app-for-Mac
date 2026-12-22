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

/// AirDrop's rings: they spread out while sending and close in on arrival, then a tick (or cross).
struct AirDropGlyph: View {
    let event: AirDropService.Event
    @State private var moving = false
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.staticBars) private var still

    var body: some View {
        let done = settled || reduceMotion || still
        ZStack {
            if event == .sending || !done {
                ForEach(0..<3, id: \.self) { i in
                    Circle().stroke(Color.blue, lineWidth: 1.5)
                        .frame(width: 20, height: 20)
                        .scaleEffect(ring(i))
                        .opacity(done && event == .sending ? 0.9 - Double(i) * 0.25 : moving == inward ? 0.95 : 0)
                        .animation(reduceMotion ? nil
                                   : .easeOut(duration: 0.9).repeatCount(event == .sending ? 4 : 1, autoreverses: false)
                                       .delay(Double(i) * 0.22), value: moving)
                }
                Circle().fill(Color.blue).frame(width: 4, height: 4)
            } else {
                Image(systemName: event == .failed ? "xmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(event == .failed ? .red : .blue)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .frame(width: 20, height: 20)
        .task(id: event) {
            guard !reduceMotion, !still else { return }
            moving = false; settled = false
            try? await Task.sleep(for: .milliseconds(120))
            moving = true
            guard event != .sending else { return }
            try? await Task.sleep(for: .milliseconds(event == .sent || event == .failed ? 250 : 900))
            withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) { settled = true }
        }
    }

    private var inward: Bool { if case .received = event { true } else { false } }

    private func ring(_ i: Int) -> CGFloat {
        if reduceMotion || still { return 0.4 + 0.3 * CGFloat(i) }
        return moving == inward ? 0.2 : 1
    }
}
