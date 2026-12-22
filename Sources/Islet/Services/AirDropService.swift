import AppKit

/// AirDrop alerts, using public APIs only: the sharing delegate for files sent from the Shelf, and
/// a folder event on Downloads for files that arrive.
final class AirDropService: NSObject, NSSharingServiceDelegate {
    enum Event: Equatable {
        case sending
        case sent
        case failed
        case received(name: String, count: Int)
    }
    var onEvent: ((Event) -> Void)?

    // MARK: Sending

    private var service: NSSharingService?

    func send(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        self.service = service
        service.delegate = self
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    func sharingService(_ s: NSSharingService, willShareItems items: [Any]) { onEvent?(.sending) }
    func sharingService(_ s: NSSharingService, didShareItems items: [Any]) { service = nil; onEvent?(.sent) }
    func sharingService(_ s: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        service = nil
        if (error as NSError).code != NSUserCancelledError { onEvent?(.failed) }
    }

    // MARK: Receiving

    private var source: DispatchSourceFileSystemObject?
    private var seen = Set<String>()
    /// Opening the folder can wait on macOS's permission prompt, so it never happens on the main thread.
    private let queue = DispatchQueue(label: "islet.airdrop", qos: .utility)

    func startWatching(folder: URL = DownloadService.downloadsFolder) {
        queue.async { [self] in
            guard source == nil else { return }
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else { return }
            seen = Set(Self.names(in: folder))
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: queue)
            var pending: DispatchWorkItem?
            s.setEventHandler { [weak self] in
                // Several files arrive together, and are tagged just after they appear.
                pending?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.scan(folder) }
                pending = work
                self?.queue.asyncAfter(deadline: .now() + 0.6, execute: work)
            }
            s.setCancelHandler { close(fd) }
            s.resume()
            source = s
        }
    }

    func stopWatching() { queue.async { [self] in source?.cancel(); source = nil } }

    private func scan(_ folder: URL) {
        let names = Set(Self.names(in: folder))
        let arrived = names.subtracting(seen).sorted().filter { Self.cameByAirDrop(folder.appendingPathComponent($0)) }
        seen = names
        guard let first = arrived.first else { return }
        DispatchQueue.main.async { self.onEvent?(.received(name: first, count: arrived.count)) }
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// macOS records which program brought a file in; for AirDrop that is its sharing service.
    static func cameByAirDrop(_ url: URL) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 512)
        let n = getxattr(url.path, "com.apple.quarantine", &buffer, buffer.count, 0, 0)
        guard n > 0 else { return false }
        let fields = String(decoding: buffer.prefix(n), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        return fields.count > 2 && fields[2] == "sharingd"
    }
}
