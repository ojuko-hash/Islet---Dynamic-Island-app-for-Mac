import AppKit
import SwiftUI

struct NowPlayingInfo: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var duration: Double = 0
    var elapsed: Double = 0
    var timestamp = Date()
    var rate: Double = 0
    var isPlaying = false
    var bundleID: String?

    func elapsed(at date: Date) -> Double {
        guard isPlaying else { return elapsed }
        let value = elapsed + date.timeIntervalSince(timestamp) * (rate == 0 ? 1 : rate)
        return duration > 0 ? min(max(value, 0), duration) : max(value, 0)
    }
}

/// System-wide "Now Playing" (Music, Spotify, browsers, Podcasts…).
///
/// Since macOS 15.4 MediaRemote only answers Apple-signed processes, so a small
/// JavaScript-for-Automation loop runs inside `/usr/bin/osascript` and streams
/// JSON lines back to us. Transport commands go through the same bridge.
final class NowPlayingService: ObservableObject {
    @Published private(set) var info: NowPlayingInfo?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var artworkIsAppIcon = false
    @Published private(set) var accent: Color = .white

    var isPlaying: Bool { info?.isPlaying ?? false }

    private var process: Process?
    private var buffer = Data()
    private var shouldRun = false
    /// The song the artwork belongs to, and the song whose real cover is showing.
    private var artworkKey = "", coverKey = ""
    /// How long the last cover stays up while the next song's is on its way.
    static let coverGrace: TimeInterval = 1.5
    private let scriptQueue = DispatchQueue(label: "islet.nowplaying.applescript")

    func start() {
        guard !shouldRun else { return }
        shouldRun = true
        launch()
    }

    func stop() {
        shouldRun = false
        generation += 1
        try? commandHandle?.close()
        commandHandle = nil
        process?.terminate()
        process = nil
        buffer.removeAll()
        info = nil
        artwork = nil
        artworkKey = ""
        coverKey = ""
    }

    // MARK: Streaming

    /// Preferred bridge: IsletMediaHelper.dylib inside /usr/bin/perl. It returns the artwork
    /// bytes players supply (e.g. YouTube Music's cover art in Brave/Chrome/Safari).
    /// Fallback: a JavaScript-for-Automation loop in osascript (no browser artwork).
    private var useHelper = true
    private var commandHandle: FileHandle?
    private var generation = 0
    private var receivedOutput = false

    private var helperURL: URL? {
        Bundle.main.url(forResource: "IsletMediaHelper", withExtension: "dylib")
    }

    private func launch() {
        guard shouldRun else { return }
        generation += 1
        let gen = generation
        let p = Process()
        let viaHelper = useHelper && helperURL != nil
        if viaHelper, let helper = helperURL {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            p.arguments = ["-e", "use DynaLoader; DynaLoader::dl_load_file($ARGV[0], 0) or exit 3; sleep;", helper.path]
        } else {
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-l", "JavaScript", "-e", Self.streamScript]
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        if viaHelper {
            let commands = Pipe()
            p.standardInput = commands
            commandHandle = commands.fileHandleForWriting
        } else {
            commandHandle = nil
        }
        receivedOutput = false
        buffer.removeAll()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.receivedOutput = true
                self.consume(data)
            }
        }
        let startedAt = Date()
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                // The helper died straight away without output → this macOS won't load it.
                if viaHelper && !self.receivedOutput && Date().timeIntervalSince(startedAt) < 5 {
                    NSLog("Islet: media helper unavailable, falling back to the osascript bridge")
                    self.useHelper = false
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + (viaHelper && !self.useHelper ? 0 : 2)) {
                    if self.generation == gen { self.launch() }
                }
            }
        }
        do { try p.run(); process = p } catch {
            NSLog("Islet: could not start now-playing bridge: \(error)")
            if viaHelper { useHelper = false; launch() }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { receive(obj) }
        }
    }

    /// One update from the bridge.
    func receive(_ d: [String: Any]) {
        let title = d["title"] as? String ?? ""
        if d["none"] != nil || title.isEmpty {
            if info != nil { info = nil; artwork = nil; artworkKey = ""; coverKey = "" }
            return
        }
        var n = NowPlayingInfo()
        n.title = title
        n.artist = d["artist"] as? String ?? ""
        n.album = d["album"] as? String ?? ""
        n.duration = d["duration"] as? Double ?? 0
        n.elapsed = d["elapsed"] as? Double ?? 0
        n.rate = d["rate"] as? Double ?? 0
        n.isPlaying = d["playing"] as? Bool ?? false
        if let ts = d["ts"] as? Double, ts > 0 { n.timestamp = Date(timeIntervalSince1970: ts) }
        let bundle = d["bundle"] as? String ?? ""
        n.bundleID = bundle.isEmpty ? nil : bundle
        if n != info { info = n }

        let key = "\(bundle)|\(n.title)|\(n.album)"
        if let b64 = d["art"] as? String, let data = Data(base64Encoded: b64), let img = NSImage(data: data),
           !BrowserLogo.matches(img, from: bundle) {
            artworkKey = key
            showCover(img, for: key)
        } else if key != artworkKey {
            artworkKey = key
            findCover(for: n, key: key)
        }
    }

    private func showCover(_ image: NSImage, for key: String) {
        guard key == artworkKey else { return }   // the song changed meanwhile
        coverKey = key
        setArtwork(image, isIcon: false)
    }

    private func setArtwork(_ image: NSImage?, isIcon: Bool) {
        artwork = image
        artworkIsAppIcon = isIcon
        if let c = image?.vibrantAverageColor { accent = Color(nsColor: c) } else { accent = .white }
    }

    /// A new song came without its cover. It often follows a moment later, so the last cover stays
    /// up briefly; the player's icon only appears if none arrives.
    private func findCover(for n: NowPlayingInfo, key: String) {
        if artwork != nil, !artworkIsAppIcon {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.coverGrace) { [weak self] in
                guard let self, self.artworkKey == key, self.coverKey != key else { return }
                self.showAppIcon(of: n)
            }
        } else {
            showAppIcon(of: n)
        }
        switch n.bundleID {
        case "com.spotify.client":
            scriptQueue.async { [weak self] in
                guard let s = Self.runAppleScript("tell application \"Spotify\" to return artwork url of current track")?.stringValue,
                      let url = URL(string: s) else { return }
                URLSession.shared.dataTask(with: url) { data, _, _ in
                    guard let data, let img = NSImage(data: data) else { return }
                    DispatchQueue.main.async { self?.showCover(img, for: key) }
                }.resume()
            }
        case "com.apple.Music":
            scriptQueue.async { [weak self] in
                guard let data = Self.runAppleScript("tell application \"Music\" to return raw data of artwork 1 of current track")?.data,
                      let img = NSImage(data: data) else { return }
                DispatchQueue.main.async { self?.showCover(img, for: key) }
            }
        default: break
        }
    }

    private func showAppIcon(of n: NowPlayingInfo) {
        if let id = n.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            setArtwork(NSWorkspace.shared.icon(forFile: url.path), isIcon: true)
        } else {
            setArtwork(nil, isIcon: true)
        }
    }

    private static func runAppleScript(_ source: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil ? result : nil
    }

    /// Used by snapshot rendering only.
    func preview(title: String, artist: String, playing: Bool) {
        guard !title.isEmpty else { info = nil; artwork = nil; return }
        var n = NowPlayingInfo()
        n.title = title; n.artist = artist; n.duration = 214; n.elapsed = 81; n.isPlaying = playing
        info = n
        let img = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { r in
            NSGradient(colors: [.systemOrange, .systemPink, .systemPurple])?.draw(in: r, angle: -45); return true
        }
        setArtwork(img, isIcon: false)
    }

    /// Ask the helper for the current state (after waking from sleep).
    func refresh() { _ = sendToHelper("refresh") }

    // MARK: Commands

    func togglePlayPause() {
        send(command: 2)
        if var n = info {   // optimistic update so the UI feels instant
            n.elapsed = n.elapsed(at: Date())
            n.timestamp = Date()
            n.isPlaying.toggle()
            info = n
        }
    }
    func next() { send(command: 4) }
    func previous() { send(command: 5) }

    func seek(to seconds: Double) {
        if !sendToHelper("seek \(seconds)") {
            runBridge("ObjC.bindFunction('MRMediaRemoteSetElapsedTime',['void',['double']]);$.MRMediaRemoteSetElapsedTime(\(seconds));")
        }
        if var n = info { n.elapsed = seconds; n.timestamp = Date(); info = n }
    }

    func openSourceApp() {
        guard let id = info?.bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    /// macOS ignores transport commands whose "responsible" app isn't Apple-signed — even when
    /// Islet spawns an Apple binary like osascript, the command reports success but nothing
    /// happens. Commands sent from inside the media helper (running in /usr/bin/perl) work.
    private func send(command: Int) {
        if !sendToHelper("cmd \(command)") {
            runBridge("ObjC.bindFunction('MRMediaRemoteSendCommand',['bool',['int','id']]);$.MRMediaRemoteSendCommand(\(command), $.NSDictionary.dictionary);")
        }
    }

    /// Writes one command line to the running helper. Returns false if there is no helper.
    private func sendToHelper(_ line: String) -> Bool {
        guard let handle = commandHandle, process?.isRunning == true else { return false }
        do {
            try handle.write(contentsOf: Data((line + "\n").utf8))
            return true
        } catch {
            return false
        }
    }

    private func runBridge(_ body: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-l", "JavaScript", "-e", Self.prelude + body]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private static let prelude = """
    ObjC.import('Foundation');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;

    """

    private static let streamScript = prelude + #"""
    const R = $.NSClassFromString('MRNowPlayingRequest');
    const out = $.NSFileHandle.fileHandleWithStandardOutput;
    const P = 'kMRMediaRemoteNowPlayingInfo';
    function emit(o) { out.writeData($(JSON.stringify(o) + '\n').dataUsingEncoding($.NSUTF8StringEncoding)); }
    function get(info, k) { const v = info.objectForKey(P + k); return v.isNil() ? null : v; }
    function s(info, k) { const v = get(info, k); return v ? ObjC.unwrap(v) : ''; }
    function n(info, k) { const v = get(info, k); return v ? v.doubleValue : 0; }
    function t(info, k) { const v = get(info, k); return v ? v.timeIntervalSince1970 : 0; }
    if (R.isNil()) { emit({ unsupported: true }); }
    let last = '', lastArt = '', lastSong = '', beat = 0;
    while (true) {
      try {
        const item = R.localNowPlayingItem;
        let o;
        if (item.isNil() || item.nowPlayingInfo.isNil()) {
          o = { none: true };
        } else {
          const info = item.nowPlayingInfo;
          let bundle = '';
          try {
            const c = R.localNowPlayingPlayerPath.client;
            bundle = ObjC.unwrap(c.parentApplicationBundleIdentifier) || ObjC.unwrap(c.bundleIdentifier) || '';
          } catch (e) {}
          o = { title: s(info, 'Title'), artist: s(info, 'Artist'), album: s(info, 'Album'),
                duration: n(info, 'Duration'), elapsed: n(info, 'ElapsedTime'), rate: n(info, 'PlaybackRate'),
                ts: t(info, 'Timestamp'), playing: !!R.localIsPlaying, bundle: bundle };
          const song = bundle + '|' + o.title + '|' + o.album;
          if (song !== lastSong) { lastSong = song; lastArt = ''; }
          const artId = s(info, 'ArtworkIdentifier') || (o.title + '|' + o.album);
          if (artId !== lastArt) {
            const a = get(info, 'ArtworkData');
            if (a) { lastArt = artId; o.art = ObjC.unwrap(a.base64EncodedStringWithOptions(0)); }
          }
        }
        const key = JSON.stringify(o);
        if (o.art || key !== last || (++beat % 10) === 0) { emit(o); last = o.art ? JSON.stringify(Object.assign({}, o, { art: undefined })) : key; }
      } catch (e) {}
      delay(0.6);
    }
    """#
}

/// When a page has no cover, Brave hands macOS its own logo as if it were one.
enum BrowserLogo {
    /// Brave's logo at 8×8, RGB.
    static let brave = [UInt8](Data(base64Encoded: "//////3+/bit/i0P/iMC/aeb//38//////z6/o9Z/XxZ/oh3/oVz/WdS/mZQ//j3//Dp/olP/ejb/dfA/crD/eHd/WhS/uTh/vn2/n09/tC4/sqy/ruu/se//VI5/vPx/////pVg/pZi/cOu/bmo/YBu/WlS/////////sit/04A/baS/aib/RkA/a2g/////////vj1/pdj/1EJ/ysJ/W1a/vPy/////////////////ayP/JuG////////////")!)

    static func matches(_ image: NSImage, from bundle: String) -> Bool {
        guard bundle.hasPrefix("com.brave."), let small = thumbnail(image) else { return false }
        let difference = zip(small, brave).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return difference / brave.count < 10
    }

    /// The image at 8×8 on white: enough to recognise a picture however it was compressed.
    static func thumbnail(_ image: NSImage) -> [UInt8]? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: 8, height: 8)
        c.interpolationQuality = .high
        c.setFillColor(.white); c.fill(all); c.draw(cg, in: all)
        guard let raw = c.data else { return nil }
        let bytes = UnsafeRawBufferPointer(start: raw, count: 256)
        return (0..<256).filter { $0 % 4 != 3 }.map { bytes[$0] }
    }
}
