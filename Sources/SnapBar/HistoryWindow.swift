import SwiftUI
import AppKit
import AVFoundation
import ImageIO
import QuickLook

/// The Captures window: a searchable grid of everything in the save folder —
/// screenshots, recordings, GIF exports — with the full action set.
struct HistoryItem: Identifiable {
    let url: URL
    let date: Date
    let modified: Date
    let isMovie: Bool
    var app: String?
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct HistorySection: Identifiable {
    let id: Date
    let title: String
    let items: [HistoryItem]
}

final class HistoryModel: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", screenshots = "Screenshots", recordings = "Recordings"
        var id: String { rawValue }
    }

    @Published private(set) var items: [HistoryItem] = []
    @Published private(set) var sections: [HistorySection] = []
    /// Text hits shown on cells; empty unless the user has Pro or the trial.
    @Published private(set) var hits: [URL: SearchHit] = [:]
    /// Free tier: captures whose text matches but whose file name doesn't.
    @Published private(set) var lockedMatches = 0
    @Published var query = "" { didSet { if query != oldValue { search() } } }
    @Published var filter: Filter = .all { didSet { apply() } }
    @Published var selection: Set<URL> = []
    @Published var previewURL: URL?
    @Published var scrollTarget: URL?
    @Published var subtitle = ""
    private(set) var visible: [HistoryItem] = []
    private var textHits: [URL: SearchHit] = [:]
    private var anchor: URL?
    private var cursor: URL?
    private var searchCounted = false
    var columns = 1

    private static let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "pdf"]
    private static let movieExts: Set<String> = ["mov", "mp4"]

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    func refresh() {
        let keys: Set<URLResourceKey> = [.creationDateKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Prefs.saveDirURL,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []

        var out: [HistoryItem] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let isMovie = Self.movieExts.contains(ext)
            guard isMovie || Self.imageExts.contains(ext) else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            let modified = values?.contentModificationDate ?? .distantPast
            out.append(HistoryItem(url: url, date: values?.creationDate ?? modified, modified: modified,
                                   isMovie: isMovie, app: CaptureIndex.shared.entry(for: url)?.app))
        }
        out.sort { $0.date > $1.date }
        items = out
        selection.formIntersection(out.map(\.url))
        search()
    }

    /// One capture was (re)indexed: pick up its app and any new text matches without relisting the folder.
    func indexUpdated(_ url: URL?) {
        if let url, let i = items.firstIndex(where: { $0.url == url }) {
            items[i].app = CaptureIndex.shared.entry(for: url)?.app
        }
        search()
    }

    private func search() {
        let q = trimmedQuery
        if q.isEmpty {
            searchCounted = false
        } else if !searchCounted {
            searchCounted = true
            LicenseManager.shared.startTrialIfNeeded()
            if LicenseManager.shared.isPro { Usage.bump(.search) }
        }
        textHits = q.isEmpty || !Prefs.indexCaptures ? [:] : CaptureIndex.shared.search(q)
        apply()
    }

    private func apply() {
        let words = trimmedQuery.split(whereSeparator: \.isWhitespace).map(String.init)
        let pro = LicenseManager.shared.isPro
        var locked = 0
        visible = items.filter { item in
            switch filter {
            case .all: break
            case .screenshots: if item.isMovie { return false }
            case .recordings: if !item.isMovie { return false }
            }
            if words.allSatisfy({ item.name.localizedStandardContains($0) }) { return true }
            guard textHits[item.url] != nil else { return false }
            if pro { return true }
            locked += 1
            return false
        }
        lockedMatches = locked
        hits = pro ? textHits : [:]
        sections = Self.group(visible)
    }

    // MARK: Day sections

    private static let weekdayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "d MMMM yyyy"
        return f
    }()

    private static func group(_ items: [HistoryItem]) -> [HistorySection] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: items) { cal.startOfDay(for: $0.date) }
        let weekAgo = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: Date())) ?? .distantPast
        return byDay.keys.sorted(by: >).map { day in
            let title: String
            if cal.isDateInToday(day) { title = "Today" }
            else if cal.isDateInYesterday(day) { title = "Yesterday" }
            else if day >= weekAgo { title = weekdayFmt.string(from: day) }
            else { title = dayFmt.string(from: day) }
            return HistorySection(id: day, title: title, items: byDay[day] ?? [])
        }
    }

    // MARK: Selection

    /// Selected captures that are currently shown, in grid order.
    var selected: [URL] { visible.map(\.url).filter(selection.contains) }

    var primary: URL? {
        if let cursor, selection.contains(cursor), visible.contains(where: { $0.url == cursor }) { return cursor }
        return selected.first
    }

    /// What a context-menu command acts on: the selection when the clicked capture is part of it.
    func targets(for url: URL) -> [URL] {
        selection.contains(url) ? selected : [url]
    }

    func click(_ item: HistoryItem) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            anchor = item.url
            cursor = item.url
        } else if flags.contains(.shift), anchor != nil {
            extend(to: item.url)
        } else {
            select(item.url)
            if NSApp.currentEvent?.clickCount == 2 { edit(item.url) }
        }
    }

    func clearSelection() {
        selection = []
        anchor = nil
        cursor = nil
    }

    private func select(_ url: URL) {
        selection = [url]
        anchor = url
        cursor = url
    }

    private func extend(to url: URL) {
        let urls = visible.map(\.url)
        guard let anchor, let a = urls.firstIndex(of: anchor), let b = urls.firstIndex(of: url) else {
            return select(url)
        }
        selection = Set(urls[min(a, b)...max(a, b)])
        cursor = url
    }

    /// Arrow keys. Up and down keep the column, crossing into the neighbouring day section.
    func move(_ keyCode: UInt16, extending: Bool) {
        guard let first = visible.first else { return }
        var target = first.url
        if let cursor, let s = sections.firstIndex(where: { $0.items.contains { $0.url == cursor } }),
           let i = sections[s].items.firstIndex(where: { $0.url == cursor }),
           let flat = visible.firstIndex(where: { $0.url == cursor }) {
            let cols = max(1, columns), n = sections[s].items.count, col = i % cols
            var (ts, ti) = (s, i)
            switch keyCode {
            case 123: // left
                target = visible[max(flat - 1, 0)].url
            case 124: // right
                target = visible[min(flat + 1, visible.count - 1)].url
            case 126: // up
                if i >= cols {
                    ti = i - cols
                } else if s > 0 {
                    ts = s - 1
                    let m = sections[ts].items.count
                    ti = min((m - 1) / cols * cols + col, m - 1)
                }
            default: // down
                if i + cols < n {
                    ti = i + cols
                } else if i / cols < (n - 1) / cols {
                    ti = n - 1
                } else if s + 1 < sections.count {
                    ts = s + 1
                    ti = min(col, sections[ts].items.count - 1)
                }
            }
            if keyCode == 125 || keyCode == 126 { target = sections[ts].items[ti].url }
        }
        if extending, anchor != nil { extend(to: target) } else { select(target) }
        scrollTarget = target
    }

    // MARK: Actions

    func toggleQuickLook() {
        previewURL = previewURL == nil ? primary : nil
    }

    /// Quick Look pages through the selection when several are selected, otherwise through everything shown.
    var previewItems: [URL] {
        selection.count > 1 ? selected : visible.map(\.url)
    }

    func edit(_ url: URL) {
        if Self.movieExts.contains(url.pathExtension.lowercased()) {
            AppServices.shared.editClip(url)
        } else {
            AppServices.shared.annotate(url)
        }
    }

    func copy(_ urls: [URL]) {
        guard urls.count > 1 else {
            if let url = urls.first { AppServices.shared.copyImage(url) }
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
        Toast.show("Copied")
    }
}

/// Async thumbnail loading with a shared cache (images, PDFs, and movie posters).
final class ThumbLoader {
    static let shared = ThumbLoader()
    private let cache = NSCache<NSURL, NSImage>()

    private init() {
        // A file overwritten in place keeps its URL, so its cached thumbnail must go.
        NotificationCenter.default.addObserver(forName: AppServices.capturesChanged, object: nil, queue: nil) { [cache] note in
            if let url = note.object as? URL {
                cache.removeObject(forKey: url as NSURL)
            } else {
                cache.removeAllObjects()
            }
        }
    }

    func thumbnail(for url: URL, isMovie: Bool) async -> NSImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let image: NSImage? = await Task.detached(priority: .utility) {
            if isMovie {
                let generator = AVAssetImageGenerator(asset: AVAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 480, height: 480)
                guard let cg = try? generator.copyCGImage(
                    at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil
                ) else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                return NSImage(contentsOf: url)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 480,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cg, size: .zero)
            }
            return NSImage(contentsOf: url)
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

// MARK: - Views

struct HistoryView: View {
    @ObservedObject var model: HistoryModel

    var body: some View {
        VStack(spacing: 0) {
            if let notice {
                HStack(spacing: 12) {
                    Text(notice.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if notice.learnMore {
                        Button("Learn More…") { UpgradeWindowController.shared.show(feature: .search) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                Divider()
            }
            if model.sections.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                grid
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        // The hosting controller owns the window's subtitle; window.subtitle set from AppKit never shows.
        .navigationSubtitle(model.subtitle)
        .quickLookPreview($model.previewURL, in: model.previewItems)
        .onReceive(NotificationCenter.default.publisher(for: AppServices.capturesChanged)) { _ in
            model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: CaptureIndex.didUpdate)) { note in
            model.indexUpdated(note.object as? URL)
        }
    }

    private var notice: (text: String, learnMore: Bool)? {
        let q = model.trimmedQuery
        guard !q.isEmpty else { return nil }
        if !Prefs.indexCaptures {
            return ("Turn on Make Captures Searchable in Settings to search inside captures.", false)
        }
        let n = model.lockedMatches
        guard n > 0 else { return nil }
        let count = n == 1 ? "1 more capture contains" : "\(n) more captures contain"
        return ("\(count) “\(q)”. Searching inside captures is part of SnapBar Pro.", true)
    }

    private var emptyMessage: String {
        let q = model.trimmedQuery
        if !q.isEmpty { return model.lockedMatches > 0 ? "" : "No captures contain “\(q)”." }
        if model.items.isEmpty {
            guard let shortcut = ShortcutStore.shortcut(for: .captureArea) else {
                return "No captures yet. Choose Capture Area from the SnapBar menu."
            }
            return "No captures yet. Press \(shortcut.displayString) to capture an area."
        }
        return model.filter == .recordings ? "No recordings yet." : "No screenshots yet."
    }

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 172), spacing: 14)], spacing: 14,
                          pinnedViews: [.sectionHeaders]) {
                    ForEach(model.sections) { section in
                        Section(header: header(section.title)) {
                            ForEach(section.items) { item in
                                HistoryCell(item: item, hit: model.hits[item.url],
                                            selected: model.selection.contains(item.url), model: model)
                                    .id(item.url)
                            }
                        }
                    }
                }
                .padding(16)
            }
            // Same color as the pinned headers, or they read as dark bands in dark mode.
            .background(Color(nsColor: .windowBackgroundColor))
            .background(GeometryReader { geo in
                Color.clear
                    .onAppear { model.columns = Self.columns(for: geo.size.width) }
                    .onChange(of: geo.size.width) { model.columns = Self.columns(for: $0) }
            })
            .onChange(of: model.scrollTarget) { url in
                if let url { proxy.scrollTo(url) }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .background(Color(nsColor: .windowBackgroundColor))
    }

    /// Mirrors how the adaptive grid lays out (172 minimum, 14 spacing, 16 padding) so arrow keys know the column count.
    private static func columns(for width: CGFloat) -> Int {
        max(1, Int((width - 32 + 14) / (172 + 14)))
    }
}

private struct HistoryCell: View {
    let item: HistoryItem
    let hit: SearchHit?
    let selected: Bool
    let model: HistoryModel
    @State private var thumb: NSImage?

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            thumbnail
            Text(caption)
                .font(.caption)
                .lineLimit(2)
                .truncationMode(.middle)
            if let hit {
                Text(Self.matchLine(hit))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .contentShape(Rectangle())
        .task(id: item.modified) { // the cell is keyed by URL; a new mtime means the file changed
            thumb = await ThumbLoader.shared.thumbnail(for: item.url, isMovie: item.isMovie)
        }
        .onTapGesture {
            // A click on a cell ends typing in the search field so arrow keys move the selection.
            NSApp.keyWindow?.makeFirstResponder(nil)
            model.click(item)
        }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .contextMenu {
            let targets = model.targets(for: item.url)
            Button(item.isMovie ? "Trim…" : "Edit…") { model.edit(item.url) }
            if !item.isMovie {
                Button(LicenseManager.shared.hasLicense ? "Pin to Screen" : "Pin to Screen (Pro)") {
                    AppServices.shared.pin(item.url)
                }
            }
            Divider()
            Button("Copy") { model.copy(targets) }
            Button("Copy Path") { AppServices.shared.copyPath(item.url) }
            ShareLink(items: targets) { Text("Share…") }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(targets) }
            Divider()
            Button("Move to Trash", role: .destructive) { AppServices.shared.trash(targets) }
        }
        .help(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var thumbnail: some View {
        Color.primary.opacity(0.05)
            .frame(height: 112)
            .overlay {
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: item.isMovie ? "film" : "photo")
                        .foregroundStyle(.tertiary)
                }
            }
            .overlay {
                if let hit, let thumb {
                    GeometryReader { geo in
                        let r = Self.aspectFill(hit.box, image: thumb.size, in: geo.size)
                        Rectangle()
                            .fill(Brand.found.opacity(0.5))
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3).opacity(selected ? 1 : 0))
            .overlay(alignment: .bottomTrailing) {
                if item.isMovie {
                    Image(systemName: "play.fill")
                        .font(.system(size: 9))
                        .padding(5)
                        .background(Circle().fill(.black.opacity(0.55)))
                        .foregroundStyle(.white)
                        .padding(5)
                }
            }
    }

    /// "Slack · 09:03" for SnapBar's own captures; anything renamed or not SnapBar's shows its file name.
    private var caption: String {
        guard item.name.hasPrefix(Prefs.screenshotPrefix) || item.name.hasPrefix(Prefs.recordingPrefix) else {
            return item.name
        }
        let time = Self.timeFmt.string(from: item.date)
        return item.app.map { "\($0) · \(time)" } ?? time
    }

    private static func matchLine(_ hit: SearchHit) -> AttributedString {
        let line = hit.line, range = hit.matchRange
        // Long lines start a few words before the match so it stays visible.
        let start = line.index(range.lowerBound, offsetBy: -24, limitedBy: line.startIndex) ?? line.startIndex
        var out = AttributedString(start == line.startIndex ? "" : "…")
        out += AttributedString(String(line[start..<range.lowerBound]))
        var match = AttributedString(String(line[range]))
        match.backgroundColor = Brand.found
        match.foregroundColor = .black // yellow stays readable in dark mode
        out += match
        out += AttributedString(String(line[range.upperBound...]))
        return out
    }

    /// Maps a normalized top-left box on the image into the aspect-filled, centred frame.
    static func aspectFill(_ box: CGRect, image: CGSize, in frame: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = max(frame.width / image.width, frame.height / image.height)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: (frame.width - w) / 2 + box.minX * w, y: (frame.height - h) / 2 + box.minY * h,
                      width: box.width * w, height: box.height * h)
    }
}

// MARK: - Window controller

private extension NSToolbarItem.Identifier {
    static let capturesFilter = Self("captures.filter")
    static let capturesShare = Self("captures.share")
    static let capturesReveal = Self("captures.reveal")
    static let capturesSearch = Self("captures.search")
}

final class HistoryWindowController: NSObject, NSToolbarDelegate, NSWindowDelegate,
                                     NSSharingServicePickerToolbarItemDelegate {
    static let shared = HistoryWindowController()
    private var window: NSWindow?
    private let model = HistoryModel()
    private var searchItem: NSSearchToolbarItem?
    private var filterItem: NSToolbarItemGroup?
    private var keyMonitor: Any?
    private var progressTimer: Timer?
    private var wasReading = false

    func show(focusSearch: Bool = false) {
        if window == nil {
            let hosting = NSHostingController(rootView: HistoryView(model: model))
            // Otherwise the window shrinks to the grid's minimum and the search field overflows.
            hosting.sizingOptions = []
            let win = NSWindow(contentViewController: hosting)
            win.title = "Captures"
            win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            win.toolbarStyle = .unified
            let toolbar = NSToolbar(identifier: "Captures")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            win.toolbar = toolbar
            win.contentMinSize = NSSize(width: 640, height: 420)
            win.setContentSize(NSSize(width: 900, height: 600))
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            window = win
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return self.handleKey(event, in: window) ? nil : event
            }
        }
        model.refresh()
        CaptureIndex.shared.backfill(folder: Prefs.saveDirURL)
        updateSubtitle()
        if progressTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateSubtitle() }
            RunLoop.main.add(timer, forMode: .common)
            progressTimer = timer
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if focusSearch { searchItem?.beginSearchInteraction() }
    }

    /// "SnapBar · 214 items", or backfill progress while the index reads older captures.
    private func updateSubtitle() {
        guard window != nil else { return }
        if let p = CaptureIndex.shared.progress {
            model.subtitle = "Reading \(p.done) of \(p.total)…"
            wasReading = true
            return
        }
        if wasReading {
            wasReading = false
            model.refresh() // apps and text for everything the backfill just read
        }
        let n = model.items.count
        model.subtitle = "\(Prefs.saveDirURL.lastPathComponent) · \(n) \(n == 1 ? "item" : "items")"
    }

    func windowWillClose(_ notification: Notification) {
        progressTimer?.invalidate()
        progressTimer = nil
        model.previewURL = nil
    }

    // MARK: Keys

    private func handleKey(_ event: NSEvent, in window: NSWindow) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let typing = window.firstResponder is NSText // the search field's field editor
        switch event.keyCode {
        case 3 where flags == .command: // ⌘F
            searchItem?.beginSearchInteraction()
            return true
        case 53: // Esc: the search first, then the selection
            if !model.query.isEmpty {
                searchItem?.searchField.stringValue = ""
                model.query = ""
                window.makeFirstResponder(nil)
                return true
            }
            if typing {
                window.makeFirstResponder(nil)
                return true
            }
            guard !model.selection.isEmpty else { return false }
            model.clearSelection()
            return true
        default:
            break
        }
        guard !typing else { return false }
        switch event.keyCode {
        case 123...126: // arrows
            guard flags.subtracting(.shift).isEmpty else { return false }
            model.move(event.keyCode, extending: flags.contains(.shift))
            return true
        case 49 where flags.isEmpty: // Space
            model.toggleQuickLook()
            return true
        case 36, 76: // Return, Enter
            guard flags.isEmpty, let url = model.primary else { return false }
            model.edit(url)
            return true
        case 8 where flags == .command: // ⌘C
            guard !model.selected.isEmpty else { return false }
            model.copy(model.selected)
            return true
        case 51 where flags == .command: // ⌘⌫
            guard !model.selected.isEmpty else { return false }
            AppServices.shared.trash(model.selected)
            return true
        default:
            return false
        }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.capturesFilter, .flexibleSpace, .capturesShare, .capturesReveal, .capturesSearch]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .capturesFilter:
            let group = NSToolbarItemGroup(itemIdentifier: id,
                                           titles: HistoryModel.Filter.allCases.map(\.rawValue),
                                           selectionMode: .selectOne, labels: nil,
                                           target: self, action: #selector(filterChanged))
            group.label = "Show"
            group.selectedIndex = HistoryModel.Filter.allCases.firstIndex(of: model.filter) ?? 0
            filterItem = group
            return group
        case .capturesShare:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.label = "Share"
            item.toolTip = "Share"
            item.delegate = self
            return item
        case .capturesReveal:
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Show in Finder")
            item.label = "Show in Finder"
            item.toolTip = "Show in Finder"
            item.isBordered = true
            item.target = self
            item.action = #selector(revealSelection)
            return item
        case .capturesSearch:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Search captures"
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.toolTip = "Search captures (⌘F)"
            // Expanded at full width it collapses the filter segments into a pop-up.
            item.preferredWidthForSearchField = 220
            searchItem = item
            return item
        default:
            return nil
        }
    }

    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        model.selected
    }

    @objc private func filterChanged() {
        guard let index = filterItem?.selectedIndex, HistoryModel.Filter.allCases.indices.contains(index) else { return }
        model.filter = HistoryModel.Filter.allCases[index]
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        model.query = sender.stringValue
    }

    @objc private func revealSelection() {
        let urls = model.selected
        if urls.isEmpty {
            NSWorkspace.shared.open(Prefs.saveDirURL)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }
}
