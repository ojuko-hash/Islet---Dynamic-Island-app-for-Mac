import SwiftUI

struct ExpandedView: View {
    @ObservedObject var vm: NotchViewModel
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var battery: BatteryService

    var body: some View {
        VStack(spacing: 0) {
            header
                .frame(height: vm.notchSize.height)
            Group {
                switch vm.tab {
                case .home: HomeTab(vm: vm)
                case .shelf: ShelfTab(vm: vm)
                case .clipboard: ClipboardTab()
                case .timer: TimerTab()
                case .mirror: MirrorTab()
                case .scores: ScoresTab()
                }
            }
            .id(vm.tab)
            .transition(.opacity.combined(with: .offset(y: 6)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 12)
        }
        .foregroundStyle(.white)
    }

    private var header: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(vm.availableTabs) { tab in
                    Button { vm.tab = tab } label: {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(vm.tab == tab ? .white : .white.opacity(0.45))
                    }
                    .buttonStyle(IslandButtonStyle(size: 24, filled: vm.tab == tab))
                    .help(tab.title)
                }
            }
            Spacer(minLength: vm.notchSize.width + 4)
            HStack(spacing: 2) {
                if settings.weatherEnabled { WeatherChip() }
                if battery.hasBattery {
                    BatteryBadge(level: battery.level, charging: battery.isCharging || battery.isPluggedIn)
                }
                Button { vm.pinned.toggle() } label: {
                    Image(systemName: vm.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(vm.pinned ? .yellow : .white.opacity(0.6))
                        .rotationEffect(.degrees(45))
                }
                .buttonStyle(IslandButtonStyle(size: 24))
                .help(vm.pinned ? "Unpin" : "Keep open")
                Button { (NSApp.delegate as? AppDelegate)?.showSettings() } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .buttonStyle(IslandButtonStyle(size: 24))
                .help("Settings")
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 1)
    }
}

struct BatteryBadge: View {
    let level: Int
    let charging: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text("\(level)%")
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.5), lineWidth: 1)
                    .frame(width: 22, height: 11)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(fill)
                    .frame(width: max(2, 18 * CGFloat(level) / 100), height: 7)
                    .padding(.leading, 2)
                if charging {
                    Image(systemName: "bolt.fill").font(.system(size: 7, weight: .black))
                        .foregroundStyle(.white).frame(width: 22)
                }
            }
        }
    }

    private var fill: Color {
        if charging { return .green }
        if level <= 20 { return .red }
        return .white
    }
}

/// "☀️ 24°" in the island's top bar. Hover for place, conditions and today's high/low.
struct WeatherChip: View {
    @EnvironmentObject var weather: WeatherService

    var body: some View {
        Group {
            if let w = weather.conditions {
                HStack(spacing: 4) {
                    Image(systemName: w.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 12))
                    Text(w.temperatureText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                }
                .help([w.place, w.summary, w.rangeText].filter { !$0.isEmpty }.joined(separator: " · "))
            } else if let problem = weather.problem {
                Image(systemName: "cloud.slash")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                    .help(problem)
            }
        }
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onTapGesture { weather.refresh(force: true) }
        .onAppear { weather.refresh() }
    }
}
