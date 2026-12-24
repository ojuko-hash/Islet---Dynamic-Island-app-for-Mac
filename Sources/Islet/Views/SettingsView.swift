import SwiftUI

struct SettingsView: View {
    let scores: ScoresService
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black)
                        .frame(width: 46, height: 18)
                        .overlay(Capsule().fill(Color.green).frame(width: 6, height: 6).offset(x: 14))
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.25)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Islet").font(.title2.weight(.semibold))
                        Text("A Dynamic Island for your Mac's menu bar.").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("General") {
                Toggle("Launch at login", isOn: $settings.launchAtLogin)
                Toggle("Open when the pointer hovers over the notch", isOn: $settings.expandOnHover)
                if settings.expandOnHover {
                    LabeledContent("Hover delay") {
                        HStack {
                            Slider(value: $settings.hoverDelay, in: 0...0.8)
                            Text("\(settings.hoverDelay, specifier: "%.2f")s").monospacedDigit().frame(width: 44)
                        }
                    }
                }
                LabeledContent("Keep the last activity visible") {
                    HStack {
                        Slider(value: $settings.lingerSeconds, in: 0...30, step: 1)
                        Text(settings.lingerSeconds == 0 ? "Off" : "\(Int(settings.lingerSeconds))s")
                            .monospacedDigit().frame(width: 44)
                    }
                }
                Toggle("Haptic feedback", isOn: $settings.haptics)
                Toggle("Hide during full-screen browser videos", isOn: $settings.hideForVideo)
                Toggle("Hide the island when idle (Macs without a notch)", isOn: $settings.hideIdleNotch)
            }

            IslandSizeSection()

            Section("Widgets") {
                Toggle(isOn: $settings.mediaEnabled) { Label("Now Playing", systemImage: "music.note") }
                Toggle(isOn: $settings.showVisualizer) { Label("Animated visualizer", systemImage: "waveform") }
                    .disabled(!settings.mediaEnabled)
                Toggle(isOn: $settings.calendarEnabled) { Label("Calendar", systemImage: "calendar") }
                Toggle(isOn: $settings.shelfEnabled) { Label("File shelf & AirDrop", systemImage: "tray.full") }
                Toggle(isOn: $settings.clipboardEnabled) { Label("Clipboard history", systemImage: "doc.on.clipboard") }
                Toggle(isOn: $settings.clipboardImages) { Label("Include screenshots & copied images", systemImage: "photo.on.rectangle") }
                    .disabled(!settings.clipboardEnabled)
                Toggle(isOn: $settings.timerEnabled) { Label("Timer", systemImage: "timer") }
                Toggle(isOn: $settings.mirrorEnabled) { Label("Mirror (camera)", systemImage: "camera") }
            }

            Section {
                Toggle(isOn: $settings.meetingAlerts) { Label("Meeting alerts", systemImage: "video") }
                if settings.meetingAlerts {
                    LabeledContent("Show before a meeting") {
                        HStack {
                            Slider(value: $settings.meetingLeadMinutes, in: 1...30, step: 1)
                            Text("\(Int(settings.meetingLeadMinutes)) min").monospacedDigit().frame(width: 50)
                        }
                    }
                }
                Toggle(isOn: $settings.downloadsEnabled) { Label("Download progress", systemImage: "arrow.down.circle") }
                Toggle(isOn: $settings.downloadsToShelf) { Label("Add finished downloads to the Shelf", systemImage: "tray.and.arrow.down") }
                    .disabled(!settings.downloadsEnabled || !settings.shelfEnabled)
            } header: {
                Text("Meetings & downloads")
            } footer: {
                Text("Meeting alerts use your calendar; Join appears for Zoom, Google Meet, Teams, Webex and similar links.")
            }

            Section("Pomodoro") {
                Stepper("Focus: \(Int(settings.pomodoroFocus)) min", value: $settings.pomodoroFocus, in: 5...90, step: 5)
                Stepper("Short break: \(Int(settings.pomodoroShortBreak)) min", value: $settings.pomodoroShortBreak, in: 1...30)
                Stepper("Long break: \(Int(settings.pomodoroLongBreak)) min", value: $settings.pomodoroLongBreak, in: 5...60, step: 5)
                Stepper("Long break after \(Int(settings.pomodoroRounds)) sessions", value: $settings.pomodoroRounds, in: 2...8)
                Toggle("Start the next phase automatically", isOn: $settings.pomodoroAutoStart)
            }

            Section {
                Toggle(isOn: $settings.weatherEnabled) { Label("Weather", systemImage: "cloud.sun") }
                if settings.weatherEnabled {
                    TextField("City", text: $settings.weatherCity, prompt: Text("Use my location"))
                    Picker("Units", selection: $settings.weatherUnit) {
                        Text("Automatic").tag("auto")
                        Text("°C").tag("c")
                        Text("°F").tag("f")
                    }
                }
            } header: {
                Text("Weather")
            } footer: {
                Text("From Open-Meteo. With your location, coordinates are rounded to about 1 km before they're sent; with a city, only the city name is sent.")
            }

            ScoresSection(scores: scores)

            Section("Live activities") {
                Toggle(isOn: $settings.volumeHUD) { Label("Volume changes", systemImage: "speaker.wave.2") }
                Toggle(isOn: $settings.brightnessHUD) { Label("Brightness changes", systemImage: "sun.max") }
                Toggle(isOn: $settings.airDropHUD) { Label("AirDrop", systemImage: "airplayaudio") }
                Toggle(isOn: $settings.batteryHUD) { Label("Charging & low battery", systemImage: "bolt") }
                Toggle(isOn: $settings.captureHUD) { Label("Camera & microphone in use", systemImage: "video") }
                Toggle(isOn: $settings.bluetoothHUD) { Label("Bluetooth devices (AirPods…)", systemImage: "airpods") }
            }

            Section {
                Text("Tip: drag any file onto the notch to drop it on the shelf. Click the notch or hover to open it. Use the pin to keep it open.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Quit Islet") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }
}

/// Fine-tune the resting island by up to 2 points; it resizes live.
struct IslandSizeSection: View {
    @EnvironmentObject var settings: AppSettings

    private var notch: NotchGeometry.Notch {
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        return screen.map(NotchGeometry.notch(for:))
            ?? .init(size: CGSize(width: 160, height: 32), midX: 0, physical: false)
    }

    var body: some View {
        let notch = notch
        let now = NotchViewModel.restingSize(notch: notch.size, physical: notch.physical,
                                             dw: settings.islandWidthOffset, dh: settings.islandHeightOffset)
        Section {
            row("Width", $settings.islandWidthOffset)
            row("Height", $settings.islandHeightOffset)
            HStack {
                Spacer()
                Button("Reset to default") { settings.islandWidthOffset = 0; settings.islandHeightOffset = 0 }
                    .disabled(settings.islandWidthOffset == 0 && settings.islandHeightOffset == 0)
            }
        } header: {
            Text("Island size")
        } footer: {
            Text("0 is this Mac's default size (\(text(notch.size)) pt). Now: \(text(now)) pt."
                 + (notch.physical ? " It can't go smaller than your Mac's notch." : ""))
        }
    }

    private func row(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: -2...2, step: 1) { Text(title) } minimumValueLabel: { Text("−2") } maximumValueLabel: { Text("+2") }
                    .labelsHidden()
                Text(value.wrappedValue == 0 ? "0" : value.wrappedValue > 0 ? "+\(Int(value.wrappedValue))" : "−\(Int(-value.wrappedValue))")
                    .monospacedDigit().frame(width: 32, alignment: .trailing)
            }
        }
    }

    private func text(_ s: CGSize) -> String { "\(s.width.formatted()) × \(s.height.formatted())" }
}
