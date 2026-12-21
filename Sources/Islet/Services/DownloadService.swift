import Foundation
import AppKit

/// Tracks downloads in a folder (normally ~/Downloads) through the system's file-progress
/// publishing — the same progress Finder draws on a downloading file's icon. Safari, Chrome,
/// Brave, Edge and Firefox all publish it, so no browser-specific code is needed.
final class DownloadService: ObservableObject {
    struct Item: Identifiable, Equatable {
        let id: UUID
        var name: String
        var fraction: Double        // 0...1, or -1 when the size isn't known yet
        var fileURL: URL?
    }

    @Published private(set) var items: [Item] = []
    /// Called with the finished file's URL.
    var onFinish: ((URL) -> Void)?

    private var subscriber: Any?
    private var observations: [UUID: NSKeyValueObservation] = [:]
    private var progresses: [UUID: Progress] = [:]

    var isActive: Bool { !items.isEmpty }

    /// Combined progress of everything downloading (-1 if none report a size).
    var overallFraction: Double {
        let known = items.filter { $0.fraction >= 0 }
        guard !known.isEmpty else { return -1 }
        return known.map(\.fraction).reduce(0, +) / Double(known.count)
    }

    static var downloadsFolder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    func start(folder: URL = DownloadService.downloadsFolder) {
        stop()
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            let id = UUID()
            DispatchQueue.main.async { self?.track(progress, id: id) }
            return { [weak self] in
                DispatchQueue.main.async { self?.ended(id: id) }
            }
        }
    }

    func stop() {
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        observations.values.forEach { $0.invalidate() }
        observations.removeAll()
        progresses.removeAll()
        items.removeAll()
    }

    private static let tempExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]

    /// "report.pdf.crdownload" → "report.pdf"
    static func finalURL(for url: URL) -> URL {
        tempExtensions.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension() : url
    }

    private func track(_ progress: Progress, id: UUID) {
        guard progress.kind == .file || progress.fileURL != nil else { return }
        let url = progress.fileURL ?? (progress.userInfo[.fileURLKey] as? URL)
        let name = url.map { Self.finalURL(for: $0).lastPathComponent } ?? "Download"
        progresses[id] = progress
        items.append(Item(id: id, name: name, fraction: Self.fraction(of: progress), fileURL: url))
        observations[id] = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] p, _ in
            let value = Self.fraction(of: p)
            DispatchQueue.main.async {
                guard let self, let i = self.items.firstIndex(where: { $0.id == id }) else { return }
                // Publish at most in whole-percent steps to keep redraws cheap.
                if Int(value * 100) != Int(self.items[i].fraction * 100) { self.items[i].fraction = value }
            }
        }
    }

    private static func fraction(of p: Progress) -> Double {
        p.totalUnitCount > 0 ? min(1, max(0, p.fractionCompleted)) : -1
    }

    private func ended(id: UUID) {
        observations[id]?.invalidate()
        observations[id] = nil
        let progress = progresses.removeValue(forKey: id)
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: i)
        guard let tempURL = item.fileURL else { return }
        let completed = (progress?.fractionCompleted ?? 0) >= 0.999 || progress?.isFinished == true
        let finalURL = Self.finalURL(for: tempURL)
        // Browsers rename the temp file right as they finish; give that a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            let fm = FileManager.default
            if fm.fileExists(atPath: finalURL.path), finalURL != tempURL || completed {
                self?.onFinish?(finalURL)
            } else if completed, fm.fileExists(atPath: tempURL.path) {
                self?.onFinish?(tempURL)
            }
            // Otherwise it was cancelled or failed: nothing to announce.
        }
    }

    /// Snapshot rendering only.
    func preview(fraction: Double, name: String) {
        items = [Item(id: UUID(), name: name, fraction: fraction, fileURL: nil)]
    }
}
