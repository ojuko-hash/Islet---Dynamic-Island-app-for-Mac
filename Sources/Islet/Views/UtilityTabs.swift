import SwiftUI
import AVFoundation

// MARK: - Clipboard

struct ClipboardTab: View {
    @EnvironmentObject var clipboard: ClipboardService
    @State private var copiedID: UUID?

    var body: some View {
        if clipboard.items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard").font(.system(size: 20))
                Text("Clipboard history is empty").font(.system(size: 13, weight: .semibold))
                Text("Copy some text or take a screenshot and it will show up here. Passwords are never stored.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HStack(alignment: .top, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(clipboard.items) { item in
                            ClipCard(item: item, copied: copiedID == item.id) { copy(item) }
                        }
                    }
                }
                Button { withAnimation { clipboard.clear() } } label: {
                    Image(systemName: "trash").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IslandButtonStyle(size: 30, filled: true))
                .help("Clear history")
            }
        }
    }

    private func copy(_ item: ClipItem) {
        clipboard.copy(item)
        withAnimation { copiedID = item.id }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation { if copiedID == item.id { copiedID = nil } }
        }
    }
}

struct ClipCard: View {
    let item: ClipItem
    let copied: Bool
    let onCopy: () -> Void
    @EnvironmentObject var clipboard: ClipboardService
    @State private var hovering = false

    var body: some View {
        Button(action: onCopy) {
            VStack(alignment: .leading, spacing: 4) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack(spacing: 4) {
                    if item.imageURL != nil && !copied {
                        Image(systemName: item.isScreenshot ? "camera.viewfinder" : "photo")
                            .font(.system(size: 8, weight: .bold))
                    }
                    Text(caption)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(copied ? .green : .white.opacity(0.4))
            }
            .padding(item.imageURL == nil ? 9 : 6)
            .frame(width: item.imageURL == nil ? 128 : 136, height: 94)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(hovering ? 0.12 : 0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onDrag {
            if let url = item.imageURL { return NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            return NSItemProvider(object: (item.text ?? "") as NSString)
        }
        .contextMenu {
            Button("Copy", action: onCopy)
            if item.isScreenshot { Button("Show in Finder") { clipboard.reveal(item) } }
            Divider()
            Button("Remove from History") { withAnimation { clipboard.remove(item) } }
        }
        .help(item.imageURL != nil ? "Click to copy · drag into any app" : "Click to copy")
    }

    @ViewBuilder private var content: some View {
        switch item.kind {
        case .text(let s):
            Text(s.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .lineLimit(4)
                .multilineTextAlignment(.leading)
        case .image:
            ZStack {
                Color.white.opacity(0.04)
                if let thumb = item.thumbnail {
                    Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(.white.opacity(0.3))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var caption: String {
        if copied { return "Copied!" }
        switch item.kind {
        case .text(let s): return "\(s.count) chars"
        case .image(_, let isScreenshot):
            let kind = isScreenshot ? "Screenshot" : "Image"
            guard item.pixelSize.width > 0 else { return kind }
            return "\(kind) · \(Int(item.pixelSize.width))×\(Int(item.pixelSize.height))"
        }
    }
}

// MARK: - Timer & Pomodoro

struct TimerTab: View {
    @EnvironmentObject var timer: TimerService
    @EnvironmentObject var settings: AppSettings
    private let presets: [Double] = [1, 5, 10, 15, 25, 45]

    var body: some View {
        HStack(spacing: 20) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(0.001, 1 - timer.progress))
                    .stroke(timer.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.25), value: timer.progress)
                VStack(spacing: 0) {
                    Text(timer.remaining.clockString)
                        .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(countsDown: true))
                    Text(subtitle)
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1).minimumScaleFactor(0.7).frame(width: 74)
                }
            }
            .frame(width: 92, height: 92)

            VStack(alignment: .leading, spacing: 8) {
                Picker("", selection: Binding(get: { timer.mode }, set: { timer.setMode($0) })) {
                    Text("Timer").tag(TimerService.Mode.timer)
                    Text("Pomodoro").tag(TimerService.Mode.pomodoro)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)

                if timer.mode == .timer { timerControls } else { pomodoroControls }
            }
            Spacer(minLength: 0)
        }
    }

    private var subtitle: String {
        if timer.mode == .pomodoro {
            return timer.isPaused ? "\(timer.phase.title) · paused" : timer.phase.title
        }
        return timer.isRunning ? "running" : timer.isPaused ? "paused" : "ready"
    }

    private var startButton: some View {
        Button { timer.toggle() } label: {
            Label(timer.isRunning ? "Pause" : "Start", systemImage: timer.isRunning ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 88, height: 28)
                .background(Capsule().fill(timer.tint.opacity(timer.isRunning ? 0.25 : 0.9)))
                .foregroundStyle(timer.isRunning ? timer.tint : .black)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var timerControls: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { m in
                Button("\(Int(m))m") { timer.set(minutes: m) }
                    .buttonStyle(PillButtonStyle(tint: timer.total == m * 60 ? .orange : .white))
            }
        }
        HStack(spacing: 10) {
            Button { timer.adjust(by: -60) } label: { Image(systemName: "minus") }
                .buttonStyle(IslandButtonStyle(size: 28, filled: true))
            startButton
            Button { timer.adjust(by: 60) } label: { Image(systemName: "plus") }
                .buttonStyle(IslandButtonStyle(size: 28, filled: true))
            Button { timer.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(IslandButtonStyle(size: 28, filled: true))
                .help("Reset")
        }
    }

    @ViewBuilder private var pomodoroControls: some View {
        HStack(spacing: 6) {
            ForEach(0..<timer.rounds, id: \.self) { i in
                let done = i < timer.completedFocus
                let current = i == timer.completedFocus && timer.phase == .focus
                Circle()
                    .fill(done ? timer.tint : Color.white.opacity(0.12))
                    .overlay(Circle().stroke(current ? timer.tint : .clear, lineWidth: 1.5))
                    .frame(width: 9, height: 9)
            }
            Text("Session \(min(timer.completedFocus + (timer.phase == .focus ? 1 : 0), timer.rounds)) of \(timer.rounds)")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                .padding(.leading, 4)
        }
        HStack(spacing: 10) {
            startButton
            Button { timer.skip() } label: { Image(systemName: "forward.end.fill") }
                .buttonStyle(IslandButtonStyle(size: 28, filled: true))
                .help(timer.phase == .focus ? "Skip to break" : "Skip to focus")
            Button { timer.reset() } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(IslandButtonStyle(size: 28, filled: true))
                .help("Restart this phase · press again to restart the cycle")
        }
        Text("\(Int(settings.pomodoroFocus)) min focus · \(Int(settings.pomodoroShortBreak)) min break · \(Int(settings.pomodoroLongBreak)) min long break")
            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
    }
}

// MARK: - Mirror

struct MirrorTab: View {
    @EnvironmentObject var camera: CameraManager

    var body: some View {
        HStack(spacing: 18) {
            Group {
                switch camera.status {
                case .authorized where camera.available:
                    CameraPreview(session: camera.session)
                case .notDetermined:
                    placeholder("Asking for camera access…")
                default:
                    placeholder(camera.available ? "Camera access is off.\nEnable it in System Settings › Privacy › Camera."
                                                 : "No camera found.")
                }
            }
            .frame(width: 176, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Label("Mirror", systemImage: "camera.fill").font(.system(size: 14, weight: .semibold))
                Text("A quick look before you hop on a call. The camera turns off as soon as the island closes.")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .onAppear { camera.start() }
        .onDisappear { camera.stop() }
    }

    private func placeholder(_ text: String) -> some View {
        ZStack {
            Color.white.opacity(0.06)
            Text(text).font(.system(size: 11)).multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.5)).padding()
        }
    }
}

struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let root = CALayer()
        view.layer = root
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        preview.frame = view.bounds
        // Mirror like a real mirror.
        preview.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        root.addSublayer(preview)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
