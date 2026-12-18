// LocalShot — video editor: trim, timed annotations (with fade in/out),
// spotlight and blur, exported as a new .mp4. Everything runs on-device.

import AVFoundation
import Carbon.HIToolbox
import Cocoa
import CoreImage
import UniformTypeIdentifiers

// MARK: - Model

enum EditorTool: Int, CaseIterable {
    case move, arrow, line, rect, pen, marker, text, spotlight, blur

    var title: String {
        switch self {
        case .move: return "Move (V)"
        case .arrow: return "Arrow (A)"
        case .line: return "Line (L)"
        case .rect: return "Box (R)"
        case .pen: return "Pen (P)"
        case .marker: return "Marker (M)"
        case .text: return "Text (T)"
        case .spotlight: return "Spotlight (S)"
        case .blur: return "Blur (B)"
        }
    }

    var symbol: String {
        switch self {
        case .move: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rect: return "rectangle"
        case .pen: return "scribble"
        case .marker: return "highlighter"
        case .text: return "textformat"
        case .spotlight: return "flashlight.on.fill"
        case .blur: return "eye.slash"
        }
    }

    var shapeTool: Tool? {
        switch self {
        case .arrow: return .arrow
        case .line: return .line
        case .rect: return .rect
        case .pen: return .pen
        case .marker: return .marker
        case .text: return .text
        default: return nil
        }
    }

    static let shortcuts: [String: EditorTool] = [
        "v": .move, "a": .arrow, "l": .line, "r": .rect, "p": .pen,
        "m": .marker, "t": .text, "s": .spotlight, "b": .blur,
    ]
}

enum EffectKind: Int {
    case shape, spotlight, blur

    var drawOrder: Int {
        switch self {
        case .blur: return 0
        case .spotlight: return 1
        case .shape: return 2
        }
    }
}

/// An annotation that is visible from `start` to `end` (seconds in the source video).
/// Coordinates are video pixels with a top-left origin.
struct TimedAnnotation {
    var id = UUID()
    var shape: Annotation
    var kind: EffectKind
    var start: Double
    var end: Double
    var fade: Bool

    func opacity(at t: Double) -> CGFloat {
        timedOpacity(t, start: start, end: end, fade: fade)
    }

    var label: String {
        switch kind {
        case .spotlight: return "Spotlight"
        case .blur: return "Blur"
        case .shape:
            switch shape.tool {
            case .pen: return "Pen"
            case .line: return "Line"
            case .arrow: return "Arrow"
            case .rect: return "Box"
            case .marker: return "Marker"
            case .text: return "“\(shape.text)”"
            }
        }
    }
}

/// 0…1 visibility at time `t`; with `fade`, ramps in and out over up to 0.35 s.
func timedOpacity(_ t: Double, start: Double, end: Double, fade: Bool) -> CGFloat {
    guard t >= start, t <= end else { return 0 }
    guard fade else { return 1 }
    let d = min(0.35, (end - start) / 3)
    guard d > 0 else { return 1 }
    return CGFloat(max(0, min(1, (t - start) / d, (end - t) / d)))
}

/// Scales an annotation around its centre (text changes font size).
@MainActor
func scaleAnnotation(_ a: Annotation, by factor: CGFloat) -> Annotation {
    var out = a
    let b = annotationBounds(a)
    let c = CGPoint(x: b.midX, y: b.midY)
    if a.tool == .text {
        out.fontSize = min(max(8, a.fontSize * factor), 600)
        let k = out.fontSize / a.fontSize
        out.points = [CGPoint(x: c.x - b.width * k / 2, y: c.y - b.height * k / 2)]
    } else {
        out.points = a.points.map { CGPoint(x: c.x + ($0.x - c.x) * factor, y: c.y + ($0.y - c.y) * factor) }
    }
    return out
}

extension Settings {
    static var openEditorAfterRecording: Bool {
        get { UserDefaults.standard.object(forKey: "openEditorAfterRecording") == nil
            ? true : UserDefaults.standard.bool(forKey: "openEditorAfterRecording") }
        set { UserDefaults.standard.set(newValue, forKey: "openEditorAfterRecording") }
    }

    static var editorFade: Bool {
        get { UserDefaults.standard.object(forKey: "editorFade") == nil
            ? true : UserDefaults.standard.bool(forKey: "editorFade") }
        set { UserDefaults.standard.set(newValue, forKey: "editorFade") }
    }
}

// MARK: - Editor window

@MainActor
final class VideoEditor: NSObject, NSWindowDelegate {
    private(set) var sourceURL: URL
    private var asset: AVURLAsset
    let player: AVPlayer
    private(set) var videoSize = CGSize(width: 1920, height: 1080)
    private(set) var duration: Double = 1
    private(set) var trimStart: Double = 0
    private(set) var trimEnd: Double = 1
    private(set) var currentTime: Double = 0

    var items: [TimedAnnotation] = [] {
        didSet { refresh() }
    }
    var selectedID: UUID? {
        didSet {
            refresh()
            syncFadeCheckbox()
        }
    }
    private(set) var tool: EditorTool = .arrow
    private(set) var colorIndex = 0
    var color: NSColor { palette[colorIndex] }
    var lineWidth: CGFloat = 6
    var fontSize: CGFloat = 48
    private var history: [[TimedAnnotation]] = []
    var onClose: ((VideoEditor) -> Void)?

    private var window: NSWindow!
    private var canvas: EditorCanvas!
    private var strip: TrimStripView!
    private var lanes: LanesView!
    private var playButton: NSButton!
    private var timeLabel: NSTextField!
    private var fadeCheckbox: NSButton!
    private var exportButton: NSButton!
    private var renameButton: NSButton!
    private var titleButton: TitleNameButton!
    private var renamePopover: NSPopover?
    private var spinner: NSProgressIndicator!
    private var toolButtons: [NSButton] = []
    private var swatches: [NSButton] = []
    private var timeObserver: Any?

    /// A recording that was just made: the editor offers to discard it.
    private let fresh: Bool

    init(url: URL, fresh: Bool = false) {
        sourceURL = url
        self.fresh = fresh
        asset = AVURLAsset(url: url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        super.init()
    }

    func show() async {
        do {
            duration = max(0.1, try await asset.load(.duration).seconds)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                let r = CGRect(origin: .zero, size: natural).applying(transform)
                videoSize = CGSize(width: abs(r.width), height: abs(r.height))
            }
        } catch {
            presentError("Couldn't open the video", error.localizedDescription)
            onClose?(self)
            return
        }
        trimEnd = duration
        lineWidth = max(3, (videoSize.height / 150).rounded())
        fontSize = max(18, (videoSize.height / 20).rounded())

        buildWindow()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(canvas)
        strip.loadThumbnails(asset: asset, duration: duration)

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30),
                                                      queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.playerTimeChanged(time.seconds) }
        }
        refresh()
    }

    // MARK: UI

    private func buildWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 820),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Edit — \(sourceURL.lastPathComponent)"
        w.titleVisibility = .hidden   // replaced by the clickable name below
        w.minSize = NSSize(width: 860, height: 600)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        window = w

        // Tools, colours, fade, export
        var toolbarViews: [NSView] = []
        for t in EditorTool.allCases {
            let img = NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title) ?? NSImage()
            let b = NSButton(image: img, target: self, action: #selector(toolTapped(_:)))
            b.setButtonType(.pushOnPushOff)
            b.bezelStyle = .recessed
            b.tag = t.rawValue
            b.toolTip = t.title
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            toolButtons.append(b)
            toolbarViews.append(b)
        }
        toolbarViews.append(spacer(12))
        for (i, c) in palette.enumerated() {
            let b = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
            b.isBordered = false
            b.tag = i
            b.wantsLayer = true
            b.layer?.backgroundColor = c.cgColor
            b.layer?.cornerRadius = 9
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 18).isActive = true
            b.heightAnchor.constraint(equalToConstant: 18).isActive = true
            swatches.append(b)
            toolbarViews.append(b)
        }
        toolbarViews.append(spacer(12))
        fadeCheckbox = NSButton(checkboxWithTitle: "Fade in/out", target: self, action: #selector(fadeToggled))
        fadeCheckbox.toolTip = "Fade the selected annotation (and new ones) in and out"
        toolbarViews.append(fadeCheckbox)

        let flexible = NSView()
        flexible.setContentHuggingPriority(.init(1), for: .horizontal)
        toolbarViews.append(flexible)

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        toolbarViews.append(spinner)
        renameButton = NSButton(title: "Rename…", target: self, action: #selector(renameTapped))
        renameButton.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: "Rename")
        renameButton.imagePosition = .imageLeading
        renameButton.keyEquivalent = "r"
        renameButton.keyEquivalentModifierMask = [.command]
        renameButton.toolTip = "Rename the recording file (⌘R)"
        toolbarViews.append(renameButton)
        if fresh {
            let discard = NSButton(title: "Discard", target: self, action: #selector(discardTapped))
            discard.contentTintColor = .systemRed
            discard.toolTip = "Throw this recording away (moves it to the Trash)"
            toolbarViews.append(discard)
        }
        exportButton = NSButton(title: "Export MP4", target: self, action: #selector(exportTapped))
        exportButton.bezelColor = .controlAccentColor
        exportButton.keyEquivalent = "e"
        exportButton.keyEquivalentModifierMask = [.command]
        exportButton.toolTip = "Export the trimmed video with annotations (⌘E)"
        toolbarViews.append(exportButton)

        let toolbar = NSStackView(views: toolbarViews)
        toolbar.orientation = .horizontal
        toolbar.spacing = 4
        toolbar.alignment = .centerY

        // Video + drawing canvas
        let playerView = PlayerContainerView(player: player)
        canvas = EditorCanvas(frame: .zero)
        canvas.editor = self
        playerView.addSubview(canvas)
        playerView.setContentHuggingPriority(.init(1), for: .vertical)
        playerView.setContentCompressionResistancePriority(.init(1), for: .vertical)
        playerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        // Transport
        playButton = NSButton(image: NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play") ?? NSImage(),
                              target: self, action: #selector(playTapped))
        playButton.bezelStyle = .recessed
        playButton.toolTip = "Play / pause (Space)"
        timeLabel = NSTextField(labelWithString: "0:00.0 / 0:00.0")
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let hint = NSTextField(labelWithString:
            "Drag the yellow ends to trim · Drag bars below to time annotations · Double-click text to edit · Drag handles or scroll to resize · Delete removes · ⌘Z undo")
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.toolTip = hint.stringValue
        hint.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let transport = NSStackView(views: [playButton, timeLabel, spacer(12), hint])
        transport.orientation = .horizontal
        transport.alignment = .centerY
        transport.spacing = 8

        // Trim strip + annotation lanes
        strip = TrimStripView(frame: .zero)
        strip.editor = self
        strip.heightAnchor.constraint(equalToConstant: 64).isActive = true

        lanes = LanesView(frame: NSRect(x: 0, y: 0, width: 800, height: 120))
        lanes.editor = self
        lanes.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = lanes
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(white: 0.12, alpha: 1)
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true

        let stack = NSStackView(views: [toolbar, playerView, transport, strip, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [toolbar, playerView, transport, strip, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        for v in [toolbar, transport, strip, scroll] as [NSView] {
            v.setContentHuggingPriority(.required, for: .vertical)
        }

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        w.contentView = root
        installTitleButton()
        refreshToolbar()
        syncFadeCheckbox()
    }

    private func spacer(_ width: CGFloat) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        return v
    }

    func refresh() {
        guard window != nil else { return }
        canvas.needsDisplay = true
        strip.needsDisplay = true
        lanes.updateHeight()
        lanes.needsDisplay = true
        timeLabel.stringValue = "\(format(currentTime)) / \(format(duration))   ·   trimmed \(format(trimEnd - trimStart))"
    }

    private func format(_ t: Double) -> String {
        let t = max(0, t)
        return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
    }

    private func refreshToolbar() {
        for b in toolButtons { b.state = b.tag == tool.rawValue ? .on : .off }
        for b in swatches {
            let active = b.tag == colorIndex
            b.layer?.borderWidth = active ? 3 : 1
            b.layer?.borderColor = active ? NSColor.controlAccentColor.cgColor : NSColor(white: 0.5, alpha: 0.6).cgColor
        }
    }

    private func syncFadeCheckbox() {
        guard fadeCheckbox != nil else { return }
        if let id = selectedID, let item = item(id) {
            fadeCheckbox.state = item.fade ? .on : .off
        } else {
            fadeCheckbox.state = Settings.editorFade ? .on : .off
        }
    }

    // MARK: Actions

    @objc private func toolTapped(_ sender: NSButton) {
        if let t = EditorTool(rawValue: sender.tag) { setTool(t) }
    }

    func setTool(_ t: EditorTool) {
        canvas?.commitText()
        tool = t
        if t != .move { selectedID = nil }
        refreshToolbar()
        window.invalidateCursorRects(for: canvas)
    }

    @objc private func colorTapped(_ sender: NSButton) {
        colorIndex = sender.tag
        refreshToolbar()
        if let id = selectedID, var it = item(id), it.kind == .shape {
            pushHistory()
            it.shape.color = color
            update(it)
        }
        canvas.textColorChanged(color)
    }

    @objc private func fadeToggled() {
        let on = fadeCheckbox.state == .on
        if let id = selectedID, var it = item(id) {
            pushHistory()
            it.fade = on
            update(it)
        } else {
            Settings.editorFade = on
        }
    }

    @objc private func playTapped() { togglePlay() }

    func togglePlay() {
        if player.rate > 0 {
            pause()
        } else {
            if currentTime >= trimEnd - 0.05 || currentTime < trimStart { seek(trimStart) }
            player.play()
            playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause")
        }
    }

    func pause() {
        player.pause()
        playButton?.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
    }

    func seek(_ t: Double) {
        currentTime = min(max(0, t), duration)
        player.seek(to: CMTime(seconds: currentTime, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        refresh()
    }

    func step(frames: Int) {
        pause()
        seek(currentTime + Double(frames) / 30)
    }

    private func playerTimeChanged(_ t: Double) {
        guard t.isFinite else { return }
        if player.rate > 0 {
            currentTime = t
            if t >= trimEnd {
                pause()
                seek(trimEnd)
                return
            }
            refresh()
        }
    }

    func setTrim(start: Double? = nil, end: Double? = nil) {
        if let s = start { trimStart = min(max(0, s), trimEnd - 0.3) }
        if let e = end { trimEnd = max(min(duration, e), trimStart + 0.3) }
        pause()
        seek(start != nil ? trimStart : trimEnd)
    }

    // MARK: Items & undo

    func item(_ id: UUID) -> TimedAnnotation? { items.first { $0.id == id } }

    func update(_ it: TimedAnnotation) {
        if let i = items.firstIndex(where: { $0.id == it.id }) { items[i] = it }
    }

    func pushHistory() {
        history.append(items)
        if history.count > 200 { history.removeFirst() }
    }

    func dropLastHistory() { _ = history.popLast() }

    func undo() {
        guard let prev = history.popLast() else { NSSound.beep(); return }
        items = prev
        if let id = selectedID, item(id) == nil { selectedID = nil }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        pushHistory()
        items.removeAll { $0.id == id }
        selectedID = nil
    }

    /// Default time range for a new annotation: 3 s from the playhead, inside the trim.
    func newRange() -> (Double, Double) {
        var start = min(max(currentTime, trimStart), trimEnd)
        if trimEnd - start < 0.5 { start = max(trimStart, trimEnd - 3) }
        return (start, min(trimEnd, start + 3))
    }

    // MARK: Rename

    /// A clickable file name centred in the title bar, like QuickTime Player.
    private func installTitleButton() {
        guard let titlebar = window.standardWindowButton(.closeButton)?.superview else {
            window.titleVisibility = .visible
            return
        }
        let b = TitleNameButton(target: self, action: #selector(titleTapped))
        b.name = sourceURL.lastPathComponent
        b.translatesAutoresizingMaskIntoConstraints = false
        titlebar.addSubview(b)
        NSLayoutConstraint.activate([
            b.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
            b.centerYAnchor.constraint(equalTo: titlebar.centerYAnchor),
            b.widthAnchor.constraint(lessThanOrEqualTo: titlebar.widthAnchor, constant: -160),
        ])
        titleButton = b
    }

    @objc private func titleTapped() {
        if let p = renamePopover, p.isShown { p.performClose(nil); return }
        canvas.commitText()
        pause()
        let vc = RenamePopoverController(name: sourceURL.deletingPathExtension().lastPathComponent,
                                         folder: sourceURL.deletingLastPathComponent())
        vc.onCommit = { [weak self] name, folder in self?.rename(to: name, in: folder) }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.delegate = vc
        renamePopover = p
        p.show(relativeTo: titleButton.bounds, of: titleButton, preferredEdge: .maxY)
    }

    /// Rename… button and ⌘R open the same title-bar popover as clicking the name.
    @objc private func renameTapped() {
        if let p = renamePopover, p.isShown { return }
        titleTapped()
    }

    /// Renames and/or moves the video to `folder` (nil = keep its current folder).
    private func rename(to rawName: String, in folder: URL? = nil) {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = sourceURL.pathExtension
        if !ext.isEmpty, name.lowercased().hasSuffix("." + ext.lowercased()) {
            name = String(name.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        let oldURL = sourceURL
        let oldFolder = oldURL.deletingLastPathComponent().standardizedFileURL
        let targetFolder = (folder ?? oldFolder).standardizedFileURL
        let moving = targetFolder.path != oldFolder.path
        if name.isEmpty { name = oldURL.deletingPathExtension().lastPathComponent }
        guard name != oldURL.deletingPathExtension().lastPathComponent || moving else { return }
        guard !name.contains("/"), !name.contains(":"), !name.hasPrefix(".") else {
            presentError("Couldn't rename the file", "The name can't contain “/” or “:” or start with a dot.")
            return
        }

        var newURL = targetFolder.appendingPathComponent(name)
        if !ext.isEmpty { newURL.appendPathExtension(ext) }
        // Allow changing only the letter case on case-insensitive volumes.
        let caseOnly = newURL.path.lowercased() == oldURL.path.lowercased()
        if !caseOnly, FileManager.default.fileExists(atPath: newURL.path) {
            presentError("Couldn't rename the file",
                         "“\(newURL.lastPathComponent)” already exists in “\(FileManager.default.displayName(atPath: targetFolder.path))”.")
            return
        }
        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
        } catch {
            presentError("Couldn't rename the file", error.localizedDescription)
            return
        }

        // Re-open the video at its new location, keeping the playhead.
        sourceURL = newURL
        asset = AVURLAsset(url: newURL)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        seek(currentTime)
        window.title = "Edit — \(newURL.lastPathComponent)"
        titleButton?.name = newURL.lastPathComponent

        // The recorder put the file on the clipboard; point it at the new name.
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           urls.count == 1, urls[0].standardizedFileURL == oldURL.standardizedFileURL {
            pb.clearContents()
            pb.writeObjects([newURL as NSURL])
        }
    }

    // MARK: Export

    @objc private func exportTapped() {
        canvas.commitText()
        pause()
        exportButton.isEnabled = false
        exportButton.title = "Exporting…"
        spinner.startAnimation(nil)

        let renderItems = items.compactMap { makeRenderItem($0) }
        let out = exportURL()
        let range = CMTimeRange(start: CMTime(seconds: trimStart, preferredTimescale: 600),
                                end: CMTime(seconds: trimEnd, preferredTimescale: 600))
        let asset = self.asset
        Task { @MainActor in
            do {
                try await exportEditedVideo(asset: asset, to: out, trim: range, items: renderItems)
                self.exportFinished(out)
            } catch {
                self.presentError("Couldn't export the video", error.localizedDescription)
            }
            self.exportButton.isEnabled = true
            self.exportButton.title = "Export MP4"
            self.spinner.stopAnimation(nil)
        }
    }

    private func exportURL() -> URL {
        var dir = sourceURL.deletingLastPathComponent()
        if !FileManager.default.isWritableFile(atPath: dir.path) {
            dir = Settings.saveDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let base = sourceURL.deletingPathExtension().lastPathComponent + " (edited)"
        var url = dir.appendingPathComponent(base + ".mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n).mp4")
            n += 1
        }
        return url
    }

    /// Pre-renders a shape into a small image at video resolution (done once, on the main thread).
    private func makeRenderItem(_ it: TimedAnnotation) -> RenderItem? {
        let full = CGRect(origin: .zero, size: videoSize)
        let b = annotationBounds(it.shape)
        if it.kind != .shape {
            let r = b.intersection(full).integral
            guard r.width >= 2, r.height >= 2 else { return nil }
            return RenderItem(kind: it.kind, rect: r, image: nil, start: it.start, end: it.end, fade: it.fade)
        }
        let pad = max(24, it.shape.width * 5)
        let r = b.insetBy(dx: -pad, dy: -pad).intersection(full).integral
        guard r.width >= 1, r.height >= 1 else { return nil }
        let w = Int(r.width), h = Int(r.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawAnnotation(it.shape)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }
        return RenderItem(kind: .shape, rect: r, image: image, start: it.start, end: it.end, fade: it.fade)
    }

    private func exportFinished(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        NSSound(named: NSSound.Name("Glass"))?.play()

        let a = NSAlert()
        a.messageText = "Exported"
        a.informativeText = "\(url.lastPathComponent) was saved and copied to the clipboard."
        a.addButton(withTitle: "Show in Finder")
        a.addButton(withTitle: "OK")
        a.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    private func presentError(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let window {
            a.beginSheetModal(for: window, completionHandler: nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    /// Close the editor and move the recording to the Trash, after asking.
    @objc private func discardTapped() {
        player.pause()
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Discard this recording?"
        a.informativeText = "\"\(sourceURL.lastPathComponent)\" will be moved to the Trash."
        a.addButton(withTitle: "Discard")
        a.addButton(withTitle: "Keep")
        a.buttons.first?.hasDestructiveAction = true
        a.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated { self?.discardConfirmed(response) }
        }
    }

    private func discardConfirmed(_ response: NSApplication.ModalResponse) {
        do {
            guard response == .alertFirstButtonReturn else { return }
            let url = sourceURL
            player.replaceCurrentItem(with: nil)    // let go of the file
            window.close()
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            let e = NSAlert()
            e.messageText = "Couldn't discard the recording"
            e.informativeText = error.localizedDescription
            e.runModal()
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        onClose?(self)
    }
}

// MARK: - Title bar rename (QuickTime style)

/// The file name in the title bar. Shows a chevron on hover; clicking opens the rename popover.
final class TitleNameButton: NSButton {
    var name = "" { didSet { updateTitle() } }
    private var hovering = false { didSet { updateTitle() } }

    convenience init(target: AnyObject, action: Selector) {
        self.init(frame: .zero)
        self.target = target
        self.action = action
        isBordered = false
        bezelStyle = .recessed
        showsBorderOnlyWhileMouseInside = true
        imagePosition = .imageTrailing
        lineBreakMode = .byTruncatingMiddle
        toolTip = "Click to rename"
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
    }

    private func updateTitle() {
        attributedTitle = NSAttributedString(string: name, attributes: [
            .font: NSFont.titleBarFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor,
        ])
        let cfg = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
        image = hovering
            ? NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Rename")?.withSymbolConfiguration(cfg)
            : nil
        invalidateIntrinsicContentSize()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// "Name:" field shown under the title. Return or clicking outside renames; Esc cancels.
final class RenamePopoverController: NSViewController, NSPopoverDelegate, NSTextFieldDelegate {
    var onCommit: ((String, URL) -> Void)?
    private let initialName: String
    private let folder: URL
    private var chosenFolder: URL
    private let wherePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let field = NSTextField()
    private var cancelled = false

    init(name: String, folder: URL) {
        initialName = name
        self.folder = folder
        chosenFolder = folder
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let nameLabel = NSTextField(labelWithString: "Name:")
        nameLabel.alignment = .right
        field.stringValue = initialName
        field.delegate = self
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let whereLabel = NSTextField(labelWithString: "Where:")
        whereLabel.alignment = .right
        wherePopup.target = self
        wherePopup.action = #selector(whereChanged)
        wherePopup.widthAnchor.constraint(equalToConstant: 240).isActive = true
        rebuildWhereMenu()
        let whereValue = wherePopup

        let grid = NSGridView(views: [[nameLabel, field], [whereLabel, whereValue]])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false

        let v = NSView()
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14),
            grid.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -14),
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            grid.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
        ])
        view = v
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            popover?.performClose(nil)
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) {
            cancelled = true
            popover?.performClose(nil)
            return true
        }
        return false
    }

    weak var popover: NSPopover?

    func popoverWillShow(_ notification: Notification) {
        popover = notification.object as? NSPopover
    }

    // MARK: Where

    private static let otherTag = -1

    /// Chosen folder first, then common places (like QuickTime's "Where" menu), then "Other…".
    private func rebuildWhereMenu() {
        let fm = FileManager.default
        func dir(_ d: FileManager.SearchPathDirectory) -> URL? { fm.urls(for: d, in: .userDomainMask).first }
        var places: [URL] = [chosenFolder]
        if chosenFolder.standardizedFileURL != folder.standardizedFileURL { places.append(folder) }
        let common = [dir(.desktopDirectory), dir(.documentDirectory), dir(.moviesDirectory),
                      dir(.downloadsDirectory), Settings.saveDirectory].compactMap { $0 }
        var seen = Set(places.map { $0.standardizedFileURL.path })
        var extra: [URL] = []
        for u in common where seen.insert(u.standardizedFileURL.path).inserted { extra.append(u) }

        let menu = NSMenu()
        func add(_ u: URL) {
            let item = NSMenuItem(title: fm.displayName(atPath: u.path), action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: u.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.representedObject = u
            item.toolTip = u.path
            menu.addItem(item)
        }
        places.forEach(add)
        if !extra.isEmpty {
            menu.addItem(.separator())
            extra.forEach(add)
        }
        menu.addItem(.separator())
        let other = NSMenuItem(title: "Other…", action: nil, keyEquivalent: "")
        other.tag = Self.otherTag
        menu.addItem(other)
        wherePopup.menu = menu
        wherePopup.selectItem(at: 0)
        wherePopup.toolTip = chosenFolder.path
    }

    @objc private func whereChanged() {
        guard let item = wherePopup.selectedItem else { return }
        if item.tag == Self.otherTag {
            chooseOtherFolder()
        } else if let u = item.representedObject as? URL {
            chosenFolder = u
            rebuildWhereMenu()
        }
        view.window?.makeFirstResponder(field)
    }

    private func chooseOtherFolder() {
        // Keep the popover open while the panel has focus.
        let behavior = popover?.behavior ?? .transient
        popover?.behavior = .applicationDefined
        defer { popover?.behavior = behavior }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = chosenFolder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let u = panel.url { chosenFolder = u }
        rebuildWhereMenu()
    }

    func popoverDidClose(_ notification: Notification) {
        guard !cancelled else { return }
        let name = field.stringValue
        if name != initialName || chosenFolder.standardizedFileURL != folder.standardizedFileURL {
            onCommit?(name, chosenFolder)
        }
    }
}

// MARK: - Export

struct RenderItem: @unchecked Sendable {
    let kind: EffectKind
    let rect: CGRect        // video pixels, top-left origin
    let image: CGImage?     // pre-rendered shape (shapes only)
    let start: Double
    let end: Double
    let fade: Bool
}

/// Renders blur, spotlight and annotations into every frame with Core Image and
/// exports the trimmed range as H.264/AAC .mp4.
func exportEditedVideo(asset: AVAsset, to output: URL, trim: CMTimeRange, items: [RenderItem]) async throws {
    let ordered = items.sorted { $0.kind.drawOrder < $1.kind.drawOrder }
    let composition = try await AVMutableVideoComposition.videoComposition(
        with: asset, applyingCIFiltersWithHandler: { request in
            let source = request.sourceImage
            let extent = source.extent
            let t = request.compositionTime.seconds
            var image = source
            for item in ordered {
                let alpha = timedOpacity(t, start: item.start, end: item.end, fade: item.fade)
                guard alpha > 0.001 else { continue }
                let r = CGRect(x: extent.minX + item.rect.minX, y: extent.maxY - item.rect.maxY,
                               width: item.rect.width, height: item.rect.height)
                var layer: CIImage
                switch item.kind {
                case .blur:
                    let sigma = max(10, min(r.width, r.height) / 8)
                    layer = source.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: r)
                case .spotlight:
                    let dark = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6)).cropped(to: extent)
                    layer = image.cropped(to: r).composited(over: dark.composited(over: image))
                case .shape:
                    guard let cg = item.image else { continue }
                    layer = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
                }
                if alpha < 0.999 {
                    layer = layer.applyingFilter("CIColorMatrix", parameters: [
                        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha),
                    ])
                }
                image = layer.composited(over: image)
            }
            request.finish(with: image.cropped(to: extent), context: nil)
        })

    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
        throw RecordingError.exportFailed
    }
    export.videoComposition = composition
    export.timeRange = trim
    export.outputURL = output
    export.outputFileType = .mp4
    export.shouldOptimizeForNetworkUse = true
    await export.export()
    guard export.status == .completed else { throw export.error ?? RecordingError.exportFailed }
}

// MARK: - Player view

final class PlayerContainerView: NSView {
    let playerLayer: AVPlayerLayer

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
        for v in subviews { v.frame = bounds }
    }
}

// MARK: - Drawing canvas over the video

@MainActor
final class EditorCanvas: NSView, NSTextFieldDelegate {
    weak var editor: VideoEditor?

    private enum Drag {
        case none
        case drawing(TimedAnnotation)
        case moving(UUID, TimedAnnotation, CGPoint)
        case endpoint(UUID, TimedAnnotation, Int)               // arrow/line end
        case corner(UUID, TimedAnnotation, Int, CGPoint)        // resize from a corner
    }

    private var drag: Drag = .none
    private var textField: NSTextField?
    private var textOrigin = CGPoint.zero
    private var editingID: UUID?            // text annotation being re-edited
    private let handleRadius: CGFloat = 9
    private var wheelAccumulator: CGFloat = 0
    private var lastScroll: (id: UUID, time: Date)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch editor?.tool ?? .move {
        case .move: cursor = .arrow
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Geometry

    private var videoRect: NSRect {
        guard let e = editor else { return bounds }
        return AVMakeRect(aspectRatio: e.videoSize, insideRect: bounds)
    }

    private var scale: CGFloat { videoRect.width / max(1, editor?.videoSize.width ?? 1) }

    private func toVideo(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - videoRect.minX) / scale, y: (p.y - videoRect.minY) / scale)
    }

    private func clampVideo(_ p: CGPoint) -> CGPoint {
        let size = editor?.videoSize ?? .zero
        return CGPoint(x: min(max(p.x, 0), size.width), y: min(max(p.y, 0), size.height))
    }

    private func toView(_ r: NSRect) -> NSRect {
        let vr = videoRect
        return NSRect(x: vr.minX + r.minX * scale, y: vr.minY + r.minY * scale,
                      width: r.width * scale, height: r.height * scale)
    }

    private var drawingItem: TimedAnnotation? {
        if case .drawing(let it) = drag { return it }
        return nil
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let e = editor, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let vr = videoRect
        let t = e.currentTime
        var all = e.items
        if let d = drawingItem { all.append(d) }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: vr).addClip()
        for item in all.sorted(by: { $0.kind.drawOrder < $1.kind.drawOrder }) where item.id != editingID {
            var alpha = item.opacity(at: t)
            if item.id == e.selectedID || item.id == drawingItem?.id { alpha = max(alpha, 0.5) }
            guard alpha > 0.01 else { continue }
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            switch item.kind {
            case .spotlight:
                let dim = NSBezierPath(rect: vr)
                dim.append(NSBezierPath(rect: toView(annotationBounds(item.shape))))
                dim.windingRule = .evenOdd
                NSColor(white: 0, alpha: 0.6).setFill()
                dim.fill()
            case .blur:
                // Preview only: the real blur is applied when exporting.
                let r = toView(annotationBounds(item.shape))
                NSColor(white: 0.55, alpha: 0.85).setFill()
                NSBezierPath(rect: r).fill()
                let label = NSAttributedString(string: "Blur", attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.white,
                ])
                let s = label.size()
                if r.width > s.width + 4, r.height > s.height + 4 {
                    label.draw(at: CGPoint(x: r.midX - s.width / 2, y: r.midY - s.height / 2))
                }
            case .shape:
                let xf = NSAffineTransform()
                xf.translateX(by: vr.minX, yBy: vr.minY)
                xf.scale(by: scale)
                xf.concat()
                drawAnnotation(item.shape)
            }
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        if let id = e.selectedID, id != editingID, let item = all.first(where: { $0.id == id }) {
            if isLine(item) {
                for c in endpointHandles(item) {
                    let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
                    NSColor.white.setFill()
                    dot.fill()
                    dot.lineWidth = 2
                    NSColor.controlAccentColor.setStroke()
                    dot.stroke()
                }
            } else {
                let box = NSBezierPath(rect: paddedViewRect(item))
                box.lineWidth = 1.5
                box.setLineDash([4, 3], count: 2, phase: 0)
                NSColor.controlAccentColor.setStroke()
                box.stroke()
                for c in cornerHandles(item) {
                    let r = NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)
                    NSColor.white.setFill()
                    NSBezierPath(rect: r).fill()
                    let edge = NSBezierPath(rect: r)
                    edge.lineWidth = 1.5
                    NSColor.controlAccentColor.setStroke()
                    edge.stroke()
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Handles

    private func isLine(_ it: TimedAnnotation) -> Bool {
        it.kind == .shape && (it.shape.tool == .line || it.shape.tool == .arrow)
    }

    private func viewPoint(_ v: CGPoint) -> CGPoint {
        CGPoint(x: videoRect.minX + v.x * scale, y: videoRect.minY + v.y * scale)
    }

    private func paddedViewRect(_ it: TimedAnnotation) -> NSRect {
        let pad = max(4, it.shape.width * scale / 2 + 3)
        return toView(annotationBounds(it.shape)).insetBy(dx: -pad, dy: -pad)
    }

    private func endpointHandles(_ it: TimedAnnotation) -> [CGPoint] {
        isLine(it) ? it.shape.points.prefix(2).map(viewPoint) : []
    }

    /// TL, TR, BL, BR of the selection box (view coordinates).
    private func cornerHandles(_ it: TimedAnnotation) -> [CGPoint] {
        guard !isLine(it) else { return [] }
        let r = paddedViewRect(it)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    /// Scales relative to `anchor`; text keeps its proportions and changes font size.
    private func scaled(_ a: Annotation, anchor: CGPoint, sx: CGFloat, sy: CGFloat) -> Annotation {
        var out = a
        if a.tool == .text {
            out.fontSize = min(max(8, a.fontSize * sx), 600)
            let k = out.fontSize / a.fontSize
            let b = annotationBounds(a)
            let x = b.minX < anchor.x - 0.5 ? anchor.x - (anchor.x - b.minX) * k : anchor.x
            let y = b.minY < anchor.y - 0.5 ? anchor.y - (anchor.y - b.minY) * k : anchor.y
            out.points = [CGPoint(x: x, y: y)]
        } else {
            out.points = a.points.map {
                CGPoint(x: anchor.x + ($0.x - anchor.x) * sx, y: anchor.y + ($0.y - anchor.y) * sy)
            }
        }
        return out
    }

    // MARK: Hit testing

    /// Topmost annotation under `v` (video coordinates) that is visible now, or selected.
    private func hit(_ v: CGPoint) -> UUID? {
        guard let e = editor else { return nil }
        for item in e.items.reversed() where item.opacity(at: e.currentTime) > 0 || item.id == e.selectedID {
            if item.kind == .shape {
                if annotationHit(item.shape, v) { return item.id }
            } else if annotationBounds(item.shape).insetBy(dx: -6, dy: -6).contains(v) {
                return item.id
            }
        }
        return nil
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let e = editor else { return }
        window?.makeFirstResponder(self)
        if textField != nil {
            commitText()
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        let v = clampVideo(toVideo(p))
        e.pause()

        // Handles of the selected annotation: re-aim an arrow/line or resize from a corner.
        if let id = e.selectedID, let it = e.item(id) {
            if let k = endpointHandles(it).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
                e.pushHistory()
                drag = .endpoint(id, it, k)
                return
            }
            if let c = cornerHandles(it).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
                e.pushHistory()
                drag = .corner(id, it, c, v)
                return
            }
        }

        // Double-click text to change its words.
        if event.clickCount == 2, let id = hit(v), let it = e.item(id), it.kind == .shape, it.shape.tool == .text {
            editText(it)
            return
        }

        let tool = e.tool
        if tool == .move || (tool != .pen && tool != .marker && hit(v) != nil) {
            if let id = hit(v), let it = e.item(id) {
                e.selectedID = id
                e.pushHistory()
                drag = .moving(id, it, v)
                NSCursor.closedHand.set()
            } else {
                e.selectedID = nil
            }
            return
        }
        e.selectedID = nil
        if tool == .text {
            beginText(at: v)
            return
        }

        let (start, end) = e.newRange()
        let fade = Settings.editorFade
        switch tool {
        case .spotlight, .blur:
            let shape = Annotation(tool: .rect, color: .black, width: 0, points: [v, v])
            drag = .drawing(TimedAnnotation(shape: shape, kind: tool == .blur ? .blur : .spotlight,
                                            start: start, end: end, fade: fade))
        default:
            guard let t = tool.shapeTool else { return }
            let freehand = t == .pen || t == .marker
            let shape = Annotation(tool: t, color: e.color, width: t == .marker ? e.lineWidth * 4 : e.lineWidth,
                                   points: freehand ? [v] : [v, v])
            drag = .drawing(TimedAnnotation(shape: shape, kind: .shape, start: start, end: end, fade: fade))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let e = editor else { return }
        let v = clampVideo(toVideo(convert(event.locationInWindow, from: nil)))
        switch drag {
        case .drawing(var it):
            if it.shape.tool == .pen || it.shape.tool == .marker {
                it.shape.points.append(v)
            } else {
                it.shape.points[1] = v
            }
            drag = .drawing(it)
        case .endpoint(let id, var it, let k):
            var q = v
            if event.modifierFlags.contains(.shift) {   // snap to 45°
                let o = it.shape.points[1 - k]
                let step = CGFloat.pi / 4
                let ang = (atan2(q.y - o.y, q.x - o.x) / step).rounded() * step
                let len = hypot(q.x - o.x, q.y - o.y)
                q = clampVideo(CGPoint(x: o.x + len * cos(ang), y: o.y + len * sin(ang)))
            }
            it.shape.points[k] = q
            it.id = id
            e.update(it)
        case .corner(let id, let original, let c, let start):
            let b = annotationBounds(original.shape)
            let corners = [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY),
                           CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
            let moving = corners[c], anchor = corners[3 - c]
            let target = clampVideo(CGPoint(x: moving.x + v.x - start.x, y: moving.y + v.y - start.y))
            func ratio(_ new: CGFloat, _ old: CGFloat, _ a: CGFloat) -> CGFloat {
                let span = old - a
                guard abs(span) > 1 else { return 1 }
                return max((new - a) / span, 8 / abs(span))
            }
            var sx = ratio(target.x, moving.x, anchor.x)
            var sy = ratio(target.y, moving.y, anchor.y)
            if b.width <= 1 { sx = sy }
            if b.height <= 1 { sy = sx }
            if original.shape.tool == .text || event.modifierFlags.contains(.shift) {
                let k = abs(sx - 1) > abs(sy - 1) ? sx : sy
                sx = k
                sy = k
            }
            var it = original
            it.shape = scaled(original.shape, anchor: anchor, sx: sx, sy: sy)
            it.id = id
            e.update(it)
        case .moving(let id, let original, let start):
            var it = original
            let dx = v.x - start.x, dy = v.y - start.y
            it.shape.points = original.shape.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            it.id = id
            e.update(it)
        case .none:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let e = editor else { return }
        switch drag {
        case .drawing(let it):
            let b = annotationBounds(it.shape)
            let tiny = it.shape.tool != .pen && it.shape.tool != .marker && max(b.width, b.height) < 4
            let tinyBox = it.kind != .shape && (b.width < 8 || b.height < 8)
            if !tiny && !tinyBox {
                e.pushHistory()
                e.items.append(it)
                e.selectedID = it.id
            }
        case .endpoint(let id, let original, _), .corner(let id, let original, _, _):
            if let now = e.item(id), now.shape.points == original.shape.points,
               now.shape.fontSize == original.shape.fontSize { e.dropLastHistory() }
        case .moving(let id, let original, _):
            if e.item(id)?.shape.points == original.shape.points { e.dropLastHistory() }
        case .none:
            break
        }
        drag = .none
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let e = editor else { return }
        wheelAccumulator += event.scrollingDeltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 10 : 1
        guard abs(wheelAccumulator) >= threshold else { return }
        let step: CGFloat = wheelAccumulator > 0 ? 1 : -1
        wheelAccumulator = 0

        let v = toVideo(convert(event.locationInWindow, from: nil))
        guard let id = hit(v) ?? e.selectedID, var it = e.item(id) else {
            // Nothing under the pointer: change the size for the next annotation.
            e.lineWidth = min(max(1, e.lineWidth + step), 80)
            e.fontSize = min(max(10, e.fontSize + step * 4), 400)
            return
        }
        let now = Date()
        if lastScroll?.id != id || now.timeIntervalSince(lastScroll?.time ?? .distantPast) > 0.8 {
            e.pushHistory()
        }
        lastScroll = (id, now)
        if event.modifierFlags.contains(.option) || it.kind != .shape {
            it.shape = scaleAnnotation(it.shape, by: step > 0 ? 1.06 : 1 / 1.06)
        } else if it.shape.tool == .text {
            it.shape.fontSize = min(max(8, it.shape.fontSize + step * max(2, e.videoSize.height / 200)), 600)
        } else {
            let unit: CGFloat = it.shape.tool == .marker ? 4 : max(1, (e.videoSize.height / 720).rounded())
            it.shape.width = min(max(1, it.shape.width + step * unit), 200)
        }
        e.update(it)
        e.selectedID = id
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let e = editor else { return }
        let code = Int(event.keyCode)
        switch code {
        case kVK_Space:
            e.togglePlay()
        case kVK_Delete, kVK_ForwardDelete:
            e.deleteSelected()
        case kVK_Escape:
            e.selectedID = nil
        case kVK_LeftArrow:
            e.step(frames: event.modifierFlags.contains(.shift) ? -30 : -1)
        case kVK_RightArrow:
            e.step(frames: event.modifierFlags.contains(.shift) ? 30 : 1)
        default:
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased(),
               let t = EditorTool.shortcuts[ch] {
                e.setTool(t)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if textField == nil, event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "z" {
            editor?.undo()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Text

    private func editText(_ it: TimedAnnotation) {
        guard let e = editor else { return }
        e.pushHistory()
        editingID = it.id
        e.selectedID = it.id
        beginText(at: it.shape.points[0], text: it.shape.text, color: it.shape.color, size: it.shape.fontSize)
    }

    private func beginText(at v: CGPoint, text: String = "", color: NSColor? = nil, size: CGFloat? = nil) {
        guard let e = editor else { return }
        let pointSize = size ?? e.fontSize
        let f = NSTextField(string: text)
        f.font = textFont(pointSize * scale)
        f.textColor = color ?? e.color
        f.isBordered = false
        f.isBezeled = false
        f.drawsBackground = true
        f.backgroundColor = e.colorIndex == whiteIndex ? NSColor(white: 0.1, alpha: 0.75) : NSColor(white: 1, alpha: 0.75)
        f.focusRingType = .none
        f.delegate = self
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        let vr = videoRect
        let width = max(180, f.attributedStringValue.size().width + 24)
        f.frame = NSRect(x: vr.minX + v.x * scale - 2, y: vr.minY + v.y * scale,
                         width: width, height: ceil(pointSize * scale * 1.35))
        addSubview(f)
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        textField = f
        textOrigin = v
        needsDisplay = true
    }

    func textColorChanged(_ color: NSColor) {
        textField?.textColor = color
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = textField else { return }
        f.frame.size.width = max(180, f.attributedStringValue.size().width + 24)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if editingID != nil {       // Esc: keep the text as it was
                editingID = nil
                editor?.dropLastHistory()
            }
            removeTextField()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            return true
        }
        return false
    }

    private func removeTextField() {
        guard let f = textField else { return }
        textField = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func commitText() {
        guard let f = textField, let e = editor else { return }
        let text = f.stringValue
        let color = f.textColor ?? e.color
        let editing = editingID
        editingID = nil
        removeTextField()
        let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if let id = editing, var it = e.item(id) {
            // Undo step was recorded when editing began.
            if empty {
                e.items.removeAll { $0.id == id }
                e.selectedID = nil
            } else {
                it.shape.text = text
                it.shape.color = color
                e.update(it)
                e.selectedID = id
            }
            return
        }
        guard !empty else { return }
        let (start, end) = e.newRange()
        let shape = Annotation(tool: .text, color: color, width: 0, points: [textOrigin],
                               text: text, fontSize: e.fontSize)
        let it = TimedAnnotation(shape: shape, kind: .shape, start: start, end: end, fade: Settings.editorFade)
        e.pushHistory()
        e.items.append(it)
        e.selectedID = it.id
    }
}

// MARK: - Trim strip (thumbnails, trim handles, playhead)

@MainActor
final class TrimStripView: NSView {
    weak var editor: VideoEditor?
    private var thumbnails: [NSImage] = []
    private let inset: CGFloat = 12

    private enum Drag { case none, start, end, scrub }
    private var drag: Drag = .none

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func x(_ t: Double) -> CGFloat {
        let d = max(0.001, editor?.duration ?? 1)
        return inset + CGFloat(t / d) * (bounds.width - inset * 2)
    }

    private func time(_ x: CGFloat) -> Double {
        let d = editor?.duration ?? 1
        return Double((x - inset) / max(1, bounds.width - inset * 2)) * d
    }

    func loadThumbnails(asset: AVAsset, duration: Double) {
        let count = 14
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        Task { @MainActor in
            var images: [NSImage] = []
            for i in 0..<count {
                let t = CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
                if let result = try? await generator.image(at: t) {
                    images.append(NSImage(cgImage: result.image,
                                          size: NSSize(width: result.image.width, height: result.image.height)))
                    self.thumbnails = images
                    self.needsDisplay = true
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let e = editor else { return }
        NSColor(white: 0.12, alpha: 1).setFill()
        bounds.fill()

        let track = NSRect(x: inset, y: 6, width: bounds.width - inset * 2, height: bounds.height - 12)
        if !thumbnails.isEmpty {
            let w = track.width / CGFloat(thumbnails.count)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: track).addClip()
            for (i, img) in thumbnails.enumerated() {
                let cell = NSRect(x: track.minX + CGFloat(i) * w, y: track.minY, width: w, height: track.height)
                let aspect = img.size.width / max(1, img.size.height)
                var r = cell
                r.size.width = track.height * aspect
                r.origin.x = cell.midX - r.width / 2
                img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // Dim what will be cut off
        let s = x(e.trimStart), en = x(e.trimEnd)
        NSColor(white: 0, alpha: 0.65).setFill()
        NSRect(x: track.minX, y: track.minY, width: max(0, s - track.minX), height: track.height).fill()
        NSRect(x: en, y: track.minY, width: max(0, track.maxX - en), height: track.height).fill()

        // Yellow trim frame with grab handles
        let frame = NSRect(x: s, y: track.minY, width: max(1, en - s), height: track.height)
        let border = NSBezierPath(roundedRect: frame.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
        border.lineWidth = 3
        NSColor.systemYellow.setStroke()
        border.stroke()
        NSColor.systemYellow.setFill()
        for hx in [s, en] {
            NSBezierPath(roundedRect: NSRect(x: hx - 5, y: track.minY - 3, width: 10, height: track.height + 6),
                         xRadius: 3, yRadius: 3).fill()
        }

        // Playhead
        let px = x(e.currentTime)
        NSColor.systemRed.setFill()
        NSRect(x: px - 1, y: 0, width: 2, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let e = editor else { return }
        let p = convert(event.locationInWindow, from: nil)
        if abs(p.x - x(e.trimStart)) <= 10 {
            drag = .start
        } else if abs(p.x - x(e.trimEnd)) <= 10 {
            drag = .end
        } else {
            drag = .scrub
            e.pause()
            e.seek(time(p.x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let e = editor else { return }
        let t = time(convert(event.locationInWindow, from: nil).x)
        switch drag {
        case .start: e.setTrim(start: t)
        case .end: e.setTrim(end: t)
        case .scrub: e.seek(t)
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        drag = .none
    }
}

// MARK: - Annotation timing lanes

@MainActor
final class LanesView: NSView {
    weak var editor: VideoEditor?
    private let rowHeight: CGFloat = 22
    private let inset: CGFloat = 12

    private enum Drag {
        case none
        case move(UUID, TimedAnnotation, Double)
        case resizeStart(UUID, TimedAnnotation, Double)
        case resizeEnd(UUID, TimedAnnotation, Double)
    }
    private var drag: Drag = .none

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func x(_ t: Double) -> CGFloat {
        let d = max(0.001, editor?.duration ?? 1)
        return inset + CGFloat(t / d) * (bounds.width - inset * 2)
    }

    private func seconds(forWidth w: CGFloat) -> Double {
        Double(w / max(1, bounds.width - inset * 2)) * (editor?.duration ?? 1)
    }

    func updateHeight() {
        guard let scroll = enclosingScrollView else { return }
        let rows = CGFloat(editor?.items.count ?? 0)
        let height = max(scroll.contentSize.height, rows * rowHeight + 10)
        if frame.height != height || frame.width != scroll.contentSize.width {
            setFrameSize(NSSize(width: scroll.contentSize.width, height: height))
        }
    }

    private func barRect(_ row: Int, _ it: TimedAnnotation) -> NSRect {
        NSRect(x: x(it.start), y: 6 + CGFloat(row) * rowHeight,
               width: max(6, x(it.end) - x(it.start)), height: rowHeight - 5)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let e = editor else { return }
        NSColor(white: 0.12, alpha: 1).setFill()
        bounds.fill()

        if e.items.isEmpty {
            let hint = NSAttributedString(string: "Annotations you draw appear here. Drag a bar to change when it shows, drag its ends to make it longer or shorter.",
                                          attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
            hint.draw(at: CGPoint(x: inset, y: 10))
        }

        // Trimmed-away parts
        NSColor(white: 0, alpha: 0.35).setFill()
        NSRect(x: 0, y: 0, width: x(e.trimStart), height: bounds.height).fill()
        NSRect(x: x(e.trimEnd), y: 0, width: bounds.width - x(e.trimEnd), height: bounds.height).fill()

        for (row, it) in e.items.enumerated() {
            let r = barRect(row, it)
            let fill: NSColor
            switch it.kind {
            case .spotlight: fill = NSColor(white: 0.55, alpha: 1)
            case .blur: fill = NSColor.systemPurple
            case .shape: fill = it.shape.color
            }
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            fill.withAlphaComponent(0.85).setFill()
            path.fill()
            if it.fade {
                // soft ends show the fade
                let g = NSGradient(starting: NSColor(white: 0.12, alpha: 0.8), ending: .clear)
                let f = min(16, r.width / 3)
                g?.draw(in: NSRect(x: r.minX, y: r.minY, width: f, height: r.height), angle: 0)
                g?.draw(in: NSRect(x: r.maxX - f, y: r.minY, width: f, height: r.height), angle: 180)
            }
            if it.id == e.selectedID {
                path.lineWidth = 2
                NSColor.white.setStroke()
                path.stroke()
            }
            let brightness = fill.usingColorSpace(.sRGB)?.brightnessComponent ?? 0.5
            let label = NSAttributedString(string: "\(it.label)  \(String(format: "%.1fs", it.end - it.start))",
                                           attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium),
                                                        .foregroundColor: brightness > 0.75 ? NSColor.black : NSColor.white])
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: r.insetBy(dx: 6, dy: 0)).addClip()
            label.draw(at: CGPoint(x: r.minX + 8, y: r.minY + 2))
            NSGraphicsContext.restoreGraphicsState()
        }

        NSColor.systemRed.setFill()
        NSRect(x: x(e.currentTime) - 1, y: 0, width: 2, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let e = editor else { return }
        let p = convert(event.locationInWindow, from: nil)
        let row = Int((p.y - 6) / rowHeight)
        guard p.y >= 6, e.items.indices.contains(row) else {
            e.selectedID = nil
            return
        }
        let it = e.items[row]
        let r = barRect(row, it)
        guard r.insetBy(dx: -6, dy: 0).contains(p) else {
            e.selectedID = nil
            return
        }
        e.pause()
        e.selectedID = it.id
        e.pushHistory()
        let t0 = Double(p.x)
        if abs(p.x - r.minX) <= 6 {
            drag = .resizeStart(it.id, it, t0)
        } else if abs(p.x - r.maxX) <= 6 {
            drag = .resizeEnd(it.id, it, t0)
        } else {
            drag = .move(it.id, it, t0)
            if e.currentTime < it.start || e.currentTime > it.end { e.seek(it.start) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let e = editor else { return }
        let px = convert(event.locationInWindow, from: nil).x
        switch drag {
        case .move(let id, var it, let x0):
            let length = it.end - it.start
            var start = it.start + seconds(forWidth: px - CGFloat(x0))
            start = min(max(0, start), e.duration - length)
            it.start = start
            it.end = start + length
            it.id = id
            e.update(it)
            e.seek(start)
        case .resizeStart(let id, var it, let x0):
            it.start = min(max(0, it.start + seconds(forWidth: px - CGFloat(x0))), it.end - 0.2)
            it.id = id
            e.update(it)
            e.seek(it.start)
        case .resizeEnd(let id, var it, let x0):
            it.end = max(min(e.duration, it.end + seconds(forWidth: px - CGFloat(x0))), it.start + 0.2)
            it.id = id
            e.update(it)
            e.seek(it.end)
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let e = editor else { return }
        switch drag {
        case .move(let id, let original, _), .resizeStart(let id, let original, _), .resizeEnd(let id, let original, _):
            if let now = e.item(id), now.start == original.start, now.end == original.end { e.dropLastHistory() }
        case .none:
            break
        }
        drag = .none
    }
}
