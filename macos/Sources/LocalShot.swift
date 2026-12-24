// LocalShot — a Lightshot-style screenshot tool for macOS that never leaves your Mac.
//
// Menu bar app. Press the hotkey (default ⌘⇧2), drag to select an area,
// annotate (pen, line, arrow, box, marker, text), then copy (⌘C / Return)
// or save (⌘S). Esc cancels. No network access of any kind.

import Cocoa
import Carbon.HIToolbox
import ScreenCaptureKit
import ServiceManagement
import ImageIO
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

    /// Show the app icon in the Dock (on by default).
    static var showInDock: Bool {
        get { d.object(forKey: "showInDock") == nil ? true : d.bool(forKey: "showInDock") }
        set { d.set(newValue, forKey: "showInDock") }
    }

    /// Smart guides, snapping and rulers (on by default).
    static var smartGuides: Bool {
        get { d.object(forKey: "smartGuides") == nil ? true : d.bool(forKey: "smartGuides") }
        set { d.set(newValue, forKey: "smartGuides") }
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

/// The 8 resize handles of a capture area: TL, T, TR, R, BR, B, BL, L.
func selectionHandles(_ r: NSRect) -> [CGPoint] {
    [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
     CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY),
     CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
}

func selectionHandle(at p: CGPoint, of r: NSRect) -> Int? {
    selectionHandles(r).firstIndex { hypot($0.x - p.x, $0.y - p.y) <= 9 }
}

/// Moves the edges belonging to `handle` by (dx, dy), kept inside `limits`.
func resizedRect(_ r: NSRect, handle: Int, dx: CGFloat, dy: CGFloat, within limits: NSRect) -> NSRect {
    var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
    if [0, 6, 7].contains(handle) { minX += dx }
    if [2, 3, 4].contains(handle) { maxX += dx }
    if [0, 1, 2].contains(handle) { minY += dy }
    if [4, 5, 6].contains(handle) { maxY += dy }
    func clampX(_ v: CGFloat) -> CGFloat { min(max(v, limits.minX), limits.maxX) }
    func clampY(_ v: CGFloat) -> CGFloat { min(max(v, limits.minY), limits.maxY) }
    return rectBetween(CGPoint(x: clampX(minX), y: clampY(minY)), CGPoint(x: clampX(maxX), y: clampY(maxY)))
}

@MainActor
func selectionHandleCursor(_ handle: Int) -> NSCursor {
    switch handle {
    case 1, 5: return .resizeUpDown
    case 3, 7: return .resizeLeftRight
    default: return .crosshair
    }
}

@MainActor
func drawSelectionHandles(_ r: NSRect) {
    for c in selectionHandles(r) {
        let box = NSRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)
        NSColor.white.setFill()
        NSBezierPath(rect: box).fill()
        let edge = NSBezierPath(rect: box)
        edge.lineWidth = 1
        NSColor(white: 0, alpha: 0.6).setStroke()
        edge.stroke()
    }
}

func rectBetween(_ a: CGPoint, _ b: CGPoint) -> NSRect {
    NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

func textFont(_ size: CGFloat) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: .semibold)
}

/// Bounding box of an annotation in view points (stroke width not included).
@MainActor
func annotationBounds(_ a: Annotation) -> NSRect {
    if a.tool == .text {
        let size = NSAttributedString(string: a.text, attributes: [.font: textFont(a.fontSize)]).size()
        return NSRect(origin: a.points[0], size: size)
    }
    let xs = a.points.map(\.x), ys = a.points.map(\.y)
    guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
    return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
}

func distanceToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

/// True if point `p` is on (or close enough to) the annotation to grab it.
@MainActor
func annotationHit(_ a: Annotation, _ p: CGPoint, edgeOnly: Bool = false) -> Bool {
    let tolerance = max(6, a.width / 2 + 4)
    switch a.tool {
    case .rect:
        let r = annotationBounds(a)
        let outer = r.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        if !edgeOnly || r.width < tolerance * 2 || r.height < tolerance * 2 { return outer }
        return outer && !r.insetBy(dx: tolerance, dy: tolerance).contains(p)
    case .text:
        return annotationBounds(a).insetBy(dx: -tolerance, dy: -tolerance).contains(p)
    case .line, .arrow:
        return distanceToSegment(p, a.points[0], a.points[1]) <= tolerance
    case .pen, .marker:
        if a.points.count == 1 { return hypot(p.x - a.points[0].x, p.y - a.points[0].y) <= tolerance }
        for i in 1..<a.points.count where distanceToSegment(p, a.points[i - 1], a.points[i]) <= tolerance {
            return true
        }
        return false
    }
}

let guideColor = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.55, alpha: 1)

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

/// Global hotkeys. id 1 = screenshot, id 2 = screen recording,
/// id 3 = pause / resume (registered only while a recording is running), id 4 = long screenshot.
final class HotKey {
    private var refs: [UInt32: EventHotKeyRef] = [:]

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            Task { @MainActor in AppDelegate.shared?.hotKeyPressed(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// Gives the shortcut back to other apps.
    func unregister(id: UInt32) {
        if let old = refs.removeValue(forKey: id) { UnregisterEventHotKey(old) }
    }

    func register(id: UInt32, _ option: HotkeyOption) {
        unregister(id: id)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4C53_4854), id: id) // 'LSHT'
        RegisterEventHotKey(UInt32(option.keyCode), UInt32(option.modifiers), hotKeyID,
                            GetApplicationEventTarget(), 0, &ref)
        if let ref { refs[id] = ref }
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
    case long(RecordTarget)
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
        case movingAnnotation(Int, [CGPoint], CGPoint)
        case movingEndpoint(Int, Int, CGPoint)
        case resizing(Int, Annotation, Int, CGPoint)   // index, original, corner, press point
        case resizingSelection(Int, NSRect, CGPoint)   // handle, original area, press point
    }

    private let snapThreshold: CGFloat = 6
    private var guidesX: [CGFloat] = []
    private var guidesY: [CGFloat] = []
    private var selectedIndex: Int?
    private var history: [[Annotation]] = []
    private var drawAnchor = CGPoint.zero
    private var moveButton: NSButton!
    private var editingOriginal: (index: Int, annotation: Annotation)?
    private let handleRadius: CGFloat = 9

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
    private var lastScrollEdit: (index: Int, time: Date)?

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

    // MARK: Resizing annotations

    private func selectionPad(_ a: Annotation) -> CGFloat { max(4, a.width / 2 + 3) }

    /// Corner handles (TL, TR, BL, BR) of the selected box, freehand stroke or text.
    private func resizeHandles(_ i: Int) -> [CGPoint] {
        guard annotations.indices.contains(i) else { return [] }
        let a = annotations[i]
        guard a.tool != .line, a.tool != .arrow else { return [] }
        let r = annotationBounds(a).insetBy(dx: -selectionPad(a), dy: -selectionPad(a))
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    private func resizeHandleIndex(at p: CGPoint) -> Int? {
        guard let i = selectedIndex else { return nil }
        return resizeHandles(i).firstIndex { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }
    }

    /// Scales `a` so that, relative to `anchor`, x grows by `sx` and y by `sy`.
    /// Text scales uniformly (its font size changes); strokes keep their thickness.
    private func scaled(_ a: Annotation, anchor: CGPoint, sx: CGFloat, sy: CGFloat) -> Annotation {
        var out = a
        if a.tool == .text {
            let k = sx
            out.fontSize = min(max(8, a.fontSize * k), 300)
            let real = out.fontSize / a.fontSize
            let b = annotationBounds(a)
            let x = b.minX < anchor.x - 0.5 ? anchor.x - (anchor.x - b.minX) * real : anchor.x + (b.minX - anchor.x) * real
            let y = b.minY < anchor.y - 0.5 ? anchor.y - (anchor.y - b.minY) * real : anchor.y + (b.minY - anchor.y) * real
            out.points = [CGPoint(x: x, y: y)]
        } else {
            out.points = a.points.map {
                CGPoint(x: anchor.x + ($0.x - anchor.x) * sx, y: anchor.y + ($0.y - anchor.y) * sy)
            }
        }
        return out
    }

    /// Enlarges (factor > 1) or shrinks the selected annotation around its centre.
    private func scaleSelected(by factor: CGFloat, recordUndo: Bool = true) {
        guard let i = selectedIndex, annotations.indices.contains(i) else { return }
        let a = annotations[i]
        let b = annotationBounds(a)
        if a.tool != .text, max(b.width, b.height) * factor < 6 { return }
        if recordUndo { pushHistory() }
        let center = CGPoint(x: b.midX, y: b.midY)
        if a.tool == .text {
            var t = a
            t.fontSize = min(max(8, a.fontSize * factor), 300)
            let real = t.fontSize / a.fontSize
            t.points = [CGPoint(x: center.x - b.width * real / 2, y: center.y - b.height * real / 2)]
            annotations[i] = t
        } else {
            annotations[i] = scaled(a, anchor: center, sx: factor, sy: factor)
        }
        needsDisplay = true
    }

    private func hitIndex(_ p: CGPoint, edgeOnly: Bool = false) -> Int? {
        annotations.indices.reversed().first { annotationHit(annotations[$0], p, edgeOnly: edgeOnly) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Hover feedback: open hand over draggable annotations, crosshair over arrow ends.
    override func mouseMoved(with event: NSEvent) {
        guard let s = selection, editor == nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if resizeHandleIndex(at: p) != nil {
            NSCursor.crosshair.set()
            return
        }
        if !toolbar.isHidden, let h = selectionHandle(at: p, of: s) {
            selectionHandleCursor(h).set()
            return
        }
        guard s.contains(p) else { return }
        if let i = selectedIndex, annotations.indices.contains(i),
           annotations[i].tool == .line || annotations[i].tool == .arrow,
           annotations[i].points.contains(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
            NSCursor.crosshair.set()
            return
        }
        let canGrab = tool == nil || (tool != .pen && tool != .marker)
        if canGrab, hitIndex(p, edgeOnly: tool != nil) != nil {
            NSCursor.openHand.set()
        } else if tool == nil {
            NSCursor.arrow.set()
        } else {
            (tool == .text ? NSCursor.iBeam : NSCursor.crosshair).set()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .text ? .iBeam : .crosshair)
    }

    func clearSelection() {
        cancelText()
        selectedIndex = nil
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
        if let i = selectedIndex, annotations.indices.contains(i),
           annotations[i].tool == .line || annotations[i].tool == .arrow {
            for pt in annotations[i].points {
                let r = NSRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)
                let dot = NSBezierPath(ovalIn: r)
                NSColor.white.setFill()
                dot.fill()
                dot.lineWidth = 2
                NSColor.controlAccentColor.setStroke()
                dot.stroke()
            }
        } else if let i = selectedIndex, annotations.indices.contains(i) {
            let a = annotations[i]
            let pad = selectionPad(a)
            let box = NSBezierPath(rect: annotationBounds(a).insetBy(dx: -pad, dy: -pad))
            box.lineWidth = 1.5
            box.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            box.stroke()
            for c in resizeHandles(i) {
                let r = NSRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9)
                NSColor.white.setFill()
                NSBezierPath(rect: r).fill()
                let edge = NSBezierPath(rect: r)
                edge.lineWidth = 1.5
                NSColor.controlAccentColor.setStroke()
                edge.stroke()
            }
        }
        if let active = activeShapeBounds(), Settings.smartGuides {
            drawRulers(in: s, highlight: active)
            drawGuides(in: s)
            drawDistances(from: active, to: s)
        }
        NSGraphicsContext.restoreGraphicsState()
        drawMeasurementLabel()

        let outline = NSBezierPath(rect: s.insetBy(dx: -0.5, dy: -0.5))
        outline.lineWidth = 1
        NSColor(white: 0, alpha: 0.6).setStroke()
        outline.stroke()
        outline.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.white.setStroke()
        outline.stroke()

        var showHandles = !toolbar.isHidden
        if case .resizingSelection = drag { showHandles = true }
        if showHandles { drawSelectionHandles(s) }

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

    // MARK: Smart guides, rulers & measurements

    /// Bounds of the shape currently being drawn or moved, if any.
    private func activeShapeBounds() -> NSRect? {
        switch drag {
        case .drawing:
            guard let c = current, c.tool != .pen, c.tool != .marker else { return nil }
            return annotationBounds(c)
        case .movingAnnotation(let i, _, _), .movingEndpoint(let i, _, _), .resizing(let i, _, _, _):
            return annotations.indices.contains(i) ? annotationBounds(annotations[i]) : nil
        default:
            return nil
        }
    }

    private func px(_ v: CGFloat) -> Int { Int((v * scale).rounded()) }

    /// Snap targets: edges and centre of the capture area and of every other annotation.
    private func snapTargets(excluding skip: Int?) -> (xs: [CGFloat], ys: [CGFloat]) {
        guard let s = selection else { return ([], []) }
        var xs = [s.minX, s.midX, s.maxX], ys = [s.minY, s.midY, s.maxY]
        for (i, a) in annotations.enumerated() where i != skip {
            let b = annotationBounds(a)
            xs += [b.minX, b.midX, b.maxX]
            ys += [b.minY, b.midY, b.maxY]
        }
        return (xs, ys)
    }

    /// Snaps a moving edge. With an `anchor` (the fixed opposite edge) it also tries to
    /// put the shape's centre on a target. Returns the new edge and the guide to draw.
    private func snapAxis(_ edge: CGFloat, anchor: CGFloat?, targets: [CGFloat]) -> (CGFloat, CGFloat)? {
        var best: (dist: CGFloat, value: CGFloat, guide: CGFloat)?
        for t in targets {
            let d = abs(t - edge)
            if d <= snapThreshold, d < (best?.dist ?? .infinity) { best = (d, t, t) }
            if let a = anchor {
                let dm = abs(t - (a + edge) / 2)
                if dm <= snapThreshold, dm < (best?.dist ?? .infinity) { best = (dm, 2 * t - a, t) }
            }
        }
        return best.map { ($0.value, $0.guide) }
    }

    /// Best offset that lines any of `values` up with a target.
    private func snapOffset(_ values: [CGFloat], targets: [CGFloat]) -> (CGFloat, CGFloat)? {
        var best: (dist: CGFloat, delta: CGFloat, guide: CGFloat)?
        for v in values {
            for t in targets {
                let d = abs(t - v)
                if d <= snapThreshold, d < (best?.dist ?? .infinity) { best = (d, t - v, t) }
            }
        }
        return best.map { ($0.delta, $0.guide) }
    }

    private func snapPoint(_ p: CGPoint, anchor: CGPoint? = nil, excluding skip: Int? = nil) -> CGPoint {
        let t = snapTargets(excluding: skip)
        var q = p
        if let r = snapAxis(p.x, anchor: anchor?.x, targets: t.xs) { q.x = r.0; guidesX.append(r.1) }
        if let r = snapAxis(p.y, anchor: anchor?.y, targets: t.ys) { q.y = r.0; guidesY.append(r.1) }
        return q
    }

    private func snappingEnabled(_ event: NSEvent) -> Bool {
        Settings.smartGuides && !event.modifierFlags.contains(.command)
    }

    private func drawGuides(in s: NSRect) {
        guard !guidesX.isEmpty || !guidesY.isEmpty else { return }
        let path = NSBezierPath()
        path.lineWidth = 1
        for x in Set(guidesX) {
            path.move(to: CGPoint(x: x, y: s.minY))
            path.line(to: CGPoint(x: x, y: s.maxY))
        }
        for y in Set(guidesY) {
            path.move(to: CGPoint(x: s.minX, y: y))
            path.line(to: CGPoint(x: s.maxX, y: y))
        }
        guideColor.setStroke()
        path.stroke()
    }

    /// Pixel rulers along the top and left edges of the capture area,
    /// with the active shape's span highlighted.
    private func drawRulers(in s: NSRect, highlight b: NSRect) {
        let t: CGFloat = 16
        guard s.width > t * 3, s.height > t * 3 else { return }
        let top = NSRect(x: s.minX, y: s.minY, width: s.width, height: t)
        let left = NSRect(x: s.minX, y: s.minY + t, width: t, height: s.height - t)
        NSColor(white: 0, alpha: 0.62).setFill()
        NSBezierPath(rect: top).fill()
        NSBezierPath(rect: left).fill()

        NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
        let hx = NSRect(x: b.minX, y: s.minY, width: max(1, b.width), height: t).intersection(top)
        let hy = NSRect(x: s.minX, y: b.minY, width: t, height: max(1, b.height)).intersection(left)
        if !hx.isEmpty { NSBezierPath(rect: hx).fill() }
        if !hy.isEmpty { NSBezierPath(rect: hy).fill() }

        // Pick a tick spacing (in real pixels) that is at least 5 pt apart on screen.
        let steps: [CGFloat] = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000]
        let stepPx = steps.first { $0 / scale >= 5 } ?? 1000
        let step = stepPx / scale
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular),
            .foregroundColor: NSColor(white: 1, alpha: 0.85),
        ]
        let ticks = NSBezierPath()
        ticks.lineWidth = 1

        var i = 0
        var x = s.minX
        while x <= s.maxX {
            let major = i % 5 == 0
            let len = major ? t * 0.55 : t * 0.25
            ticks.move(to: CGPoint(x: x + 0.5, y: s.minY + t - len))
            ticks.line(to: CGPoint(x: x + 0.5, y: s.minY + t))
            if major, i > 0, x + 20 < s.maxX {
                NSAttributedString(string: "\(Int(CGFloat(i) * stepPx))", attributes: attrs)
                    .draw(at: CGPoint(x: x + 2, y: s.minY + 1))
            }
            i += 1
            x = s.minX + CGFloat(i) * step
        }
        i = 0
        var y = s.minY
        while y <= s.maxY {
            let major = i % 5 == 0
            let len = major ? t * 0.55 : t * 0.25
            if y >= s.minY + t {
                ticks.move(to: CGPoint(x: s.minX + t - len, y: y + 0.5))
                ticks.line(to: CGPoint(x: s.minX + t, y: y + 0.5))
                if major, y + 12 < s.maxY {
                    NSAttributedString(string: "\(Int(CGFloat(i) * stepPx))", attributes: attrs)
                        .draw(at: CGPoint(x: s.minX + 1, y: y + 1))
                }
            }
            i += 1
            y = s.minY + CGFloat(i) * step
        }
        NSColor(white: 1, alpha: 0.7).setStroke()
        ticks.stroke()
    }

    /// Dashed distance lines from the active shape to each edge of the capture area.
    private func drawDistances(from b: NSRect, to s: NSRect) {
        let segments: [(CGPoint, CGPoint, CGFloat)] = [
            (CGPoint(x: s.minX, y: b.midY), CGPoint(x: b.minX, y: b.midY), b.minX - s.minX),
            (CGPoint(x: b.maxX, y: b.midY), CGPoint(x: s.maxX, y: b.midY), s.maxX - b.maxX),
            (CGPoint(x: b.midX, y: s.minY), CGPoint(x: b.midX, y: b.minY), b.minY - s.minY),
            (CGPoint(x: b.midX, y: b.maxY), CGPoint(x: b.midX, y: s.maxY), s.maxY - b.maxY),
        ]
        for (a, e, gap) in segments where gap > 14 {
            let path = NSBezierPath()
            path.lineWidth = 1
            path.setLineDash([3, 3], count: 2, phase: 0)
            path.move(to: a)
            path.line(to: e)
            guideColor.withAlphaComponent(0.85).setStroke()
            path.stroke()
            let label = NSAttributedString(string: "\(px(gap))", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.white,
            ])
            let size = label.size()
            let mid = CGPoint(x: (a.x + e.x) / 2, y: (a.y + e.y) / 2)
            let r = NSRect(x: mid.x - size.width / 2 - 4, y: mid.y - size.height / 2 - 1,
                           width: size.width + 8, height: size.height + 2)
            guideColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            label.draw(at: CGPoint(x: r.minX + 4, y: r.minY + 1))
        }
    }

    /// Live size / length / position readout next to the shape being drawn or moved.
    private func drawMeasurementLabel() {
        guard Settings.smartGuides, let s = selection else { return }
        var readout: String?
        var anchor = CGPoint.zero
        switch drag {
        case .drawing:
            guard let c = current else { return }
            switch c.tool {
            case .rect:
                let r = rectBetween(c.points[0], c.points[1])
                readout = "\(px(r.width)) × \(px(r.height))"
                anchor = CGPoint(x: r.maxX, y: r.maxY)
            case .line, .arrow:
                let a = c.points[0], b = c.points[1]
                let len = hypot(b.x - a.x, b.y - a.y)
                var deg = atan2(a.y - b.y, b.x - a.x) * 180 / .pi
                if deg < 0 { deg += 360 }
                readout = "\(px(len)) px   \(Int(deg.rounded()))°"
                anchor = b
            default:
                return
            }
        case .resizing(let i, _, _, _):
            guard annotations.indices.contains(i) else { return }
            let ann = annotations[i]
            let r = annotationBounds(ann)
            readout = ann.tool == .text ? "\(Int(ann.fontSize.rounded())) pt" : "\(px(r.width)) × \(px(r.height))"
            anchor = CGPoint(x: r.maxX, y: r.maxY)
        case .movingEndpoint(let i, _, _):
            guard annotations.indices.contains(i) else { return }
            let a = annotations[i].points[0], b = annotations[i].points[1]
            let len = hypot(b.x - a.x, b.y - a.y)
            var deg = atan2(a.y - b.y, b.x - a.x) * 180 / .pi
            if deg < 0 { deg += 360 }
            readout = "\(px(len)) px   \(Int(deg.rounded()))°"
            anchor = b
        case .movingAnnotation(let i, _, _):
            guard annotations.indices.contains(i) else { return }
            let b = annotationBounds(annotations[i])
            readout = "X \(px(b.minX - s.minX))   Y \(px(b.minY - s.minY))"
            anchor = CGPoint(x: b.maxX, y: b.maxY)
        default:
            return
        }
        guard let text = readout else { return }
        let size = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        ]).size()
        let x = min(anchor.x + 12, bounds.width - size.width - 18)
        let y = min(anchor.y + 12, bounds.height - size.height - 10)
        drawPill(text, at: CGPoint(x: x, y: y))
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
        // Long screenshot first, apart from Copy/Save so it isn't clicked by accident.
        items.append(iconButton("arrow.down.doc", fallback: "Long", tip: "Long screenshot: scroll this area and stitch it",
                                action: #selector(longTapped)))
        items.append(separator())
        moveButton = iconButton("cursorarrow", fallback: "Move", tip: "Move / select annotations (V)",
                                action: #selector(moveTapped))
        items.append(moveButton)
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
        moveButton.layer?.backgroundColor = tool == nil
            ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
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

    @objc private func moveTapped() {
        commitText()
        tool = nil
        refreshToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    private func setTool(_ t: Tool) {
        commitText()
        tool = (tool == t) ? nil : t
        if tool != nil { selectedIndex = nil }
        refreshToolbar()
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    @objc private func colorTapped(_ sender: NSButton) {
        colorIndex = sender.tag
        editor?.textColor = color
        if let i = selectedIndex, annotations.indices.contains(i) {   // recolour the selected shape
            pushHistory()
            annotations[i].color = color
            needsDisplay = true
        }
        refreshToolbar()
    }

    private func pushHistory() {
        history.append(annotations)
        if history.count > 200 { history.removeFirst() }
    }

    @objc private func undoTapped() { undo() }
    @objc private func copyTapped() { finish(copy: true) }
    @objc private func saveTapped() { finish(copy: false) }
    @objc private func closeTapped() { session?.end(.cancel) }
    @objc private func longTapped() {
        guard let s = selection, s.width >= 20, s.height >= 20, let screen = window?.screen else {
            NSSound.beep()
            return
        }
        session?.end(.long((screen: screen, rect: s.integral)))
    }

    // MARK: Mouse

    private func clamp(_ p: CGPoint, to r: NSRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        let p = convert(event.locationInWindow, from: nil)
        guidesX = []
        guidesY = []
        if editor != nil {
            commitText()
            return
        }
        if selection != nil, let i = selectedIndex, annotations.indices.contains(i),
           let corner = resizeHandleIndex(at: p) {
            pushHistory()
            drag = .resizing(i, annotations[i], corner, p)
            needsDisplay = true
            return
        }
        if let s = selection, !toolbar.isHidden, let h = selectionHandle(at: p, of: s) {
            drag = .resizingSelection(h, s, p)
            toolbar.isHidden = true
            needsDisplay = true
            return
        }
        if let s = selection, s.contains(p) {
            // Drag an end of the selected arrow/line.
            if let i = selectedIndex, annotations.indices.contains(i),
               annotations[i].tool == .line || annotations[i].tool == .arrow,
               let k = annotations[i].points.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
                pushHistory()
                drag = .movingEndpoint(i, k, annotations[i].points[k])
                needsDisplay = true
                return
            }
            // Double-click a text annotation to edit it.
            if event.clickCount == 2, let i = hitIndex(p), annotations[i].tool == .text {
                editText(at: i)
                return
            }
            // With a shape or text tool active, clicking an existing annotation drags it
            // instead of drawing a new one (pen and marker always draw).
            if let t = tool, t != .pen, t != .marker, let i = hitIndex(p, edgeOnly: true) {
                selectedIndex = i
                pushHistory()
                drag = .movingAnnotation(i, annotations[i].points, p)
                NSCursor.closedHand.set()
                needsDisplay = true
                return
            }
        }
        if let s = selection, let t = tool {
            selectedIndex = nil
            var q = clamp(p, to: s)
            let freehand = (t == .pen || t == .marker)
            if !freehand, snappingEnabled(event) { q = clamp(snapPoint(q), to: s) }
            if t == .text {
                guidesX = []
                guidesY = []
                beginText(at: q)
                return
            }
            drawAnchor = q
            current = Annotation(tool: t, color: color,
                                 width: t == .marker ? lineWidth * 4 : lineWidth,
                                 points: freehand ? [q] : [q, q])
            drag = .drawing
        } else if let s = selection, s.contains(p) {
            if let i = hitIndex(p) {
                selectedIndex = i
                NSCursor.closedHand.set()
                pushHistory()
                drag = .movingAnnotation(i, annotations[i].points, p)
            } else {
                selectedIndex = nil
                drag = .moving(s, p)
            }
        } else {
            selectedIndex = nil
            session?.selectionStarted(in: self)
            drag = .selecting(p)
            selection = NSRect(origin: p, size: .zero)
            toolbar.isHidden = true
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guidesX = []
        guidesY = []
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
                let a = drawAnchor
                let fromCenter = c.tool == .rect && event.modifierFlags.contains(.option)
                if event.modifierFlags.contains(.shift) {
                    q = clamp(constrained(from: a, to: q, square: c.tool == .rect), to: s)
                } else if snappingEnabled(event) {
                    // Boxes drawn corner-to-corner can also snap their centre (auto-centre).
                    let anchor: CGPoint? = (c.tool == .rect && !fromCenter) ? a : nil
                    q = clamp(snapPoint(q, anchor: anchor), to: s)
                }
                if fromCenter {
                    c.points[0] = clamp(CGPoint(x: 2 * a.x - q.x, y: 2 * a.y - q.y), to: s)
                } else {
                    c.points[0] = a
                }
                c.points[1] = q
            }
            current = c

        case .resizingSelection(let h, let original, let start):
            selection = resizedRect(original, handle: h, dx: p.x - start.x, dy: p.y - start.y, within: bounds)

        case .resizing(let i, let original, let corner, let start):
            guard let s = selection, annotations.indices.contains(i) else { break }
            let b = annotationBounds(original)
            let corners = [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY),
                           CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
            let moving = corners[corner]
            let anchor = corners[3 - corner]           // the opposite corner stays put
            var target = CGPoint(x: moving.x + p.x - start.x, y: moving.y + p.y - start.y)
            if snappingEnabled(event) { target = snapPoint(target, excluding: i) }
            target = clamp(target, to: s)
            func ratio(_ new: CGFloat, _ old: CGFloat, _ a: CGFloat) -> CGFloat {
                let span = old - a
                guard abs(span) > 1 else { return 1 }
                let r = (new - a) / span
                return max(r, 6 / abs(span))             // no flipping, keep at least 6 pt
            }
            var sx = ratio(target.x, moving.x, anchor.x)
            var sy = ratio(target.y, moving.y, anchor.y)
            if b.width <= 1 { sx = sy }
            if b.height <= 1 { sy = sx }
            if original.tool == .text || event.modifierFlags.contains(.shift) {
                let k = abs(sx - 1) > abs(sy - 1) ? sx : sy
                sx = k
                sy = k
            }
            annotations[i] = scaled(original, anchor: anchor, sx: sx, sy: sy)

        case .movingEndpoint(let i, let k, _):
            guard let s = selection, annotations.indices.contains(i) else { break }
            var q = clamp(p, to: s)
            let other = annotations[i].points[1 - k]
            if event.modifierFlags.contains(.shift) {
                q = clamp(constrained(from: other, to: q, square: false), to: s)
            } else if snappingEnabled(event) {
                q = clamp(snapPoint(q, excluding: i), to: s)
            }
            annotations[i].points[k] = q

        case .movingAnnotation(let i, let original, let start):
            guard let s = selection, annotations.indices.contains(i) else { break }
            var dx = p.x - start.x, dy = p.y - start.y
            var moved = annotations[i]
            moved.points = original
            let ob = annotationBounds(moved)
            if snappingEnabled(event) {
                let t = snapTargets(excluding: i)
                let b = ob.offsetBy(dx: dx, dy: dy)
                if let r = snapOffset([b.minX, b.midX, b.maxX], targets: t.xs) { dx += r.0; guidesX.append(r.1) }
                if let r = snapOffset([b.minY, b.midY, b.maxY], targets: t.ys) { dy += r.0; guidesY.append(r.1) }
            }
            // keep the shape inside the capture area
            if ob.width <= s.width { dx = min(max(dx, s.minX - ob.minX), s.maxX - ob.maxX) }
            if ob.height <= s.height { dy = min(max(dy, s.minY - ob.minY), s.maxY - ob.maxY) }
            moved.points = original.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            annotations[i] = moved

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
            if let c = current {
                pushHistory()
                annotations.append(c)
            }
            current = nil
        case .resizingSelection(_, let original, _):
            if let s = selection, s.width < 4 || s.height < 4 { selection = original }
            positionToolbar()
        case .resizing(let i, let original, _, _):
            if annotations.indices.contains(i), annotations[i].points == original.points,
               annotations[i].fontSize == original.fontSize { _ = history.popLast() }
        case .movingEndpoint(let i, let k, let original):
            if annotations.indices.contains(i), annotations[i].points[k] == original { _ = history.popLast() }
        case .movingAnnotation(let i, let original, _):
            // a click without movement shouldn't create an undo step
            if annotations.indices.contains(i), annotations[i].points == original { _ = history.popLast() }
        default:
            break
        }
        drag = .none
        guidesX = []
        guidesY = []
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
        // Scroll over an annotation (or with one selected) to resize it:
        // plain scroll = thickness / text size (an arrow's head grows with it),
        // Option + scroll = scale the whole shape.
        let p = convert(event.locationInWindow, from: nil)
        var target: Int?
        if editor == nil, let s = selection, s.contains(p) { target = hitIndex(p) }
        if target == nil, let i = selectedIndex, annotations.indices.contains(i) { target = i }
        if let i = target {
            selectedIndex = i
            let now = Date()
            if lastScrollEdit?.index != i || now.timeIntervalSince(lastScrollEdit?.time ?? .distantPast) > 0.8 {
                pushHistory()   // one undo step per scroll gesture
            }
            lastScrollEdit = (i, now)
            if event.modifierFlags.contains(.option) {
                scaleSelected(by: step > 0 ? 1.06 : 1 / 1.06, recordUndo: false)
            } else if annotations[i].tool == .text {
                annotations[i].fontSize = min(max(8, annotations[i].fontSize + step * 2), 300)
            } else {
                let unit: CGFloat = annotations[i].tool == .marker ? 4 : 1
                annotations[i].width = min(max(1, annotations[i].width + step * unit), 120)
            }
            needsDisplay = true
            return
        }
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
        let code = Int(event.keyCode)
        switch code {
        case kVK_Escape:
            if selectedIndex != nil {
                selectedIndex = nil
                needsDisplay = true
            } else {
                session?.end(.cancel)
            }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            finish(copy: true)
        case kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Minus, kVK_ANSI_Equal:
            guard selectedIndex != nil else { super.keyDown(with: event); break }
            let bigger = code == kVK_ANSI_RightBracket || code == kVK_ANSI_Equal
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 0.25 : 0.1
            scaleSelected(by: bigger ? 1 + step : 1 / (1 + step))
        case kVK_Delete, kVK_ForwardDelete:
            if let i = selectedIndex, annotations.indices.contains(i) {
                pushHistory()
                annotations.remove(at: i)
                selectedIndex = nil
                needsDisplay = true
            }
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard let i = selectedIndex, annotations.indices.contains(i) else { break }
            let step: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) / scale
            let dx: CGFloat = code == kVK_LeftArrow ? -step : code == kVK_RightArrow ? step : 0
            let dy: CGFloat = code == kVK_UpArrow ? -step : code == kVK_DownArrow ? step : 0
            if !event.isARepeat { pushHistory() }
            annotations[i].points = annotations[i].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            needsDisplay = true
        default:
            let shortcuts: [String: Tool] = ["p": .pen, "l": .line, "a": .arrow,
                                             "r": .rect, "m": .marker, "t": .text]
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if selection != nil, mods.isEmpty, ch == "v" {
                moveTapped()
            } else if selection != nil, mods.isEmpty, let t = shortcuts[ch] {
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

    private func editText(at i: Int) {
        let a = annotations[i]
        pushHistory()
        annotations.remove(at: i)
        selectedIndex = nil
        editingOriginal = (i, a)
        beginText(at: a.points[0], text: a.text, color: a.color, size: a.fontSize)
    }

    private func beginText(at p: CGPoint, text: String = "", color textColor: NSColor? = nil, size: CGFloat? = nil) {
        let col = textColor ?? color
        let pointSize = size ?? fontSize
        let f = NSTextField(string: text)
        f.font = textFont(pointSize)
        f.textColor = col
        f.isBordered = false
        f.isBezeled = false
        f.drawsBackground = true
        let isLight = (col.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.9
            && (col.usingColorSpace(.sRGB)?.saturationComponent ?? 1) < 0.1
        f.backgroundColor = isLight ? NSColor(white: 0.1, alpha: 0.75) : NSColor(white: 1, alpha: 0.75)
        f.focusRingType = .none
        f.delegate = self
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        let width = max(160, f.attributedStringValue.size().width + 24)
        f.frame = NSRect(x: p.x - 2, y: p.y, width: width, height: ceil(pointSize * 1.35))
        addSubview(f)
        window?.makeFirstResponder(f)
        editor = f
        editorOrigin = p
        f.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        needsDisplay = true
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

    private func removeEditor() {
        guard let f = editor else { return }
        editor = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    /// Esc while typing: discard the edit (an edited text goes back to how it was).
    private func cancelText() {
        guard editor != nil else { return }
        removeEditor()
        if let orig = editingOriginal {
            annotations.insert(orig.annotation, at: min(orig.index, annotations.count))
            _ = history.popLast()
            editingOriginal = nil
        }
    }

    private func commitText() {
        guard let f = editor else { return }
        let text = f.stringValue
        let col = f.textColor ?? color
        let size = f.font?.pointSize ?? fontSize
        let orig = editingOriginal
        editingOriginal = nil
        removeEditor()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let a = Annotation(tool: .text, color: col, width: 0,
                           points: [editorOrigin], text: text, fontSize: size)
        if let orig {
            // history already holds the state from before the edit
            let i = min(orig.index, annotations.count)
            annotations.insert(a, at: i)
            selectedIndex = i
        } else {
            pushHistory()
            annotations.append(a)
        }
        needsDisplay = true
    }

    // MARK: Actions

    private func undo() {
        if editor != nil {
            cancelText()
            return
        }
        if let previous = history.popLast() {
            annotations = previous
            selectedIndex = nil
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
    private let recording = RecordingController()
    private let longShot = LongShotController()
    private var longEditors: [LongShotEditor] = []
    private var editors: [VideoEditor] = []
    private var session: CaptureSession?
    private var capturing = false

    private var captureItem: NSMenuItem!
    private var hotkeyItems: [NSMenuItem] = []
    private var quickSaveItem: NSMenuItem!
    private var saveFolderItem: NSMenuItem!
    private var guidesItem: NSMenuItem!
    private var dockItem: NSMenuItem!
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSApp.mainMenu = buildMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "LocalShot") {
            img.isTemplate = true
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "LS"
        }
        let menu = buildMenu()
        statusItem.menu = menu

        recording.statusItem = statusItem
        recording.statusMenu = menu
        recording.showAlert = { [weak self] title, text in self?.alert(title, text) }
        recording.showPermissionAlert = { [weak self] in self?.showPermissionAlert() }
        recording.onHotkeyChange = { [weak self] opt in self?.hotKey.register(id: 2, opt) }
        recording.onRecordingChange = { [weak self] live in
            if live {
                self?.hotKey.register(id: 3, pauseHotkey)
            } else {
                self?.hotKey.unregister(id: 3)
            }
        }
        recording.openEditor = { [weak self] url in self?.openEditor(url, fresh: true) }

        hotKey.register(id: 1, hotkeyOptions[Settings.hotkeyIndex])
        hotKey.register(id: 2, recordHotkeyOptions[Settings.recordHotkeyIndex])
        hotKey.register(id: 4, longHotkey)

        longShot.showAlert = { [weak self] title, text in self?.alert(title, text) }
        longShot.showPermissionAlert = { [weak self] in self?.showPermissionAlert() }
        longShot.onFinished = { [weak self] image, scale in self?.openLongEditor(image, scale: scale) }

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
        menu.addItem(item("Long Screenshot    \(longHotkey.title)", #selector(longFromMenu)))
        for it in recording.makeMenuItems() { menu.addItem(it) }
        menu.addItem(item("Edit Image…", #selector(chooseImageToEdit)))
        menu.addItem(item("Edit Video…", #selector(chooseVideoToEdit)))
        menu.addItem(.separator())

        let hotkeyMenu = NSMenu()
        for (i, opt) in hotkeyOptions.enumerated() {
            let it = item(opt.title, #selector(chooseHotkey(_:)))
            it.tag = i
            hotkeyItems.append(it)
            hotkeyMenu.addItem(it)
        }
        let hotkeyRoot = NSMenuItem(title: "Screenshot Hotkey", action: nil, keyEquivalent: "")
        hotkeyRoot.submenu = hotkeyMenu
        menu.addItem(hotkeyRoot)

        dockItem = item("Show Icon in Dock", #selector(toggleDock))
        menu.addItem(dockItem)
        guidesItem = item("Smart Guides & Rulers", #selector(toggleGuides))
        menu.addItem(guidesItem)
        quickSaveItem = item("Save Without Asking", #selector(toggleQuickSave))
        menu.addItem(quickSaveItem)
        menu.addItem(item("Open Screenshots Folder", #selector(openFolder)))
        saveFolderItem = item("Save Folder…", #selector(chooseSaveFolder))
        menu.addItem(saveFolderItem)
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
        saveFolderItem.title = "Save Folder: \(Settings.saveDirectory.lastPathComponent)…"
        saveFolderItem.toolTip = "Screenshots and recordings are saved in \(Settings.saveDirectory.path). Click to change."
        guidesItem.state = Settings.smartGuides ? .on : .off
        dockItem.state = Settings.showInDock ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        recording.updateMenu()
    }

    // MARK: Video editor

    /// `fresh`: a recording that was just made, which the editor offers to discard.
    func openEditor(_ url: URL, fresh: Bool = false) {
        let editor = VideoEditor(url: url, fresh: fresh)
        editor.onClose = { [weak self] closed in
            self?.editors.removeAll { $0 === closed }
        }
        editors.append(editor)
        Task { @MainActor in await editor.show() }
    }

    @objc func chooseVideoToEdit() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.allowsMultipleSelection = false
        panel.directoryURL = Settings.saveDirectory
        panel.message = "Choose a video to trim and annotate"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openEditor(url)
    }

    /// Images and videos dropped on the Dock icon or opened with LocalShot.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let type = UTType(filenameExtension: url.pathExtension) else { continue }
            if type.conforms(to: .movie) {
                openEditor(url)
            } else if type.conforms(to: .image) {
                openImage(url)
            }
        }
    }

    @objc func chooseImageToEdit() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.directoryURL = Settings.saveDirectory
        panel.message = "Choose images to annotate"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { openImage(url) }
    }

    /// Opens an image file in the image editor, upright (photos carry an EXIF rotation).
    func openImage(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(w, h),
              ] as CFDictionary)
        else {
            alert("Couldn't open the image", "\(url.lastPathComponent) isn't an image LocalShot can read.")
            return
        }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        openLongEditor(image, scale: scale, source: url)
    }

    func hotKeyPressed(_ id: UInt32) {
        if longShot.isRunning {
            longShot.finish()        // any LocalShot hotkey finishes a running long screenshot
            return
        }
        switch id {
        case 1: startCapture()
        case 4: if session == nil, !capturing, !recording.isBusy { longShot.begin() }
        case 2: if session == nil, !capturing { recording.toggle() }
        case 3: recording.togglePause()
        default: break
        }
    }

    // MARK: Capture flow

    @objc private func captureFromMenu() {
        // Give the menu time to disappear so it isn't in the screenshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.startCapture()
        }
    }

    func startCapture() {
        guard session == nil, !capturing, !recording.isBusy || recording.isRecording else { return }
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
                if CGPreflightScreenCaptureAccess() {
                    alert("Couldn't take the screenshot", error.localizedDescription)
                } else {
                    showPermissionAlert()
                }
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
        case .long(let target):
            longShot.start(target)
        }
    }

    // MARK: Long screenshots

    @objc private func longFromMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.session == nil, !self.capturing, !self.recording.isBusy else { return }
            self.longShot.begin()
        }
    }

    func openLongEditor(_ image: CGImage, scale: CGFloat, source: URL? = nil) {
        let editor = LongShotEditor(image: image, scale: scale, source: source)
        editor.onClose = { [weak self] closed in
            self?.longEditors.removeAll { $0 === closed }
        }
        editor.onCopy = { [weak self] img in self?.copyToClipboard(img) }
        editor.onSave = { [weak self] img in
            // Edited files are suggested next to the original as "name (edited).png".
            let suggested = source.map {
                $0.deletingLastPathComponent()
                    .appendingPathComponent("\($0.deletingPathExtension().lastPathComponent) (edited).png")
            }
            self?.save(img, suggested: suggested)
        }
        editor.onOpen = { [weak self] in self?.chooseImageToEdit() }
        editor.onOpenFiles = { [weak self] urls in urls.forEach { self?.openImage($0) } }
        longEditors.append(editor)
        editor.show()
    }

    func copyToClipboard(_ image: CGImage) {
        let rep = NSBitmapImageRep(cgImage: image)
        let pb = NSPasteboard.general
        pb.declareTypes([.png, .tiff], owner: nil)
        if let png = rep.representation(using: .png, properties: [:]) { pb.setData(png, forType: .png) }
        if let tiff = rep.tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        NSSound(named: NSSound.Name("Pop"))?.play()
    }

    /// `url`, or "name 2.png", "name 3.png"… if it's taken.
    private static func unusedURL(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
        var n = 2
        while true {
            let next = dir.appendingPathComponent("\(stem) \(n).\(ext)")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            n += 1
        }
    }

    private static func fileName() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screenshot \(f.string(from: Date())).png"
    }

    func save(_ image: CGImage, suggested: URL? = nil) {
        let dir = suggested?.deletingLastPathComponent() ?? Settings.saveDirectory
        let name = suggested?.lastPathComponent ?? Self.fileName()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var url = Self.unusedURL(dir.appendingPathComponent(name))
        if !Settings.quickSave {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png, .jpeg]
            panel.directoryURL = dir
            panel.nameFieldStringValue = name
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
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
        hotKey.register(id: 1, hotkeyOptions[sender.tag])
    }

    @objc private func toggleDock() {
        Settings.showInDock.toggle()
        NSApp.setActivationPolicy(Settings.showInDock ? .regular : .accessory)
    }

    // Clicking the Dock icon takes a screenshot (or stops a running recording).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recording.isRecording {
            recording.stop()
        } else {
            captureFromMenu()
        }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(item("Take Screenshot", #selector(captureFromMenu)))
        let rec = NSMenuItem(title: recording.isRecording ? "Stop Recording" : "Record Screen",
                             action: #selector(RecordingController.toggle), keyEquivalent: "")
        rec.target = recording
        menu.addItem(rec)
        if recording.isRecording {
            let pause = NSMenuItem(title: recording.isPaused ? "Resume Recording" : "Pause Recording",
                                   action: #selector(RecordingController.togglePause), keyEquivalent: "")
            pause.target = recording
            menu.addItem(pause)
        }
        menu.addItem(item("Edit Image…", #selector(chooseImageToEdit)))
        menu.addItem(item("Edit Video…", #selector(chooseVideoToEdit)))
        menu.addItem(item("Open Screenshots Folder", #selector(openFolder)))
        return menu
    }

    /// App menu shown in the menu bar while LocalShot is the active app.
    /// The Edit menu also makes copy/paste work in the text tool.
    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(item("About LocalShot", #selector(showAbout)))
        appMenu.addItem(.separator())
        appMenu.addItem(item("Take Screenshot", #selector(captureFromMenu)))
        appMenu.addItem(item("Long Screenshot", #selector(longFromMenu)))
        let rec = NSMenuItem(title: "Record Screen / Stop Recording",
                             action: #selector(RecordingController.toggle), keyEquivalent: "")
        rec.target = recording
        appMenu.addItem(rec)
        appMenu.addItem(item("Edit Image…", #selector(chooseImageToEdit)))
        appMenu.addItem(item("Edit Video…", #selector(chooseVideoToEdit)))
        appMenu.addItem(item("Open Screenshots Folder", #selector(openFolder)))
        appMenu.addItem(item("Change Save Folder…", #selector(chooseSaveFolder)))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide LocalShot", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(item("Quit LocalShot", #selector(quit), key: "q"))
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu
        main.addItem(editItem)
        return main
    }

    @objc private func toggleGuides() {
        Settings.smartGuides.toggle()
    }

    @objc private func toggleQuickSave() {
        Settings.quickSave.toggle()
    }

    /// Where screenshots, recordings and long screenshots are saved.
    @objc private func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use This Folder"
        panel.message = "Choose where LocalShot saves screenshots and recordings"
        panel.directoryURL = Settings.saveDirectory
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Settings.saveDirectory = url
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
            .credits: NSAttributedString(string: "Lightshot-style screenshots that never leave your Machine"),
        ])
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    func showPermissionAlert() {
        let a = NSAlert()
        a.messageText = "LocalShot needs Screen Recording permission"
        a.informativeText = """
            Open System Settings → Privacy & Security → Screen & System Audio Recording, \
            turn on LocalShot, then quit and reopen LocalShot.

            If it already looks turned on, select LocalShot in that list, remove it with \
            the − button, and add it again. This happens after rebuilding the app.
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
        app.setActivationPolicy(Settings.showInDock ? .regular : .accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
