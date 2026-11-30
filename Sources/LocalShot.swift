// LocalShot — a Lightshot-style screenshot tool for macOS that never leaves your Mac.
//
// Menu bar app. Press the hotkey (default ⌘⇧2), drag to select an area,
// annotate (pen, line, arrow, box, marker, text), then copy (⌘C / Return)
// or save (⌘S). Esc cancels. No network access of any kind.

import Cocoa
import Carbon.HIToolbox
import ScreenCaptureKit
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Settings

enum Settings {
    private static let d = UserDefaults.standard

    static var saveDirectory: URL {
        get {
            if let p = d.string(forKey: "saveDirectory") { return URL(fileURLWithPath: p) }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Pictures/LocalShot", isDirectory: true)
        }
        set { d.set(newValue.path, forKey: "saveDirectory") }
    }

    static var hotkeyIndex: Int {
        get { min(max(0, d.integer(forKey: "hotkeyIndex")), hotkeyOptions.count - 1) }
        set { d.set(newValue, forKey: "hotkeyIndex") }
    }

    static var quickSave: Bool {
        get { d.bool(forKey: "quickSave") }
        set { d.set(newValue, forKey: "quickSave") }
    }
}

struct HotkeyOption {
    let title: String
    let keyCode: Int
    let modifiers: Int
}

let hotkeyOptions: [HotkeyOption] = [
    HotkeyOption(title: "⇧⌘2", keyCode: kVK_ANSI_2, modifiers: cmdKey | shiftKey),
    HotkeyOption(title: "⇧⌘9", keyCode: kVK_ANSI_9, modifiers: cmdKey | shiftKey),
    HotkeyOption(title: "⌃⇧S", keyCode: kVK_ANSI_S, modifiers: controlKey | shiftKey),
    HotkeyOption(title: "⌥⌘S", keyCode: kVK_ANSI_S, modifiers: optionKey | cmdKey),
]

// MARK: - Annotation model & drawing

enum Tool: Int, CaseIterable {
    case pen, line, arrow, rect, marker, text
}

struct Annotation {
    var tool: Tool
    var color: NSColor
    var width: CGFloat
    var points: [CGPoint]
    var text: String = ""
    var fontSize: CGFloat = 24
}

let palette: [NSColor] = [
    NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1),
    NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1),
    NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 1),
    NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1),
    NSColor(srgbRed: 0.00, green: 0.48, blue: 1.00, alpha: 1),
    NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1),
    NSColor(srgbRed: 0.00, green: 0.00, blue: 0.00, alpha: 1),
    NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 1),
]
let whiteIndex = 7

func arrowHead(from a: CGPoint, to b: CGPoint, width: CGFloat) -> [CGPoint] {
    let ang = atan2(b.y - a.y, b.x - a.x)
    let len = max(12, width * 4)
    let spread = CGFloat.pi * 25 / 180
    return [
        b,
        CGPoint(x: b.x - len * cos(ang - spread), y: b.y - len * sin(ang - spread)),
        CGPoint(x: b.x - len * cos(ang + spread), y: b.y - len * sin(ang + spread)),
    ]
}

func rectBetween(_ a: CGPoint, _ b: CGPoint) -> NSRect {
    NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

func textFont(_ size: CGFloat) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: .semibold)
}

/// Draws one annotation into the current (flipped) graphics context.
@MainActor
func drawAnnotation(_ a: Annotation) {
    switch a.tool {
    case .pen, .marker:
        guard let first = a.points.first else { return }
        let path = NSBezierPath()
        path.lineWidth = a.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: first)
        if a.points.count == 1 { path.line(to: first) }
        for p in a.points.dropFirst() { path.line(to: p) }
        (a.tool == .marker ? a.color.withAlphaComponent(0.4) : a.color).setStroke()
        path.stroke()

    case .line:
        let path = NSBezierPath()
        path.lineWidth = a.width
        path.lineCapStyle = .round
        path.move(to: a.points[0])
        path.line(to: a.points[1])
        a.color.setStroke()
        path.stroke()

    case .arrow:
        let s = a.points[0], e = a.points[1]
        guard hypot(e.x - s.x, e.y - s.y) > 1 else { return }
        let head = arrowHead(from: s, to: e, width: a.width)
        let base = CGPoint(x: (head[1].x + head[2].x) / 2, y: (head[1].y + head[2].y) / 2)
        let shaft = NSBezierPath()
        shaft.lineWidth = a.width
        shaft.lineCapStyle = .round
        shaft.move(to: s)
        shaft.line(to: base)
        a.color.setStroke()
        shaft.stroke()
        let tri = NSBezierPath()
        tri.move(to: head[0])
        tri.line(to: head[1])
        tri.line(to: head[2])
        tri.close()
        a.color.setFill()
        tri.fill()

    case .rect:
        let path = NSBezierPath(rect: rectBetween(a.points[0], a.points[1]))
        path.lineWidth = a.width
        a.color.setStroke()
        path.stroke()

    case .text:
        let str = NSAttributedString(string: a.text, attributes: [
            .font: textFont(a.fontSize),
            .foregroundColor: a.color,
        ])
        str.draw(at: a.points[0])
    }
}

// MARK: - Global hotkey (Carbon — needs no Accessibility permission)

final class HotKey {
    private var ref: EventHotKeyRef?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in AppDelegate.shared?.startCapture() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(_ option: HotkeyOption) {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        let id = EventHotKeyID(signature: OSType(0x4C53_4854), id: 1) // 'LSHT'
        RegisterEventHotKey(UInt32(option.keyCode), UInt32(option.modifiers), id,
                            GetApplicationEventTarget(), 0, &ref)
    }
}

// MARK: - Screen capture

@MainActor
func captureAllScreens() async throws -> [(NSScreen, CGImage)] {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    var result: [(NSScreen, CGImage)] = []
    for screen in NSScreen.screens {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value })
        else { continue }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(screen.frame.width * screen.backingScaleFactor)
        config.height = Int(screen.frame.height * screen.backingScaleFactor)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        result.append((screen, image))
    }
    return result
}

// MARK: - Overlay windows

enum CaptureResult {
    case cancel
    case copy(CGImage)
    case save(CGImage)
}

final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Swallows clicks on the toolbar background so they don't start a new selection.
final class ToolbarView: NSVisualEffectView {
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
}

@MainActor
final class CaptureSession {
    private var windows: [OverlayWindow] = []
    private var views: [OverlayView] = []
    private let completion: (CaptureResult) -> Void
    private var ended = false

    init(captures: [(NSScreen, CGImage)], completion: @escaping (CaptureResult) -> Void) {
        self.completion = completion
        for (screen, image) in captures {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = true
            w.hasShadow = false
            w.backgroundColor = .black
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.isReleasedWhenClosed = false
            let v = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                screenshot: image, session: self)
            w.contentView = v
            w.setFrame(screen.frame, display: false)
            windows.append(w)
            views.append(v)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        let i = windows.firstIndex { $0.frame.contains(mouse) } ?? 0
        if windows.indices.contains(i) {
            windows[i].makeKeyAndOrderFront(nil)
            windows[i].makeFirstResponder(views[i])
        }
    }

    func selectionStarted(in view: OverlayView) {
        for v in views where v !== view { v.clearSelection() }
    }

    func end(_ result: CaptureResult) {
        guard !ended else { return }
        ended = true
        windows.forEach { $0.orderOut(nil) }
        let done = completion
        DispatchQueue.main.async { done(result) }
    }
}

@MainActor
final class OverlayView: NSView, NSTextFieldDelegate {
    private enum Drag {
        case none
        case selecting(CGPoint)
        case moving(NSRect, CGPoint)
        case drawing
    }

    private let screenshot: CGImage
    private let backdrop: NSImage
    private let scale: CGFloat
    private weak var session: CaptureSession?

    private var selection: NSRect?
    private var drag: Drag = .none
    private var annotations: [Annotation] = []
    private var current: Annotation?
    private var tool: Tool?
    private var colorIndex = 0
    private var color: NSColor { palette[colorIndex] }
    private var lineWidth: CGFloat = 4
    private var fontSize: CGFloat = 24
    private var wheelAccumulator: CGFloat = 0

    private var editor: NSTextField?
    private var editorOrigin = CGPoint.zero

    private var toolbar: ToolbarView!
    private var toolButtons: [NSButton] = []
    private var swatches: [NSButton] = []

    init(frame: NSRect, screenshot: CGImage, session: CaptureSession) {
        self.screenshot = screenshot
        self.backdrop = NSImage(cgImage: screenshot, size: frame.size)
        self.scale = CGFloat(screenshot.width) / max(frame.width, 1)
        self.session = session
        super.init(frame: frame)
        buildToolbar()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair)
    }

    func clearSelection() {
        cancelText()
        selection = nil
        toolbar.isHidden = true
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        backdrop.draw(in: bounds, from: .zero, operation: .copy, fraction: 1,
                      respectFlipped: true, hints: nil)

        let dim = NSBezierPath(rect: bounds)
        if let s = selection, s.width > 0, s.height > 0 {
            dim.append(NSBezierPath(rect: s))
            dim.windingRule = .evenOdd
        }
        NSColor(white: 0, alpha: 0.45).setFill()
        dim.fill()

        guard let s = selection else {
            drawHint()
            return
        }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: s).addClip()
        annotations.forEach { drawAnnotation($0) }
        if let c = current { drawAnnotation(c) }
        NSGraphicsContext.restoreGraphicsState()

        let outline = NSBezierPath(rect: s.insetBy(dx: -0.5, dy: -0.5))
        outline.lineWidth = 1
        NSColor(white: 0, alpha: 0.6).setStroke()
        outline.stroke()
        outline.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.white.setStroke()
        outline.stroke()

        var label = "\(Int((s.width * scale).rounded())) × \(Int((s.height * scale).rounded()))"
        if let t = tool {
            label += t == .text ? "   \(Int(fontSize)) pt" : "   \(Int(lineWidth)) px"
        }
        let y = s.minY >= 26 ? s.minY - 26 : s.minY + 4
        drawPill(label, at: CGPoint(x: s.minX, y: y))
    }

    private func drawPill(_ text: String, at origin: CGPoint) {
        let str = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let size = str.size()
        let rect = NSRect(x: origin.x, y: origin.y, width: size.width + 14, height: size.height + 6)
        NSColor(white: 0, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        str.draw(at: CGPoint(x: rect.minX + 7, y: rect.minY + 3))
    }

    private func drawHint() {
        let text = "Drag to select an area   ·   Esc to cancel"
        let size = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ]).size()
        drawPill(text, at: CGPoint(x: (bounds.width - size.width - 14) / 2, y: bounds.height * 0.08))
    }

    // MARK: Toolbar

    private func iconButton(_ symbol: String, fallback: String, tip: String, action: Selector) -> NSButton {
        let b: NSButton
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
            b = NSButton(image: img, target: self, action: action)
        } else {
            b = NSButton(title: fallback, target: self, action: action)
        }
        b.isBordered = false
        b.toolTip = tip
        b.wantsLayer = true
        b.layer?.cornerRadius = 6
        b.contentTintColor = .white
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    private func separator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        v.translatesAutoresizingMaskIntoConstraints = false
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return v
    }

    private func buildToolbar() {
        var items: [NSView] = []
        let tools: [(String, String, String)] = [
            ("scribble", "Pen", "Pen (P)"),
            ("line.diagonal", "Line", "Line (L)"),
            ("arrow.up.right", "Arrow", "Arrow (A)"),
            ("rectangle", "Box", "Rectangle (R)"),
            ("highlighter", "Mark", "Marker (M)"),
            ("textformat", "Text", "Text (T)"),
        ]
        for (i, t) in tools.enumerated() {
            let b = iconButton(t.0, fallback: t.1, tip: t.2, action: #selector(toolTapped(_:)))
            b.tag = i
            toolButtons.append(b)
            items.append(b)
        }
        items.append(separator())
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
            items.append(b)
        }
        items.append(separator())
        items.append(iconButton("arrow.uturn.backward", fallback: "Undo", tip: "Undo (⌘Z)", action: #selector(undoTapped)))
        items.append(iconButton("doc.on.doc", fallback: "Copy", tip: "Copy (⌘C or Return)", action: #selector(copyTapped)))
        items.append(iconButton("square.and.arrow.down", fallback: "Save", tip: "Save (⌘S)", action: #selector(saveTapped)))
        items.append(iconButton("xmark", fallback: "✕", tip: "Close (Esc)", action: #selector(closeTapped)))

        let stack = NSStackView(views: items)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let bar = ToolbarView()
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.material = .hudWindow
        bar.blendingMode = .withinWindow
        bar.state = .active
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.layer?.masksToBounds = true
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bar.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        bar.setFrameSize(stack.fittingSize)
        bar.isHidden = true
        addSubview(bar)
        toolbar = bar
        refreshToolbar()
    }

    private func refreshToolbar() {
        for (i, b) in toolButtons.enumerated() {
            let active = tool?.rawValue == i
            b.layer?.backgroundColor = active ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        }
        for (i, b) in swatches.enumerated() {
            let active = i == colorIndex
            b.layer?.borderWidth = active ? 3 : 1
            b.layer?.borderColor = active ? NSColor.white.cgColor : NSColor(white: 1, alpha: 0.35).cgColor
        }
    }

    private func positionToolbar() {
        guard let s = selection else { return }
        let size = toolbar.frame.size
        let x = min(max(4, s.maxX - size.width), bounds.width - size.width - 4)
        let y: CGFloat
        if s.maxY + size.height + 10 <= bounds.height {
            y = s.maxY + 8
        } else if s.minY - size.height - 10 >= 0 {
            y = s.minY - size.height - 8
        } else {
            y = s.maxY - size.height - 8
        }
        toolbar.setFrameOrigin(CGPoint(x: x, y: y))
        toolbar.isHidden = false
    }

    @objc private func toolTapped(_ sender: NSButton) {
        guard let t = Tool(rawValue: sender.tag) else { return }
        setTool(t)
    }

    private func setTool(_ t: Tool) {
        commitText()
        tool = (tool == t) ? nil : t
        refreshToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    @objc private func colorTapped(_ sender: NSButton) {
        colorIndex = sender.tag
        editor?.textColor = color
        refreshToolbar()
    }

    @objc private func undoTapped() { undo() }
    @objc private func copyTapped() { finish(copy: true) }
    @objc private func saveTapped() { finish(copy: false) }
    @objc private func closeTapped() { session?.end(.cancel) }

    // MARK: Mouse

    private func clamp(_ p: CGPoint, to r: NSRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        let p = convert(event.locationInWindow, from: nil)
        if editor != nil {
            commitText()
            return
        }
        if let s = selection, let t = tool {
            let q = clamp(p, to: s)
            if t == .text {
                beginText(at: q)
                return
            }
            let freehand = (t == .pen || t == .marker)
            current = Annotation(tool: t, color: color,
                                 width: t == .marker ? lineWidth * 4 : lineWidth,
                                 points: freehand ? [q] : [q, q])
            drag = .drawing
        } else if let s = selection, s.contains(p) {
            drag = .moving(s, p)
        } else {
            session?.selectionStarted(in: self)
            drag = .selecting(p)
            selection = NSRect(origin: p, size: .zero)
            toolbar.isHidden = true
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch drag {
        case .selecting(let start):
            selection = rectBetween(start, clamp(p, to: bounds))
        case .moving(let origin, let start):
            var r = origin.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            r.origin.x = min(max(0, r.origin.x), bounds.width - r.width)
            r.origin.y = min(max(0, r.origin.y), bounds.height - r.height)
            selection = r
            positionToolbar()
        case .drawing:
            guard var c = current, let s = selection else { break }
            var q = clamp(p, to: s)
            if c.tool == .pen || c.tool == .marker {
                c.points.append(q)
            } else {
                if event.modifierFlags.contains(.shift) {
                    q = clamp(constrained(from: c.points[0], to: q, square: c.tool == .rect), to: s)
                }
                c.points[1] = q
            }
            current = c
        case .none:
            break
        }
        needsDisplay = true
    }

    /// Shift-drag: square boxes, and lines/arrows snapped to 45°.
    private func constrained(from a: CGPoint, to b: CGPoint, square: Bool) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        if square {
            let d = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d))
        }
        let step = CGFloat.pi / 4
        let ang = (atan2(dy, dx) / step).rounded() * step
        let len = hypot(dx, dy)
        return CGPoint(x: a.x + len * cos(ang), y: a.y + len * sin(ang))
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .selecting:
            if let s = selection, s.width >= 4, s.height >= 4 {
                positionToolbar()
            } else {
                selection = nil
                toolbar.isHidden = true
            }
        case .drawing:
            if let c = current { annotations.append(c) }
            current = nil
        default:
            break
        }
        drag = .none
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        session?.end(.cancel)
    }

    override func scrollWheel(with event: NSEvent) {
        wheelAccumulator += event.scrollingDeltaY
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 10 : 1
        guard abs(wheelAccumulator) >= threshold else { return }
        let step: CGFloat = wheelAccumulator > 0 ? 1 : -1
        wheelAccumulator = 0
        if tool == .text {
            fontSize = min(max(10, fontSize + step * 2), 120)
            if let e = editor {
                e.font = textFont(fontSize)
                e.frame.size.height = ceil(fontSize * 1.35)
            }
        } else {
            lineWidth = min(max(1, lineWidth + step), 30)
        }
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            session?.end(.cancel)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            finish(copy: true)
        default:
            let shortcuts: [String: Tool] = ["p": .pen, "l": .line, "a": .arrow,
                                             "r": .rect, "m": .marker, "t": .text]
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if selection != nil, mods.isEmpty,
               let ch = event.charactersIgnoringModifiers?.lowercased(),
               let t = shortcuts[ch] {
                setTool(t)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard editor == nil, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": finish(copy: true); return true
        case "s": finish(copy: false); return true
        case "z": undo(); return true
        case "w", "q": session?.end(.cancel); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // MARK: Text tool

    private func beginText(at p: CGPoint) {
        let f = NSTextField(string: "")
        f.font = textFont(fontSize)
        f.textColor = color
        f.isBordered = false
        f.isBezeled = false
        f.drawsBackground = true
        f.backgroundColor = colorIndex == whiteIndex
            ? NSColor(white: 0.1, alpha: 0.75) : NSColor(white: 1, alpha: 0.75)
        f.focusRingType = .none
        f.delegate = self
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.frame = NSRect(x: p.x - 2, y: p.y, width: 160, height: ceil(fontSize * 1.35))
        addSubview(f)
        window?.makeFirstResponder(f)
        editor = f
        editorOrigin = p
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = editor else { return }
        let w = f.attributedStringValue.size().width + 24
        f.frame.size.width = max(160, w)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelText()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitText()
            return true
        }
        return false
    }

    private func cancelText() {
        guard let f = editor else { return }
        editor = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func commitText() {
        guard let f = editor else { return }
        let text = f.stringValue
        let col = f.textColor ?? color
        let size = f.font?.pointSize ?? fontSize
        cancelText()
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            annotations.append(Annotation(tool: .text, color: col, width: 0,
                                          points: [editorOrigin], text: text, fontSize: size))
        }
        needsDisplay = true
    }

    // MARK: Actions

    private func undo() {
        if editor != nil {
            cancelText()
            return
        }
        if !annotations.isEmpty {
            annotations.removeLast()
            needsDisplay = true
        }
    }

    private func finish(copy: Bool) {
        commitText()
        guard let image = render() else {
            NSSound.beep()
            return
        }
        session?.end(copy ? .copy(image) : .save(image))
    }

    /// Crops the full-resolution capture to the selection and burns in annotations.
    private func render() -> CGImage? {
        guard let s = selection, s.width >= 1, s.height >= 1 else { return nil }
        let full = CGRect(x: 0, y: 0, width: screenshot.width, height: screenshot.height)
        let px = CGRect(x: s.minX * scale, y: s.minY * scale,
                        width: s.width * scale, height: s.height * scale).integral.intersection(full)
        guard px.width >= 1, px.height >= 1, let crop = screenshot.cropping(to: px) else { return nil }

        let w = Int(px.width), h = Int(px.height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))

        // Switch to a top-left origin in view points, matching the overlay.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -px.minX / scale, y: -px.minY / scale)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        annotations.forEach { drawAnnotation($0) }
        NSGraphicsContext.restoreGraphicsState()

        return ctx.makeImage()
    }
}

// MARK: - App delegate / menu bar

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?

    private var statusItem: NSStatusItem!
    private let hotKey = HotKey()
    private var session: CaptureSession?
    private var capturing = false

    private var captureItem: NSMenuItem!
    private var hotkeyItems: [NSMenuItem] = []
    private var quickSaveItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "LocalShot") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "LS"
        }
        statusItem.menu = buildMenu()

        hotKey.register(hotkeyOptions[Settings.hotkeyIndex])

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        return it
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        captureItem = item("Take Screenshot", #selector(captureFromMenu))
        menu.addItem(captureItem)
        menu.addItem(.separator())

        let hotkeyMenu = NSMenu()
        for (i, opt) in hotkeyOptions.enumerated() {
            let it = item(opt.title, #selector(chooseHotkey(_:)))
            it.tag = i
            hotkeyItems.append(it)
            hotkeyMenu.addItem(it)
        }
        let hotkeyRoot = NSMenuItem(title: "Hotkey", action: nil, keyEquivalent: "")
        hotkeyRoot.submenu = hotkeyMenu
        menu.addItem(hotkeyRoot)

        quickSaveItem = item("Save Without Asking", #selector(toggleQuickSave))
        menu.addItem(quickSaveItem)
        menu.addItem(item("Open Screenshots Folder", #selector(openFolder)))
        loginItem = item("Launch at Login", #selector(toggleLaunchAtLogin))
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(item("About LocalShot", #selector(showAbout)))
        menu.addItem(item("Quit LocalShot", #selector(quit), key: "q"))
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let current = Settings.hotkeyIndex
        captureItem.title = "Take Screenshot    \(hotkeyOptions[current].title)"
        for it in hotkeyItems { it.state = it.tag == current ? .on : .off }
        quickSaveItem.state = Settings.quickSave ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: Capture flow

    @objc private func captureFromMenu() {
        // Give the menu time to disappear so it isn't in the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.startCapture()
        }
    }

    func startCapture() {
        guard session == nil, !capturing else { return }
        capturing = true
        Task { @MainActor in
            do {
                let captures = try await captureAllScreens()
                capturing = false
                guard !captures.isEmpty else { return }
                session = CaptureSession(captures: captures) { [weak self] result in
                    self?.finish(result)
                }
            } catch {
                capturing = false
                showPermissionAlert()
            }
        }
    }

    private func finish(_ result: CaptureResult) {
        session = nil
        switch result {
        case .cancel:
            break
        case .copy(let image):
            copyToClipboard(image)
        case .save(let image):
            save(image)
        }
    }

    private func copyToClipboard(_ image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        let pb = NSPasteboard.general
        pb.declareTypes([.png, .tiff], owner: nil)
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        NSSound(named: NSSound.Name("Pop"))?.play()
    }

    private static func fileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: Date())).png"
    }

    private func save(_ image: CGImage) {
        let dir = Settings.saveDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var url = dir.appendingPathComponent(Self.fileName())
        if !Settings.quickSave {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png, .jpeg]
            panel.directoryURL = dir
            panel.nameFieldStringValue = Self.fileName()
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
            Settings.saveDirectory = chosen.deletingLastPathComponent()
        }

        let rep = NSBitmapImageRep(cgImage: image)
        let isJPEG = ["jpg", "jpeg"].contains(url.pathExtension.lowercased())
        let data = isJPEG
            ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            : rep.representation(using: .png, properties: [:])
        do {
            guard let data else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url)
            NSSound(named: NSSound.Name("Pop"))?.play()
        } catch {
            alert("Couldn't save the screenshot", error.localizedDescription)
        }
    }

    // MARK: Menu actions

    @objc private func chooseHotkey(_ sender: NSMenuItem) {
        Settings.hotkeyIndex = sender.tag
        hotKey.register(hotkeyOptions[sender.tag])
    }

    @objc private func toggleQuickSave() {
        Settings.quickSave.toggle()
    }

    @objc private func openFolder() {
        let dir = Settings.saveDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            alert("Couldn't change Launch at Login",
                  "Move LocalShot to your Applications folder and try again.\n\n\(error.localizedDescription)")
        }
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Lightshot-style screenshots that never leave your Mac."),
        ])
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    private func showPermissionAlert() {
        let a = NSAlert()
        a.messageText = "LocalShot needs Screen Recording permission"
        a.informativeText = """
            Open System Settings → Privacy & Security → Screen & System Audio Recording, \
            turn on LocalShot, then quit and reopen LocalShot.
            """
        a.addButton(withTitle: "Open System Settings")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Entry point

@main
struct LocalShotMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
