import AVFoundation
import Foundation
import Vision

// Boxes are normalized 0...1 with a TOP-LEFT origin.

enum PrivateKind: String, Codable, CaseIterable { case email, key, card, phone }

/// One recognised line of text. Private substrings are masked with "•".
struct IndexedLine: Codable { var text: String; var box: CGRect }

struct PrivateItem: Codable, Hashable { var kind: PrivateKind; var box: CGRect }

struct IndexEntry: Codable {
    var path: String
    var size: Int64
    var mtime: TimeInterval
    var app: String?
    var lines: [IndexedLine]
    var privateItems: [PrivateItem]
    var ignored: Bool
}

struct SearchHit {
    let url: URL
    let line: String
    let matchRange: Range<String.Index>
    let box: CGRect
}

/// On-device text index of every capture: feeds search and the private-info check.
/// Each capture is read once by Vision, off the main thread, one file at a time.
final class CaptureIndex {
    static let shared = CaptureIndex()

    /// object URL, main queue; posted for every processed new capture, even when OCR finds nothing.
    static let didUpdate = Notification.Name("SnapBarCaptureIndexDidUpdate")
    /// object URL, userInfo ["items": [PrivateItem]]; new captures only.
    static let didFindPrivateInfo = Notification.Name("SnapBarCaptureIndexDidFindPrivateInfo")

    /// Same extensions the Captures window lists.
    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "pdf"]
    private static let movieExts: Set<String> = ["mov", "mp4"]

    // shortcut: one JSON file is fine to ~10k captures; move to SQLite (libsqlite3 ships in the SDK, still zero deps) beyond that.
    private let fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SnapBar/index.json")

    private struct Job { let url: URL; let app: String?; let isNew: Bool; let isBackfill: Bool }

    private let lock = NSLock()
    private var entries: [String: IndexEntry] = [:]
    /// Captures, saves and trashes; always run before backfill.
    private var urgent: [Job] = []
    private var backlog: [URL] = []
    private var backlogPaths: Set<String> = []
    private var running = false
    private var backfillDone = 0
    private var backfillTotal = 0
    private var pendingSave: DispatchWorkItem?

    private let work = DispatchQueue(label: "com.ivanegerev.snapbar.index", qos: .utility)
    private let io = DispatchQueue(label: "com.ivanegerev.snapbar.index-io", qos: .utility)

    private init() {
        work.async { self.load() }
        NotificationCenter.default.addObserver(forName: AppServices.capturesChanged, object: nil, queue: nil) { [weak self] note in
            guard let self else { return }
            guard let url = note.object as? URL else {
                self.io.async { self.prune() }
                return
            }
            let job = Job(url: url, app: note.userInfo?["sourceApp"] as? String,
                          isNew: note.userInfo?["isNewCapture"] as? Bool ?? false, isBackfill: false)
            self.locked { self.urgent.append(job) }
            self.pump()
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.pump()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            self?.backfill(folder: Prefs.saveDirURL)
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Reading

    func entry(for url: URL) -> IndexEntry? { locked { entries[url.path] } }

    /// Text and app name; callers match file names themselves. Every word must appear
    /// somewhere in the entry; the first word's line is the hit.
    func search(_ query: String) -> [URL: SearchHit] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return [:] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var hits: [URL: SearchHit] = [:]
        for entry in locked({ Array(entries.values) }) {
            let texts = entry.lines.map(\.text) + [entry.app].compactMap { $0 }
            guard words.allSatisfy({ word in texts.contains { $0.range(of: word, options: options) != nil } }) else { continue }
            let url = URL(fileURLWithPath: entry.path)
            if let line = entry.lines.first(where: { $0.text.range(of: first, options: options) != nil }),
               let range = line.text.range(of: first, options: options) {
                hits[url] = SearchHit(url: url, line: line.text, matchRange: range, box: Self.box(of: range, in: line))
            } else if let app = entry.app, let range = app.range(of: first, options: options) {
                hits[url] = SearchHit(url: url, line: app, matchRange: range, box: .zero)
            }
        }
        return hits
    }

    /// Approximates the match box from character offsets in proportion to the line box;
    /// close enough for a thumbnail.
    private static func box(of range: Range<String.Index>, in line: IndexedLine) -> CGRect {
        let count = CGFloat(max(line.text.count, 1))
        let start = CGFloat(line.text.distance(from: line.text.startIndex, to: range.lowerBound)) / count
        let length = CGFloat(line.text[range].count) / count
        return CGRect(x: line.box.minX + line.box.width * start, y: line.box.minY,
                      width: line.box.width * length, height: line.box.height)
    }

    /// Filtered by Prefs.privateKinds; [] if ignored.
    func privateItems(for url: URL) -> [PrivateItem] {
        guard Prefs.detectPrivateInfo, let entry = entry(for: url), !entry.ignored else { return [] }
        let kinds = Prefs.privateKinds
        return entry.privateItems.filter { kinds.contains($0.kind) }
    }

    func ignorePrivateItems(for url: URL) {
        locked { entries[url.path]?.ignored = true }
        scheduleSave()
    }

    var progress: (done: Int, total: Int)? {
        locked { backfillTotal > 0 ? (backfillDone, backfillTotal) : nil }
    }
    /// Entries waiting for a re-read (mtime 0, e.g. only an app name kept by clear()) don't count.
    var count: Int { locked { entries.values.filter { $0.mtime != 0 }.count } }
    var bytesOnDisk: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: - Queue

    /// Queues the folder's unknown or stale captures, newest first.
    func backfill(folder: URL) {
        guard Prefs.indexCaptures || Prefs.detectPrivateInfo else { return }
        io.async {
            self.prune()
            let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { return }
            let stale = files.compactMap { url -> (URL, Date)? in
                let ext = url.pathExtension.lowercased()
                guard Self.imageExts.contains(ext) || Self.movieExts.contains(ext),
                      let values = try? url.resourceValues(forKeys: keys),
                      let size = values.fileSize, let mtime = values.contentModificationDate
                else { return nil }
                if let entry = self.entry(for: url), entry.size == Int64(size), entry.mtime == mtime.timeIntervalSince1970 {
                    return nil
                }
                return (url, values.creationDate ?? mtime)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
            self.locked {
                let fresh = stale.filter { !self.backlogPaths.contains($0.path) }
                self.backlog += fresh
                self.backlogPaths.formUnion(fresh.map(\.path))
                self.backfillTotal += fresh.count
            }
            self.pump()
        }
    }

    private func pump() {
        let start: Bool = locked {
            guard !running else { return false }
            running = true
            return true
        }
        guard start else { return }
        work.async {
            while let job = self.next() {
                autoreleasepool { self.process(job) }
            }
        }
    }

    /// New captures first; backfill waits while Low Power Mode is on.
    private func next() -> Job? {
        locked {
            if !urgent.isEmpty { return urgent.removeFirst() }
            if !backlog.isEmpty && !ProcessInfo.processInfo.isLowPowerModeEnabled {
                let url = backlog.removeFirst()
                backlogPaths.remove(url.path)
                return Job(url: url, app: nil, isNew: false, isBackfill: true)
            }
            running = false
            return nil
        }
    }

    // MARK: - Reading one capture

    private func process(_ job: Job) {
        defer {
            locked {
                if job.isBackfill { backfillDone += 1 }
                if backlog.isEmpty { backfillDone = 0; backfillTotal = 0 }
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didUpdate, object: job.url) }
        }
        let path = job.url.path
        // URL caches resource values, and editors post the same URL after overwriting it.
        var url = job.url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate
        else {
            // Trashed or moved away.
            if locked({ entries.removeValue(forKey: path) }) != nil { scheduleSave() }
            return
        }
        let mtime = modified.timeIntervalSince1970
        let old = entry(for: job.url)
        if var old, old.size == Int64(size), old.mtime == mtime {
            if let app = job.app, old.app != app {
                old.app = app
                locked { entries[path] = old }
                scheduleSave()
            }
            return
        }

        let index = Prefs.indexCaptures
        let detect = Prefs.detectPrivateInfo
        guard index || detect else { return }
        let isMovie = Self.movieExts.contains(job.url.pathExtension.lowercased())
        let kinds = Prefs.privateKinds

        var lines: [IndexedLine] = []
        var items: [PrivateItem] = []
        // The observations stay alive for the loop, which boundingBox(for:) needs.
        for observation in recognize(job.url, isMovie: isMovie) {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string
            // Always scan the default kinds too: the index never holds a secret, even with
            // detection off or a kind unchecked. Items are filtered by Prefs.privateKinds on read.
            let hits = PrivateInfo.scan(text, kinds: kinds.union([.email, .key, .card]))
            if detect && !isMovie {
                for (kind, range) in hits {
                    guard let box = try? candidate.boundingBox(for: range)?.boundingBox else { continue }
                    items.append(PrivateItem(kind: kind, box: Self.topLeft(box)))
                }
            }
            if index {
                lines.append(IndexedLine(text: PrivateInfo.mask(text, hits.map(\.1)), box: Self.topLeft(observation.boundingBox)))
            }
        }

        let ignored = old?.ignored ?? false
        locked {
            // Checked under the lock: indexing may have been turned off and cleared during OCR.
            entries[path] = IndexEntry(path: path, size: Int64(size), mtime: mtime, app: job.app ?? old?.app,
                                       lines: Prefs.indexCaptures ? lines : [], privateItems: items, ignored: ignored)
        }
        scheduleSave()

        let found = items.filter { kinds.contains($0.kind) }
        if job.isNew && detect && !ignored && !found.isEmpty {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didFindPrivateInfo, object: job.url, userInfo: ["items": found])
            }
        }
    }

    private func recognize(_ url: URL, isMovie: Bool) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Default is English-only; CJK otherwise comes back empty.
        request.automaticallyDetectsLanguage = true
        let handler: VNImageRequestHandler
        if isMovie {
            guard let frame = Self.middleFrame(of: url) else { return [] }
            handler = VNImageRequestHandler(cgImage: frame)
        } else {
            handler = VNImageRequestHandler(url: url)
        }
        do {
            try handler.perform([request])
        } catch {
            NSLog("SnapBar: couldn't read text in \(url.lastPathComponent): \(error.localizedDescription)")
            return []
        }
        return request.results ?? []
    }

    private final class FrameBox { var image: CGImage? }

    /// One frame at 50% of the duration, at most 1600px.
    private static func middleFrame(of url: URL) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        let box = FrameBox()
        let done = DispatchSemaphore(value: 0)
        Task {
            if let duration = try? await asset.load(.duration) {
                box.image = try? await generator.image(at: CMTimeMultiplyByRatio(duration, multiplier: 1, divisor: 2)).image
            }
            done.signal()
        }
        done.wait()
        return box.image
    }

    /// Vision's boxes have a bottom-left origin.
    private static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    // MARK: - Storage

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let list = try? JSONDecoder().decode([IndexEntry].self, from: data)
        else { return }
        locked {
            for entry in list where entries[entry.path] == nil { entries[entry.path] = entry }
        }
    }

    private func prune() {
        let paths = locked { Array(entries.keys) }
        let gone = paths.filter { !FileManager.default.fileExists(atPath: $0) }
        guard !gone.isEmpty else { return }
        locked { for path in gone { entries[path] = nil } }
        scheduleSave()
    }

    /// Saved 2s after the last change.
    private func scheduleSave() {
        let item = DispatchWorkItem { [weak self] in self?.save() }
        locked {
            pendingSave?.cancel()
            pendingSave = item
        }
        io.asyncAfter(deadline: .now() + 2, execute: item)
    }

    private func save() {
        let list = locked { Array(entries.values) }
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try JSONEncoder().encode(list).write(to: fileURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            NSLog("SnapBar: couldn't save the capture index: \(error.localizedDescription)")
        }
    }

    /// Reads every capture again, keeping source apps and ignored flags. Used when indexing is
    /// turned back on, since entries kept for detection alone have no text.
    func invalidate() {
        locked { for key in entries.keys { entries[key]?.mtime = 0 } }
        backfill(folder: Prefs.saveDirURL)
    }

    /// Deletes the stored text from memory and disk. Captures are read again on the next backfill.
    func clear() {
        locked {
            // Source apps are recorded only at capture time (§6.2), so a re-read can't restore them.
            entries = entries.compactMapValues { e in
                e.app.map { IndexEntry(path: e.path, size: e.size, mtime: 0, app: $0, lines: [], privateItems: [], ignored: e.ignored) }
            }
            backlog.removeAll()
            backlogPaths.removeAll()
            backfillDone = 0
            backfillTotal = 0
            pendingSave?.cancel()
            pendingSave = nil
        }
        io.async {
            try? FileManager.default.removeItem(at: self.fileURL)
            self.save()
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didUpdate, object: nil) }
        }
    }
}
