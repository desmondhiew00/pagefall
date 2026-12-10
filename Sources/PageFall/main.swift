import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Page model

final class Page {
    let url: URL
    let aspect: CGFloat   // height / width
    let maxPixel: Int     // decode size cap (longest side)
    var op: Operation?
    var full = false      // full-resolution image is on the layer (vs. thumbnail placeholder)

    /// Created lazily on the main thread; pages themselves are built in the background.
    lazy var layer: CALayer = {
        let l = CALayer()
        l.contentsGravity = .resize
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return l
    }()

    init(url: URL, aspect: CGFloat, maxPixel: Int) {
        self.url = url
        self.aspect = aspect
        self.maxPixel = maxPixel
    }

    /// Reads only the image header: pixel size + orientation. No decode.
    static func probe(_ url: URL, targetWidthPx: CGFloat) -> Page? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              var w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              var h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else { return nil }
        if let o = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue, o >= 5 { swap(&w, &h) }
        // Never upscale; cap width to largest screen; stay under GPU texture limit (16384).
        let scale = min(1, targetWidthPx / w, 16384 / max(w, h))
        return Page(url: url, aspect: h / w, maxPixel: Int((max(w, h) * scale).rounded(.up)))
    }

    /// Full decode off main thread so the main thread only swaps layer contents.
    static func decode(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}

// MARK: - Library: folders, archives, chapters

enum Library {
    static let archiveExts: Set<String> = ["cbz", "zip"]

    static func key(_ u: URL) -> String { u.standardizedFileURL.path }
    static func isArchive(_ u: URL) -> Bool { archiveExts.contains(u.pathExtension.lowercased()) }
    static func isDir(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    static func isImage(_ u: URL) -> Bool { UTType(filenameExtension: u.pathExtension)?.conforms(to: .image) == true }

    static func naturalSort(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func contents(_ dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    /// Images in a folder; recursive for extracted archives (pages often sit in a subfolder).
    static func images(in dir: URL, recursive: Bool) -> [URL] {
        guard recursive else { return naturalSort(contents(dir).filter(isImage)) }
        var out: [URL] = []
        let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])
        while let u = e?.nextObject() as? URL {
            if u.lastPathComponent == "__MACOSX" { e?.skipDescendants(); continue }
            if (try? u.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }  // could point outside
            if isImage(u) { out.append(u) }
        }
        return naturalSort(out)
    }

    /// Chapter candidates in a series folder: subfolders and archives.
    static func chapters(in dir: URL) -> [URL] {
        naturalSort(contents(dir).filter { isArchive($0) || isDir($0) })
    }

    /// True if the archive stores any symlink entry (or can't be listed). Comics never need symlinks,
    /// and unzip would recreate them: a link to a folder outside the cache followed by an entry
    /// written "through" it could escape the extraction directory.
    static func hasSymlinks(_ url: URL) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        p.arguments = [url.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return true }
        let listing = out.fileHandleForReading.readDataToEndOfFile()   // read before waiting: avoids pipe deadlock
        p.waitUntilExit()
        guard p.terminationStatus <= 1 else { return true }            // 1 = warnings only
        // Entry lines start with the Unix mode string; symlinks start with "l".
        return String(decoding: listing, as: UTF8.self).split(separator: "\n").contains { $0.hasPrefix("l") }
    }

    /// Unzips into ~/Library/Caches/PageFall/<hash of path+mtime+size>; reuses earlier extraction.
    /// Info-ZIP unzip strips "../" and leading "/"; archives with symlinks are refused (see hasSymlinks).
    static func extract(_ url: URL) -> URL? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let stamp = "\(key(url))|\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(attrs[.size] ?? 0)"
        let name = SHA256.hash(data: Data(stamp.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let root = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PageFall", isDirectory: true)
        let dst = root.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: dst.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dst.path)  // keep fresh for pruning
            return dst
        }
        guard !hasSymlinks(url) else { return nil }
        let tmp = root.appendingPathComponent(name + ".partial", isDirectory: true)
        try? fm.removeItem(at: tmp)
        guard (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-qq", "-o", url.path, "-d", tmp.path]
        p.standardInput = FileHandle.nullDevice   // never block on a password prompt
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        p.waitUntilExit()
        guard p.terminationStatus <= 1, (try? fm.moveItem(at: tmp, to: dst)) != nil else {  // 1 = warnings only
            try? fm.removeItem(at: tmp)
            return nil
        }
        prune(root, keep: 20)
        return dst
    }

    private static func prune(_ root: URL, keep: Int) {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let byAge = dirs.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return a > b
        }
        byAge.dropFirst(keep).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    struct Loaded {
        let chapter: URL        // folder or archive being read
        let start: Double?      // nil = resume saved position
        let pages: [Page]
        let siblings: [URL]     // chapters next to this one
    }

    /// Resolves what to read (series folder → chapter, image → its folder, archive → extracted)
    /// and probes every page. Runs off the main thread.
    static func load(_ url: URL, targetWidthPx: CGFloat) -> Loaded {
        var chapter = url
        var startFile: URL?
        let files: [URL]
        if isArchive(url) {
            files = extract(url).map { images(in: $0, recursive: true) } ?? []
        } else if isDir(url) {
            let direct = images(in: url, recursive: false)
            let chs = direct.isEmpty ? chapters(in: url) : []
            if !chs.isEmpty {   // series folder: open last-read chapter, else the first
                let last = Settings.lastChapter[key(url)]
                return load(chs.first { key($0) == last } ?? chs[0], targetWidthPx: targetWidthPx)
            }
            files = direct
        } else {
            startFile = url
            chapter = url.deletingLastPathComponent()
            files = images(in: chapter, recursive: false)
        }

        var probed = [Page?](repeating: nil, count: files.count)
        probed.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: files.count) { i in
                buf[i] = Page.probe(files[i], targetWidthPx: targetWidthPx)
            }
        }
        let pages = probed.compactMap { $0 }
        let start = startFile.map { f in Double(pages.firstIndex { key($0.url) == key(f) } ?? 0) }
        return Loaded(chapter: chapter, start: start, pages: pages,
                      siblings: chapters(in: chapter.deletingLastPathComponent()))
    }
}

// MARK: - Settings

enum Settings {
    static let speeds: [Double] = [0.5, 0.75, 1, 1.5, 2, 3]
    static var scrollSpeed: Double {
        get { UserDefaults.standard.double(forKey: "scrollSpeed") }
        set { UserDefaults.standard.set(newValue, forKey: "scrollSpeed") }
    }
    static var showThumbs: Bool {
        get { UserDefaults.standard.bool(forKey: "showThumbs") }
        set { UserDefaults.standard.set(newValue, forKey: "showThumbs") }
    }
    static var fitHeight: Bool {
        get { UserDefaults.standard.bool(forKey: "fitHeight") }
        set { UserDefaults.standard.set(newValue, forKey: "fitHeight") }
    }
    /// Max page width as a fraction of the window width (0.3...1).
    static var maxWidth: Double {
        get { UserDefaults.standard.double(forKey: "maxWidth") }
        set { UserDefaults.standard.set(newValue, forKey: "maxWidth") }
    }
    /// Most recent first: folder or archive paths.
    static var recents: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recents") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(10)), forKey: "recents") }
    }
    /// Chapter path -> reading position (page index + fraction into that page).
    // ponytail: never pruned; entries are tiny, prune oldest if it ever matters.
    static var positions: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: "positions") ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue } }
        set { UserDefaults.standard.set(newValue, forKey: "positions") }
    }
    /// Series folder path -> last chapter path read in it.
    static var lastChapter: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "lastChapter") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "lastChapter") }
    }
    /// Chapters open in windows at quit, restored at next launch.
    /// Page number overlay while reading: 0 off, 1 full screen only, 2 always.
    static let pageNumberModes = ["Off", "Full Screen Only", "Always"]
    static var pageNumber: Int {
        get { UserDefaults.standard.integer(forKey: "pageNumber") }
        set { UserDefaults.standard.set(newValue, forKey: "pageNumber") }
    }
    static var openWindows: [String] {
        get { UserDefaults.standard.stringArray(forKey: "openWindows") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "openWindows") }
    }
    static func register() {
        UserDefaults.standard.register(defaults: ["scrollSpeed": 1.0, "showThumbs": true,
                                                  "fitHeight": false, "maxWidth": 1.0, "pageNumber": 1])
    }
}

/// Scales wheel/trackpad deltas. Setting FixedPt then Point (not the int field) scales
/// both line and precise scrolls exactly; momentum events carry the same fields.
func scaledScroll(_ e: NSEvent, by k: Double) -> NSEvent {
    guard let c = e.cgEvent?.copy() else { return e }
    for f: CGEventField in [.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
                            .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2] {
        c.setDoubleValueField(f, value: c.getDoubleValueField(f) * k)
    }
    return NSEvent(cgEvent: c) ?? e
}

// MARK: - Thumbnail cell

final class ThumbCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("thumb")
    let thumb = NSImageView()
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        thumb.imageScaling = .scaleProportionallyUpOrDown
        label.alignment = .center
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        addSubview(thumb)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 2, width: bounds.width, height: 14)
        thumb.frame = NSRect(x: 8, y: 18, width: bounds.width - 16, height: bounds.height - 22)
    }
}

// MARK: - Page number HUD (click-through)

final class HUDView: NSVisualEffectView {
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 8
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        alphaValue = 0
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Sidebar + reader side by side, HUD over the reader

final class SidebarContainer: NSView {
    let side: NSView, main: NSView, hud: NSView, sideWidth: CGFloat

    init(side: NSView, main: NSView, hud: NSView, sideWidth: CGFloat) {
        self.side = side; self.main = main; self.hud = hud; self.sideWidth = sideWidth
        super.init(frame: .zero)
        addSubview(side)
        addSubview(main)
        addSubview(hud)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = side.isHidden ? 0 : sideWidth
        side.frame = NSRect(x: 0, y: 0, width: w, height: bounds.height)
        main.frame = NSRect(x: w, y: 0, width: bounds.width - w, height: bounds.height)
        let s = hud.fittingSize
        hud.frame = NSRect(x: (main.frame.midX - s.width / 2).rounded(), y: 20, width: s.width, height: s.height)
    }
}

// MARK: - Document view: pages stacked vertically as CALayers

final class PagesView: NSView {
    private(set) var pages: [Page] = []
    private(set) var tops: [CGFloat] = []

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }
    required init?(coder: NSCoder) { fatalError() }

    func setPages(_ new: [Page]) {
        pages.forEach { $0.layer.removeFromSuperlayer() }
        pages = new
        tops = []   // stale until next layoutPages
        new.forEach { layer!.addSublayer($0.layer) }
    }

    /// Stacks pages in a centered column. Width = window width × maxWidth,
    /// further shrunk per page to fit the window height when fitHeight is on.
    func layoutPages(view: CGSize, fitHeight: Bool, maxWidth: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cap = view.width * maxWidth
        var y: CGFloat = 0
        tops = pages.map { p in
            let top = y
            let w = (fitHeight ? min(cap, view.height / p.aspect) : cap).rounded()
            let h = (w * p.aspect).rounded()
            p.layer.frame = CGRect(x: ((view.width - w) / 2).rounded(), y: y, width: w, height: h)
            y += h
            return top
        }
        CATransaction.commit()
        setFrameSize(NSSize(width: view.width, height: y))
    }

    /// Index of the page containing y (clamped).
    func index(at y: CGFloat) -> Int {
        var lo = 0, hi = tops.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if tops[mid] <= y { lo = mid } else { hi = mid - 1 }
        }
        return max(lo, 0)
    }

    private func send(_ action: Selector) { NSApp.sendAction(action, to: nil, from: self) }

    override func keyDown(with e: NSEvent) {
        guard let sv = enclosingScrollView else { return super.keyDown(with: e) }
        NSCursor.setHiddenUntilMouseMoves(true)
        let bare = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad]).isEmpty
        if bare {
            switch e.charactersIgnoringModifiers {
            case "f": window?.toggleFullScreen(nil); return
            case "t": send(#selector(ReaderWindowController.toggleThumbs(_:))); return
            case "]": send(#selector(ReaderWindowController.nextChapter(_:))); return
            case "[": send(#selector(ReaderWindowController.previousChapter(_:))); return
            default: break
            }
            if e.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {  // esc
                window?.toggleFullScreen(nil); return
            }
        }
        let clip = sv.contentView
        let page = clip.bounds.height * 0.9
        var y = clip.bounds.minY
        let forward = [121, 125, 124].contains(e.keyCode) || (e.keyCode == 49 && !e.modifierFlags.contains(.shift))
        if forward, clip.bounds.maxY >= frame.height - 1 {   // already at the end → next chapter
            return send(#selector(ReaderWindowController.nextChapter(_:)))
        }
        switch e.keyCode {
        case 49: y += e.modifierFlags.contains(.shift) ? -page : page  // space
        case 121: y += page                                            // page down
        case 116: y -= page                                            // page up
        case 125: y += 120 * Settings.scrollSpeed                      // down
        case 126: y -= 120 * Settings.scrollSpeed                      // up
        case 124 where !tops.isEmpty:                                  // right: next image
            let i = index(at: y + 1)
            y = i + 1 < tops.count ? tops[i + 1] : frame.height
        case 123 where !tops.isEmpty:                                  // left: previous image
            let i = index(at: y + 1)                                   // mid-page → snap to its top first
            y = y - tops[i] > 1 ? tops[i] : tops[max(i - 1, 0)]
        case 115: y = 0                                                // home
        case 119: y = frame.height                                     // end
        default: return super.keyDown(with: e)
        }
        let target = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).origin
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            clip.animator().setBoundsOrigin(target)
        }
    }
}

// MARK: - Reader window: one chapter with its own position, zoom, sidebar and loading queues

final class ReaderWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                    NSMenuItemValidation {
    let scrollView = NSScrollView()
    private let pagesView = PagesView()
    private let thumbScroll = NSScrollView()
    private let thumbTable = NSTableView()
    private let hud = HUDView()
    private var hudFade: DispatchWorkItem?
    private let thumbWidth: CGFloat = 120
    /// Small decodes shared by the sidebar and as placeholders while full pages load.
    private let thumbCache: NSCache<NSNumber, CGImage> = {
        let c = NSCache<NSNumber, CGImage>()
        c.totalCostLimit = 128 << 20
        return c
    }()
    private var thumbOps: [Int: Operation] = [:]
    private let thumbQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
        q.qualityOfService = .userInitiated
        return q
    }()
    private var generation = 0      // bumps on chapter open; drops stale async results
    private var openToken = 0       // latest open request wins
    private var currentPage = -1
    private var live = Set<Int>()   // pages with full image loaded or loading
    private(set) var chapter: URL?
    private var pending: URL?       // being loaded
    private var siblings: [URL] = []
    private var lastSize = CGSize.zero
    var onClose: ((ReaderWindowController) -> Void)?

    /// No chapter shown or loading: safe to reuse for the next open.
    var isEmpty: Bool { chapter == nil && pending == nil }

    /// Already showing (or loading) this path: the chapter itself or its series folder.
    func matches(_ key: String) -> Bool {
        [chapter, pending, chapter?.deletingLastPathComponent()].contains { $0.map(Library.key) == key }
    }

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 1000),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "PageFall"
        window.collectionBehavior = .fullScreenPrimary
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingIdentifier = "PageFall"   // windows can merge into tabs
        window.isReleasedWhenClosed = false     // owned by this controller
        window.delegate = self

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 1
        scrollView.maxMagnification = 8
        scrollView.backgroundColor = .black
        scrollView.documentView = pagesView
        scrollView.contentView.postsBoundsChangedNotifications = true

        thumbTable.addTableColumn(NSTableColumn(identifier: ThumbCell.id))
        thumbTable.headerView = nil
        thumbTable.style = .plain
        thumbTable.intercellSpacing = .zero
        thumbTable.backgroundColor = NSColor(white: 0.1, alpha: 1)
        thumbTable.refusesFirstResponder = true
        thumbTable.dataSource = self
        thumbTable.delegate = self
        thumbTable.target = self
        thumbTable.action = #selector(thumbClicked)
        thumbScroll.documentView = thumbTable
        thumbScroll.hasVerticalScroller = true
        thumbScroll.autohidesScrollers = true
        thumbScroll.isHidden = !Settings.showThumbs
        window.contentView = SidebarContainer(side: thumbScroll, main: scrollView, hud: hud, sideWidth: thumbWidth + 30)
        window.initialFirstResponder = pagesView

        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(sizeChanged),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    }
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ n: Notification) {
        savePosition()
        decodeQueue.cancelAllOperations()
        thumbQueue.cancelAllOperations()
        NotificationCenter.default.removeObserver(self)
        onClose?(self)
    }

    // MARK: Opening

    /// Loads in the background so big folders, archives or network drives never freeze the UI.
    func open(_ url: URL) {
        openToken += 1
        let token = openToken
        pending = url
        window?.title = "Loading \(url.lastPathComponent)…"
        let targetWidthPx = NSScreen.screens.map { $0.frame.width * $0.backingScaleFactor }.max() ?? 3000
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Library.load(url, targetWidthPx: targetWidthPx)
            DispatchQueue.main.async {
                guard token == self.openToken, self.window?.isVisible == true else { return }
                self.show(loaded)
            }
        }
    }

    private func show(_ l: Library.Loaded) {
        savePosition()   // for the chapter being left
        let key = Library.key(l.chapter)
        let saved = Settings.positions[key] ?? 0
        Settings.recents = [key] + Settings.recents.filter { $0 != key }
        Settings.lastChapter[Library.key(l.chapter.deletingLastPathComponent())] = key

        decodeQueue.cancelAllOperations()
        thumbQueue.cancelAllOperations()
        thumbOps.removeAll()
        thumbCache.removeAllObjects()
        live.removeAll()
        generation += 1
        currentPage = -1
        pending = nil
        chapter = l.chapter
        siblings = l.siblings
        pagesView.setPages(l.pages)
        thumbTable.reloadData()
        scrollView.magnification = 1
        relayout(force: true)
        scroll(toPosition: l.start ?? saved)
        window?.representedURL = l.chapter   // proxy icon + path menu in the title bar
        NSDocumentController.shared.noteNewRecentDocumentURL(l.chapter)
        if l.pages.isEmpty {
            window?.title = "\(l.chapter.lastPathComponent) — no images"
            flashHUD("No images")
        }
    }

    // MARK: Chapters

    /// Next/previous sibling that is an archive or a folder with images (skips unrelated folders).
    private func adjacentChapter(_ step: Int) -> URL? {
        guard let cur = chapter, let i = siblings.firstIndex(where: { Library.key($0) == Library.key(cur) }) else { return nil }
        var j = i + step
        while siblings.indices.contains(j) {
            let c = siblings[j]
            if Library.isArchive(c) || !Library.images(in: c, recursive: false).isEmpty { return c }
            j += step
        }
        return nil
    }

    @objc func nextChapter(_ s: Any?) {
        guard let c = adjacentChapter(1) else { return flashHUD("Last chapter") }
        open(c)
    }

    @objc func previousChapter(_ s: Any?) {
        guard let c = adjacentChapter(-1) else { return flashHUD("First chapter") }
        open(c)
    }

    // MARK: Go to page

    @objc func goToPage(_ s: Any?) {
        guard let window else { return }
        let n = pagesView.pages.count
        guard n > 0 else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Page"
        alert.informativeText = "Enter a page number (1–\(n))."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.stringValue = "\(currentPage + 1)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn,
                  let p = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
            self.scroll(toPosition: Double(min(max(p, 1), n) - 1))
            window.makeFirstResponder(self.pagesView)
        }
    }

    // MARK: HUD

    private func flashHUD(_ text: String) {
        hud.label.stringValue = text
        window?.contentView?.needsLayout = true
        hud.alphaValue = 1
        hudFade?.cancel()
        let fade = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup { $0.duration = 0.4; self?.hud.animator().alphaValue = 0 }
        }
        hudFade = fade
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: fade)
    }

    // MARK: Reading position

    /// Page index + fraction scrolled into it, measured at the top of the viewport.
    private func readingPosition() -> Double {
        guard !pagesView.tops.isEmpty else { return 0 }
        let y = scrollView.documentVisibleRect.minY
        let i = pagesView.index(at: y)
        let h = pagesView.pages[i].layer.frame.height
        return Double(i) + (h > 0 ? Double(min(max((y - pagesView.tops[i]) / h, 0), 0.999)) : 0)
    }

    private func scroll(toPosition pos: Double) {
        let tops = pagesView.tops
        guard !tops.isEmpty else { return scrollTo(y: 0) }
        let i = min(max(Int(pos), 0), tops.count - 1)
        scrollTo(y: tops[i] + CGFloat(pos - Double(i)) * pagesView.pages[i].layer.frame.height)
    }

    func savePosition() {
        guard let c = chapter, !pagesView.pages.isEmpty else { return }
        Settings.positions[Library.key(c)] = readingPosition()
    }

    // MARK: Layout & loading

    private func scrollTo(y: CGFloat) {
        let clip = scrollView.contentView
        let r = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size))
        clip.setBoundsOrigin(r.origin)
        scrollView.reflectScrolledClipView(clip)
        viewportChanged()
    }

    @objc private func sizeChanged() { relayout(force: false) }

    /// Called when page fit or max width changes app-wide.
    func applyLayoutSettings() {
        scrollView.magnification = 1
        relayout(force: true)
    }

    /// Re-fit pages to the window; keeps the reading position anchored to the current page.
    private func relayout(force: Bool) {
        let size = scrollView.contentView.frame.size  // unscaled by magnification
        guard size.width > 0, force || size != lastSize else { return }
        lastSize = size
        let pos = readingPosition()
        pagesView.layoutPages(view: size, fitHeight: Settings.fitHeight, maxWidth: CGFloat(Settings.maxWidth))
        scroll(toPosition: pos)
    }

    @objc private func viewportChanged() {
        let pages = pagesView.pages
        guard !pages.isEmpty, !pagesView.tops.isEmpty else { return }
        let vis = scrollView.documentVisibleRect
        let h = vis.height
        // ponytail: fixed windows (full ±2 screens, keep ±4, thumbs ±6); tune if memory or pop-in matters.
        let load = pagesView.index(at: vis.minY - 2 * h)...pagesView.index(at: vis.maxY + 2 * h)
        let keep = pagesView.index(at: vis.minY - 4 * h)...pagesView.index(at: vis.maxY + 4 * h)
        let ahead = pagesView.index(at: vis.minY - 6 * h)...pagesView.index(at: vis.maxY + 6 * h)

        for i in live where !keep.contains(i) {
            let p = pages[i]
            p.op?.cancel()
            p.op = nil
            p.full = false
            p.layer.contents = nil
            live.remove(i)
        }

        // Thumbnails first (cheap), so pages show a blurry placeholder instead of black while decoding.
        let sidebarRows = thumbScroll.isHidden ? NSRange() : thumbTable.rows(in: thumbScroll.contentView.bounds)
        for (i, op) in thumbOps where !ahead.contains(i) && !NSLocationInRange(i, sidebarRows) {
            op.cancel()
            thumbOps[i] = nil
        }
        ahead.forEach(requestThumb)

        let center = pagesView.index(at: vis.midY)
        for i in load.sorted(by: { abs($0 - center) < abs($1 - center) }) where !live.contains(i) {
            live.insert(i)
            let p = pages[i]
            if let t = thumbCache.object(forKey: i as NSNumber) { p.layer.contents = t }
            let op = BlockOperation()
            op.addExecutionBlock { [weak op, weak p] in
                guard let op, let p, !op.isCancelled, let img = Page.decode(p.url, maxPixel: p.maxPixel) else { return }
                DispatchQueue.main.async {
                    guard !op.isCancelled, p.op === op else { return }
                    p.full = true
                    p.layer.contents = img
                }
            }
            op.queuePriority = i == center ? .veryHigh : .normal
            p.op = op
            decodeQueue.addOperation(op)
        }

        if center != currentPage {
            currentPage = center
            let name = chapter?.lastPathComponent ?? ""
            window?.title = "\(name) — \(center + 1)/\(pages.count)"
            let fullScreen = window?.styleMask.contains(.fullScreen) == true
            if Settings.pageNumber == 2 || (Settings.pageNumber == 1 && fullScreen) {
                flashHUD("\(center + 1) / \(pages.count)")
            }
            thumbTable.selectRowIndexes([center], byExtendingSelection: false)
            centerThumb(center)
            savePosition()
        }
    }

    // MARK: Thumbnails

    private func requestThumb(_ i: Int) {
        guard thumbCache.object(forKey: i as NSNumber) == nil, thumbOps[i] == nil else { return }
        let p = pagesView.pages[i], gen = generation
        let px = Int(thumbWidth * 2 * min(max(p.aspect, 1), 2))
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            let cg = (op?.isCancelled ?? true) ? nil : Page.decode(p.url, maxPixel: px)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if self.thumbOps[i] === op { self.thumbOps[i] = nil }
                guard let cg else { return }
                self.thumbCache.setObject(cg, forKey: i as NSNumber, cost: cg.bytesPerRow * cg.height)
                if self.live.contains(i), !p.full { p.layer.contents = cg }
                if let cell = self.thumbTable.view(atColumn: 0, row: i, makeIfNecessary: false) as? ThumbCell {
                    cell.thumb.image = NSImage(cgImage: cg, size: .zero)
                }
            }
        }
        thumbOps[i] = op
        thumbQueue.addOperation(op)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { pagesView.pages.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        thumbWidth * min(pagesView.pages[row].aspect, 2) + 22   // cap very long strips
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ThumbCell.id, owner: nil) as? ThumbCell ?? ThumbCell()
        cell.label.stringValue = "\(row + 1)"
        if let cg = thumbCache.object(forKey: row as NSNumber) {
            cell.thumb.image = NSImage(cgImage: cg, size: .zero)
        } else {
            cell.thumb.image = nil
            requestThumb(row)
        }
        return cell
    }

    private func centerThumb(_ row: Int) {
        let clip = thumbScroll.contentView
        let y = thumbTable.rect(ofRow: row).midY - clip.bounds.height / 2
        clip.setBoundsOrigin(clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).origin)
        thumbScroll.reflectScrolledClipView(clip)
    }

    @objc private func thumbClicked() {
        let row = thumbTable.clickedRow
        guard row >= 0 else { return }
        scrollTo(y: pagesView.tops[row])
        window?.makeFirstResponder(pagesView)
    }

    /// This window's sidebar; also becomes the default for new windows.
    @objc func toggleThumbs(_ s: Any?) {
        setSidebar(visible: thumbScroll.isHidden)
        Settings.showThumbs = !thumbScroll.isHidden
        AppDelegate.shared.syncSettingsUI()
    }

    func setSidebar(visible: Bool) {
        thumbScroll.isHidden = !visible
        window?.contentView?.needsLayout = true
        if visible, currentPage >= 0 { centerThumb(currentPage) }
    }

    // MARK: Zoom

    private func zoom(to m: CGFloat) {
        let vis = scrollView.documentVisibleRect
        scrollView.setMagnification(m, centeredAt: NSPoint(x: vis.midX, y: vis.midY))
    }
    @objc func zoomIn(_ s: Any?) { zoom(to: scrollView.magnification * 1.25) }
    @objc func zoomOut(_ s: Any?) { zoom(to: scrollView.magnification / 1.25) }
    @objc func actualSize(_ s: Any?) { zoom(to: 1) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleThumbs(_:)):
            item.state = thumbScroll.isHidden ? .off : .on
        case #selector(goToPage(_:)):
            return !pagesView.pages.isEmpty
        case #selector(nextChapter(_:)), #selector(previousChapter(_:)):
            return chapter != nil
        default: break
        }
        return true
    }
}

// MARK: - App: menus, settings, recents; routes opens to reader windows

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }

    private var readers: [ReaderWindowController] = []
    private var scrollMonitor: Any?

    private var settingsWindow: NSWindow?
    private let fitPopup = NSPopUpButton()
    private let speedPopup = NSPopUpButton()
    private let pageNumberPopup = NSPopUpButton()
    private let widthSlider = NSSlider(value: 100, minValue: 30, maxValue: 100, target: nil, action: nil)
    private let widthLabel = NSTextField(labelWithString: "")
    private let thumbsCheck = NSButton(checkboxWithTitle: "Show thumbnail sidebar", target: nil, action: nil)

    func applicationWillFinishLaunching(_ n: Notification) {
        Settings.register()
        buildMenu()
        updateScrollMonitor()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        let args = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        args.forEach { open(URL(fileURLWithPath: $0)) }
        // Finder/Dock opens arrive around launch; only restore if nothing was asked for.
        DispatchQueue.main.async {
            guard self.readers.isEmpty else { return }
            let fm = FileManager.default
            let restore = Settings.openWindows.filter { fm.fileExists(atPath: $0) }
            let fallback = Settings.recents.first.map { [$0] }?.filter { fm.fileExists(atPath: $0) } ?? []
            let paths = restore.isEmpty ? fallback : restore
            if paths.isEmpty { self.openDocument(nil) }
            paths.forEach { self.open(URL(fileURLWithPath: $0)) }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        readers.forEach { $0.savePosition() }
        Settings.openWindows = readers.compactMap { $0.chapter.map(Library.key) }
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        urls.forEach(open)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    // MARK: Opening

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder, .zip] + [UTType(filenameExtension: "cbz")].compactMap { $0 }
        panel.message = "Choose folders, .cbz/.zip files, or an image — each opens in its own window"
        panel.begin { r in
            if r == .OK { panel.urls.forEach(self.open) }
        }
    }

    /// Already open → bring that window forward; otherwise reuse an empty window or make a new one.
    func open(_ url: URL) {
        if let r = readers.first(where: { $0.matches(Library.key(url)) }) {
            r.showWindow(nil)
            return
        }
        let r = readers.first(where: \.isEmpty) ?? newReader()
        r.open(url)
        r.showWindow(nil)
    }

    private func newReader() -> ReaderWindowController {
        let r = ReaderWindowController()
        let w = r.window!
        if let front = readers.compactMap(\.window).first(where: \.isKeyWindow) ?? readers.last?.window {
            w.setFrame(front.frame.offsetBy(dx: 26, dy: -26), display: false)   // cascade
        } else {
            w.center()
            w.setFrameAutosaveName("MainWindow")
        }
        r.onClose = { [weak self] closed in self?.readers.removeAll { $0 === closed } }
        readers.append(r)
        return r
    }

    @objc private func openRecent(_ item: NSMenuItem) {
        guard let path = item.representedObject as? String else { return }
        open(URL(fileURLWithPath: path))
    }

    @objc private func clearRecents(_ s: Any?) { Settings.recents = [] }

    /// Rebuilds File ▸ Open Recent each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for path in Settings.recents where FileManager.default.fileExists(atPath: path) {
            let item = NSMenuItem(title: (path as NSString).lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = path
            item.toolTip = path
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(NSMenuItem(title: "Clear Menu", action: #selector(clearRecents(_:)), keyEquivalent: ""))
    }

    // MARK: Page fit (app-wide)

    @objc func fitWidth(_ s: Any?) { setFit(height: false) }
    @objc func fitHeight(_ s: Any?) { setFit(height: true) }
    @objc private func fitPopupChanged(_ s: NSPopUpButton) { setFit(height: s.indexOfSelectedItem == 1) }

    private func setFit(height: Bool) {
        Settings.fitHeight = height
        readers.forEach { $0.applyLayoutSettings() }
        syncSettingsUI()
    }

    @objc private func widthChanged(_ s: NSSlider) {
        Settings.maxWidth = (s.doubleValue / 5).rounded() * 5 / 100   // 5% steps
        readers.forEach { $0.applyLayoutSettings() }
        syncSettingsUI()
    }

    @objc private func thumbsCheckChanged(_ s: NSButton) {
        Settings.showThumbs = s.state == .on
        readers.forEach { $0.setSidebar(visible: Settings.showThumbs) }
    }

    // MARK: Scroll speed (app-wide)

    @objc func setScrollSpeed(_ item: NSMenuItem) { applySpeed(item.representedObject as? Double ?? 1) }
    @objc private func speedPopupChanged(_ s: NSPopUpButton) { applySpeed(Settings.speeds[s.indexOfSelectedItem]) }
    @objc private func pageNumberPopupChanged(_ s: NSPopUpButton) { Settings.pageNumber = s.indexOfSelectedItem }

    private func applySpeed(_ k: Double) {
        Settings.scrollSpeed = k
        updateScrollMonitor()
        syncSettingsUI()
    }

    /// Monitor only installed when speed != 1, so default scrolling stays fully native.
    private func updateScrollMonitor() {
        if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
        guard Settings.scrollSpeed != 1 else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
            guard let reader = e.window?.windowController as? ReaderWindowController,
                  let hit = e.window?.contentView?.hitTest(e.locationInWindow),
                  hit.isDescendant(of: reader.scrollView) else { return e }
            return scaledScroll(e, by: Settings.scrollSpeed)
        }
    }

    // MARK: Settings window

    @objc func showSettings(_ s: Any?) {
        if settingsWindow == nil {
            fitPopup.addItems(withTitles: ["Fit Width", "Fit Height"])
            fitPopup.target = self
            fitPopup.action = #selector(fitPopupChanged(_:))
            speedPopup.addItems(withTitles: Settings.speeds.map { "\($0.formatted())×" })
            speedPopup.target = self
            speedPopup.action = #selector(speedPopupChanged(_:))
            pageNumberPopup.addItems(withTitles: Settings.pageNumberModes)
            pageNumberPopup.target = self
            pageNumberPopup.action = #selector(pageNumberPopupChanged(_:))
            widthSlider.target = self
            widthSlider.action = #selector(widthChanged(_:))
            widthSlider.widthAnchor.constraint(equalToConstant: 180).isActive = true
            widthLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            thumbsCheck.target = self
            thumbsCheck.action = #selector(thumbsCheckChanged(_:))

            let label = { (s: String) in NSTextField(labelWithString: s) }
            let grid = NSGridView(views: [
                [label("Page fit:"), fitPopup],
                [label("Max page width:"), NSStackView(views: [widthSlider, widthLabel])],
                [label("Scroll speed:"), speedPopup],
                [label("Page number:"), pageNumberPopup],
                [NSGridCell.emptyContentView, thumbsCheck],
            ])
            grid.rowSpacing = 12
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            grid.translatesAutoresizingMaskIntoConstraints = false

            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "PageFall Settings"
            w.isReleasedWhenClosed = false
            w.tabbingMode = .disallowed
            w.isExcludedFromWindowsMenu = true
            let content = NSView()
            content.addSubview(grid)
            NSLayoutConstraint.activate([
                grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
                grid.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
                grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            ])
            w.contentView = content
            w.center()
            settingsWindow = w
        }
        syncSettingsUI()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Settings can change from menu, keys or the window; keep the window's controls in step.
    func syncSettingsUI() {
        guard settingsWindow != nil else { return }
        fitPopup.selectItem(at: Settings.fitHeight ? 1 : 0)
        speedPopup.selectItem(at: Settings.speeds.firstIndex(of: Settings.scrollSpeed) ?? 2)
        pageNumberPopup.selectItem(at: Settings.pageNumber)
        widthSlider.doubleValue = Settings.maxWidth * 100
        widthLabel.stringValue = "\(Int((Settings.maxWidth * 100).rounded()))%"
        thumbsCheck.state = Settings.showThumbs ? .on : .off
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setScrollSpeed(_:)):
            item.state = (item.representedObject as? Double) == Settings.scrollSpeed ? .on : .off
        case #selector(fitWidth(_:)):
            item.state = Settings.fitHeight ? .off : .on
        case #selector(fitHeight(_:)):
            item.state = Settings.fitHeight ? .on : .off
        default: break
        }
        return true
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            main.addItem(item)
        }
        func mi(_ t: String, _ a: Selector, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let speedMenu = NSMenuItem(title: "Scroll Speed", action: nil, keyEquivalent: "")
        speedMenu.submenu = NSMenu(title: "Scroll Speed")
        for s in Settings.speeds {
            let i = NSMenuItem(title: "\(s.formatted())×", action: #selector(setScrollSpeed(_:)), keyEquivalent: "")
            i.representedObject = s
            speedMenu.submenu!.addItem(i)
        }
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = NSMenu(title: "Open Recent")
        recentItem.submenu!.delegate = self

        sub("PageFall", [mi("About PageFall", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
                         .separator(),
                         mi("Settings…", #selector(showSettings(_:)), ","),
                         .separator(),
                         mi("Hide PageFall", #selector(NSApplication.hide(_:)), "h"),
                         mi("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                         mi("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
                         .separator(),
                         mi("Quit PageFall", #selector(NSApplication.terminate(_:)), "q")])
        sub("File", [mi("Open…", #selector(openDocument(_:)), "o"),
                     recentItem,
                     .separator(),
                     mi("Close Window", #selector(NSWindow.performClose(_:)), "w")])
        sub("View", [mi("Fit Width", #selector(fitWidth(_:)), "1"),
                     mi("Fit Height", #selector(fitHeight(_:)), "2"),
                     .separator(),
                     mi("Zoom In", #selector(ReaderWindowController.zoomIn(_:)), "="),
                     mi("Zoom Out", #selector(ReaderWindowController.zoomOut(_:)), "-"),
                     mi("Actual Size", #selector(ReaderWindowController.actualSize(_:)), "0"),
                     .separator(),
                     mi("Show Thumbnails", #selector(ReaderWindowController.toggleThumbs(_:)), "s", [.command, .control]),
                     speedMenu,
                     .separator(),
                     mi("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        sub("Go", [mi("Go to Page…", #selector(ReaderWindowController.goToPage(_:)), "g"),
                   .separator(),
                   mi("Next Chapter", #selector(ReaderWindowController.nextChapter(_:)), "]"),
                   mi("Previous Chapter", #selector(ReaderWindowController.previousChapter(_:)), "[")])
        sub("Window", [mi("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                       mi("Zoom", #selector(NSWindow.performZoom(_:)), ""),
                       .separator(),
                       mi("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "")])
        NSApp.mainMenu = main
        NSApp.windowsMenu = main.items.last?.submenu
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
