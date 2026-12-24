// LocalShot — screen recording to .mp4 (H.264 + AAC), entirely on-device.
//
// Flow: hotkey/menu → choose an area (or click for full screen) → optional
// 3-2-1 countdown → record (red outline + menu-bar timer) → click the stop
// button → MP4 saved to the screenshots folder and copied to the clipboard.

import AVFoundation
import Carbon.HIToolbox
import Cocoa
import ScreenCaptureKit

// MARK: - Settings

let recordHotkeyOptions: [HotkeyOption] = [
    HotkeyOption(title: "⌥⇧⌘2", keyCode: kVK_ANSI_2, modifiers: optionKey | shiftKey | cmdKey),
    HotkeyOption(title: "⇧⌘8", keyCode: kVK_ANSI_8, modifiers: shiftKey | cmdKey),
    HotkeyOption(title: "⌃⇧R", keyCode: kVK_ANSI_R, modifiers: controlKey | shiftKey),
    HotkeyOption(title: "⌥⌘R", keyCode: kVK_ANSI_R, modifiers: optionKey | cmdKey),
]

/// Pauses / resumes a running recording. Only registered while one is running,
/// so other apps get the keystroke the rest of the time.
let pauseHotkey = HotkeyOption(title: "⌥⇧⌘P", keyCode: kVK_ANSI_P, modifiers: optionKey | shiftKey | cmdKey)

/// Recording the microphone through ScreenCaptureKit needs macOS 15.
var microphoneSupported: Bool {
    if #available(macOS 15.0, *) { return true }
    return false
}

extension Settings {
    private static var ud: UserDefaults { .standard }

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        ud.object(forKey: key) == nil ? fallback : ud.bool(forKey: key)
    }

    static var recordHotkeyIndex: Int {
        get { min(max(0, ud.integer(forKey: "recordHotkeyIndex")), recordHotkeyOptions.count - 1) }
        set { ud.set(newValue, forKey: "recordHotkeyIndex") }
    }

    static var recordSystemAudio: Bool {
        get { flag("recordSystemAudio", true) }
        set { ud.set(newValue, forKey: "recordSystemAudio") }
    }

    static var recordMicrophone: Bool {
        get { flag("recordMicrophone", true) }
        set { ud.set(newValue, forKey: "recordMicrophone") }
    }

    static var recordCountdown: Bool {
        get { flag("recordCountdown", true) }
        set { ud.set(newValue, forKey: "recordCountdown") }
    }

    static var revealRecording: Bool {
        get { flag("revealRecording", true) }
        set { ud.set(newValue, forKey: "revealRecording") }
    }

    static var highlightClicks: Bool {
        get { flag("highlightClicks", true) }
        set { ud.set(newValue, forKey: "highlightClicks") }
    }

    static var showKeystrokes: Bool {
        get { flag("showKeystrokes", true) }
        set { ud.set(newValue, forKey: "showKeystrokes") }
    }

    /// Off by default: only shortcuts are shown, so typed text and passwords stay private.
    static var showAllTyping: Bool {
        get { flag("showAllTyping", false) }
        set { ud.set(newValue, forKey: "showAllTyping") }
    }

    static var recordFPS: Int {
        get { ud.integer(forKey: "recordFPS") == 60 ? 60 : 30 }
        set { ud.set(newValue, forKey: "recordFPS") }
    }
}

enum RecordingError: LocalizedError {
    case noDisplay, writerSetup, exportFailed

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "That display isn't available for recording."
        case .writerSetup: return "The video file couldn't be set up."
        case .exportFailed: return "The recording couldn't be converted to MP4."
        }
    }
}

typealias RecordTarget = (screen: NSScreen, rect: NSRect?)

func displayID(of screen: NSScreen) -> UInt32? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
}

/// The last area chosen for a recording or long screenshot, offered again next time
/// (like the macOS screen recorder). Full-screen choices forget it.
enum LastArea {
    private static func key(_ p: SelectionPurpose) -> String { p == .long ? "lastLongArea" : "lastRecordArea" }

    static func get(_ p: SelectionPurpose) -> (display: UInt32, rect: NSRect)? {
        guard let d = UserDefaults.standard.dictionary(forKey: key(p)),
              let display = d["display"] as? Int, let rect = d["rect"] as? String else { return nil }
        let r = NSRectFromString(rect)
        return r.width >= 20 && r.height >= 20 ? (UInt32(display), r) : nil
    }

    static func set(_ p: SelectionPurpose, _ target: RecordTarget) {
        guard let rect = target.rect, let id = displayID(of: target.screen) else {
            UserDefaults.standard.removeObject(forKey: key(p))
            return
        }
        UserDefaults.standard.set(["display": Int(id), "rect": NSStringFromRect(rect)], forKey: key(p))
    }
}

/// What an area is being chosen for: a screen recording or a long (scrolling) screenshot.
enum SelectionPurpose {
    case record, long
}

// MARK: - Area selection

@MainActor
final class RecordSelection {
    private var windows: [OverlayWindow] = []
    private var views: [RecordSelectView] = []
    private let completion: (RecordTarget?) -> Void
    private var ended = false

    private let purpose: SelectionPurpose

    init(purpose: SelectionPurpose = .record, completion: @escaping (RecordTarget?) -> Void) {
        self.completion = completion
        self.purpose = purpose
        for screen in NSScreen.screens {
            let w = OverlayWindow(contentRect: screen.frame, styleMask: .borderless,
                                  backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.isReleasedWhenClosed = false
            let v = RecordSelectView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                     screen: screen, purpose: purpose, session: self)
            w.contentView = v
            w.setFrame(screen.frame, display: false)
            windows.append(w)
            views.append(v)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let mouse = NSEvent.mouseLocation
        var i = windows.firstIndex { $0.frame.contains(mouse) } ?? 0
        // Start with the last area, on the screen it was on.
        if let last = LastArea.get(purpose),
           let j = views.indices.first(where: { displayID(of: NSScreen.screens[$0]) == last.display }),
           views[j].bounds.contains(last.rect) {
            views[j].preselect(last.rect)
            i = j
        }
        if windows.indices.contains(i) {
            windows[i].makeKeyAndOrderFront(nil)
            windows[i].makeFirstResponder(views[i])
        }
    }

    func selectionStarted(in view: RecordSelectView) {
        for v in views where v !== view { v.clearSelection() }
    }

    func end(_ result: RecordTarget?) {
        guard !ended else { return }
        ended = true
        if let result { LastArea.set(purpose, result) }
        windows.forEach { $0.orderOut(nil) }
        let done = completion
        DispatchQueue.main.async { done(result) }
    }
}

@MainActor
final class RecordSelectView: NSView {
    private let screen: NSScreen
    private let purpose: SelectionPurpose
    private var accent: NSColor { purpose == .long ? .systemBlue : .systemRed }
    private weak var session: RecordSelection?
    private enum Drag {
        case none
        case new(CGPoint)
        case move(NSRect, CGPoint)
        case resize(Int, NSRect, CGPoint)
    }

    private var selection: NSRect?
    private var drag: Drag = .none
    private var bar: ToolbarView!
    private var soundButton: NSButton!
    private var micButton: NSButton!

    init(frame: NSRect, screen: NSScreen, purpose: SelectionPurpose, session: RecordSelection) {
        self.screen = screen
        self.purpose = purpose
        self.session = session
        super.init(frame: frame)
        buildBar()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func clearSelection() {
        selection = nil
        bar.isHidden = true
        needsDisplay = true
    }

    /// Show `rect` as the current area, ready to record, move or resize.
    func preselect(_ rect: NSRect) {
        selection = rect.integral
        positionBar()
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSBezierPath(rect: bounds)
        if let s = selection, s.width > 0, s.height > 0 {
            dim.append(NSBezierPath(rect: s))
            dim.windingRule = .evenOdd
        }
        NSColor(white: 0, alpha: 0.35).setFill()
        dim.fill()

        guard let s = selection else {
            let text = purpose == .long
                ? "Drag over the part that scrolls   ·   Click for the full screen   ·   Esc to cancel"
                : "Drag to choose an area   ·   Click to record the full screen   ·   Esc to cancel"
            let size = pillSize(text)
            drawPill(text, at: CGPoint(x: (bounds.width - size.width) / 2, y: bounds.height * 0.08))
            return
        }
        // Nearly invisible fill so clicks inside the hole still reach this window.
        NSColor(white: 1, alpha: 0.01).setFill()
        NSBezierPath(rect: s).fill()

        let border = NSBezierPath(rect: s.insetBy(dx: -1, dy: -1))
        border.lineWidth = 2
        border.setLineDash([6, 4], count: 2, phase: 0)
        accent.setStroke()
        border.stroke()

        var showHandles = !bar.isHidden
        if case .resize = drag { showHandles = true }
        if showHandles { drawSelectionHandles(s) }

        let scale = screen.backingScaleFactor
        let label = "\(Int((s.width * scale).rounded())) × \(Int((s.height * scale).rounded()))"
        drawPill(label, at: CGPoint(x: s.minX, y: s.minY >= 26 ? s.minY - 26 : s.minY + 4))
    }

    private func attributes() -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
         .foregroundColor: NSColor.white]
    }

    private func pillSize(_ text: String) -> NSSize {
        let s = NSAttributedString(string: text, attributes: attributes()).size()
        return NSSize(width: s.width + 14, height: s.height + 6)
    }

    private func drawPill(_ text: String, at origin: CGPoint) {
        let str = NSAttributedString(string: text, attributes: attributes())
        let size = pillSize(text)
        let rect = NSRect(origin: origin, size: size)
        NSColor(white: 0, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        str.draw(at: CGPoint(x: rect.minX + 7, y: rect.minY + 3))
    }

    // MARK: Control bar

    private func makeButton(_ symbol: String, title: String? = nil, tip: String, action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        let b: NSButton
        if let title {
            b = NSButton(title: " " + title, image: img ?? NSImage(), target: self, action: action)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true          // keep the icon next to the word, centred together
        } else if let img {
            b = NSButton(image: img, target: self, action: action)
        } else {
            b = NSButton(title: tip, target: self, action: action)
        }
        b.isBordered = false
        b.toolTip = tip
        b.contentTintColor = .white
        b.wantsLayer = true
        b.layer?.cornerRadius = 6
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        if title == nil {
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true
        } else {
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
        }
        return b
    }

    private func buildBar() {
        let long = purpose == .long
        let record = long
            ? makeButton("arrow.down.doc", title: "Capture", tip: "Scroll and capture this area (Return)",
                         action: #selector(startTapped))
            : makeButton("record.circle", title: "Record", tip: "Start recording (Return)",
                         action: #selector(startTapped))
        record.layer?.backgroundColor = accent.cgColor
        let full = makeButton("display", tip: long ? "Capture the full screen" : "Record the full screen",
                              action: #selector(fullTapped))
        soundButton = makeButton("speaker.wave.2.fill", tip: "Record computer sound", action: #selector(toggleSound))
        micButton = makeButton("mic.fill", tip: "Record microphone", action: #selector(toggleMic))
        micButton.isHidden = !microphoneSupported || long
        soundButton.isHidden = long
        let close = makeButton("xmark", tip: "Cancel (Esc)", action: #selector(closeTapped))

        let stack = NSStackView(views: [record, full, soundButton, micButton, close])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let bar = ToolbarView()
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.material = .hudWindow
        bar.blendingMode = .behindWindow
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
        self.bar = bar
        refreshToggles()
    }

    private func refreshToggles() {
        let sound = Settings.recordSystemAudio
        soundButton.image = NSImage(systemSymbolName: sound ? "speaker.wave.2.fill" : "speaker.slash.fill",
                                    accessibilityDescription: "Computer sound")
        soundButton.toolTip = sound ? "Computer sound: on" : "Computer sound: off"
        soundButton.contentTintColor = sound ? .white : NSColor(white: 1, alpha: 0.45)
        let mic = Settings.recordMicrophone
        micButton.image = NSImage(systemSymbolName: mic ? "mic.fill" : "mic.slash.fill",
                                  accessibilityDescription: "Microphone")
        micButton.toolTip = mic ? "Microphone: on" : "Microphone: off"
        micButton.contentTintColor = mic ? .white : NSColor(white: 1, alpha: 0.45)
    }

    private func positionBar() {
        guard let s = selection else { return }
        let size = bar.frame.size
        let x = min(max(4, s.midX - size.width / 2), bounds.width - size.width - 4)
        let y: CGFloat
        if s.maxY + size.height + 12 <= bounds.height {
            y = s.maxY + 10
        } else if s.minY - size.height - 12 >= 0 {
            y = s.minY - size.height - 10
        } else {
            y = s.maxY - size.height - 10
        }
        bar.setFrameOrigin(CGPoint(x: x, y: y))
        bar.isHidden = false
    }

    @objc private func startTapped() { session?.end((screen, selection)) }
    @objc private func fullTapped() { session?.end((screen, nil)) }
    @objc private func closeTapped() { session?.end(nil) }

    @objc private func toggleSound() {
        Settings.recordSystemAudio.toggle()
        refreshToggles()
    }

    @objc private func toggleMic() {
        Settings.recordMicrophone.toggle()
        refreshToggles()
    }

    // MARK: Mouse & keyboard

    private func clampToBounds(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let s = selection, !bar.isHidden else { return }
        if let h = selectionHandle(at: p, of: s) {
            selectionHandleCursor(h).set()
        } else if s.contains(p) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKeyAndOrderFront(nil)
        let p = clampToBounds(convert(event.locationInWindow, from: nil))
        if let s = selection, !bar.isHidden {
            if let h = selectionHandle(at: p, of: s) {        // resize the area
                drag = .resize(h, s, p)
                bar.isHidden = true
                needsDisplay = true
                return
            }
            if s.contains(p) {                                 // move the area
                drag = .move(s, p)
                NSCursor.closedHand.set()
                return
            }
        }
        session?.selectionStarted(in: self)
        drag = .new(p)
        selection = NSRect(origin: p, size: .zero)
        bar.isHidden = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = clampToBounds(convert(event.locationInWindow, from: nil))
        switch drag {
        case .new(let a):
            selection = rectBetween(a, p)
        case .move(let origin, let start):
            var r = origin.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            r.origin.x = min(max(0, r.origin.x), bounds.width - r.width)
            r.origin.y = min(max(0, r.origin.y), bounds.height - r.height)
            selection = r.integral
            positionBar()
        case .resize(let h, let origin, let start):
            selection = resizedRect(origin, handle: h, dx: p.x - start.x, dy: p.y - start.y, within: bounds)
        case .none:
            break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        switch finished {
        case .new:
            guard let s = selection, s.width >= 20, s.height >= 20 else {
                // A click (or a tiny drag) records the whole screen.
                selection = nil
                session?.end((screen, nil))
                return
            }
            selection = s.integral
        case .resize(_, let origin, _):
            if let s = selection, s.width >= 20, s.height >= 20 {
                selection = s.integral
            } else {
                selection = origin
            }
        case .move, .none:
            break
        }
        positionBar()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        session?.end(nil)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape:
            session?.end(nil)
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space:
            session?.end((screen, selection))
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: - Click-through helper windows (outline + countdown)

@MainActor
func makeClickThroughWindow(frame: NSRect, view: NSView) -> NSWindow {
    let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.isOpaque = false
    w.backgroundColor = .clear
    w.hasShadow = false
    w.ignoresMouseEvents = true
    w.level = .screenSaver
    w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    w.isReleasedWhenClosed = false
    w.contentView = view
    w.setFrame(frame, display: true)
    w.orderFrontRegardless()
    return w
}

/// Solid red border around the recorded area, with a soft dark edge so it shows
/// on light and dark backgrounds. It is excluded from the video.
final class OutlineView: NSView {
    /// Orange and dashed while the recording is paused.
    var paused = false { didSet { needsDisplay = true } }
    var color = NSColor.systemRed

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let shadow = NSBezierPath(rect: r)
        shadow.lineWidth = 6
        NSColor(white: 0, alpha: 0.35).setStroke()
        shadow.stroke()
        let line = NSBezierPath(rect: r)
        line.lineWidth = 3
        if paused { line.setLineDash([10, 6], count: 2, phase: 0) }
        (paused ? NSColor.systemOrange : color).setStroke()
        line.stroke()
    }
}

/// Expanding, fading ring drawn where the mouse was clicked.
final class ClickRippleView: NSView {
    init(frame: NSRect, color: NSColor) {
        super.init(frame: frame)
        wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 4, dy: 4), transform: nil)
        ring.fillColor = color.withAlphaComponent(0.35).cgColor
        ring.strokeColor = color.cgColor
        ring.lineWidth = 3
        layer?.addSublayer(ring)

        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.35
        grow.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.55
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        ring.add(group, forKey: "ripple")
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

/// The on-screen keystroke pill, e.g. "⌘ Z".
final class KeystrokeView: NSView {
    var text = "" { didSet { needsDisplay = true } }

    private static let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 26, weight: .semibold),
        .foregroundColor: NSColor.white,
    ]

    static func size(for text: String) -> NSSize {
        let s = NSAttributedString(string: text, attributes: attrs).size()
        return NSSize(width: ceil(s.width) + 36, height: ceil(s.height) + 20)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.75).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let str = NSAttributedString(string: text, attributes: Self.attrs)
        let size = str.size()
        str.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

struct KeyToken {
    var text: String
    var isTyping: Bool
}

/// Turns a key press into a label like "⇧⌘ Z". Plain typing is returned only
/// when `includeTyping` is on; otherwise only shortcuts and navigation keys.
func keyToken(for event: NSEvent, includeTyping: Bool) -> KeyToken? {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    var mods = ""
    if flags.contains(.control) { mods += "⌃" }
    if flags.contains(.option) { mods += "⌥" }
    if flags.contains(.shift) { mods += "⇧" }
    if flags.contains(.command) { mods += "⌘" }
    // ⌘, ⌃ and ⌥ combinations are shortcuts (⇧ alone is just typing capitals).
    let isShortcut = flags.contains(.command) || flags.contains(.control) || flags.contains(.option)
    let prefix = mods.isEmpty ? "" : mods + " "

    let special: [Int: String] = [
        kVK_Return: "↩ Return", kVK_ANSI_KeypadEnter: "⌤ Enter", kVK_Tab: "⇥ Tab", kVK_Escape: "⎋ Esc",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]
    // Keys that reveal the rhythm of typing: shown alone only when all typing is shown.
    let typingKeys: [Int: String] = [kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦"]

    let code = Int(event.keyCode)
    if let name = special[code] {
        return KeyToken(text: prefix + name, isTyping: false)
    }
    if let name = typingKeys[code] {
        if isShortcut || flags.contains(.option) { return KeyToken(text: prefix + name, isTyping: false) }
        return includeTyping ? KeyToken(text: name == "Space" ? " " : name, isTyping: name == "Space") : nil
    }
    let base = (event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? "").uppercased()
    guard !base.isEmpty, base.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
        return nil
    }
    if isShortcut {
        return KeyToken(text: prefix + base, isTyping: false)
    }
    guard includeTyping, let typed = event.characters, !typed.isEmpty else { return nil }
    return KeyToken(text: typed, isTyping: true)
}

/// LocalShot's own hotkeys are never shown in the keystroke pill.
@MainActor
func isLocalShotHotkey(_ event: NSEvent) -> Bool {
    let f = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    var m = 0
    if f.contains(.command) { m |= cmdKey }
    if f.contains(.shift) { m |= shiftKey }
    if f.contains(.option) { m |= optionKey }
    if f.contains(.control) { m |= controlKey }
    let ours = [hotkeyOptions[Settings.hotkeyIndex], recordHotkeyOptions[Settings.recordHotkeyIndex],
                pauseHotkey, longHotkey]
    return ours.contains { $0.keyCode == Int(event.keyCode) && $0.modifiers == m }
}

/// Watches key presses system-wide with a listen-only event tap. Unlike a global
/// NSEvent monitor it also sees shortcuts another app or macOS takes for itself
/// (window managers, ⌃ arrows, app hotkeys), so the pill shows them too.
@MainActor
final class KeyTap {
    fileprivate var tap: CFMachPort?
    private var source: CFRunLoopSource?
    fileprivate let handler: (NSEvent) -> Void

    init?(handler: @escaping (NSEvent) -> Void) {
        self.handler = handler
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: keyTapCallback, userInfo: me)
        else { return nil }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }
}

private func keyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    // The tap's run loop source is on the main run loop.
    MainActor.assumeIsolated {
        let me = Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) }
        } else if type == .keyDown, let ns = NSEvent(cgEvent: event) {
            me.handler(ns)
        }
    }
    return Unmanaged.passUnretained(event)
}

final class CountdownView: NSView {
    var number = 3 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.65).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 28, yRadius: 28).fill()
        let str = NSAttributedString(string: "\(number)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 84, weight: .bold),
            .foregroundColor: NSColor.white,
        ])
        let size = str.size()
        str.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

// MARK: - MP4 writer (runs on the capture queue)

final class RecordingWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    private var started = false
    private var lastVideo: CMSampleBuffer?
    private var lastVideoPTS: CMTime?
    private var lastAudioEnd: [ObjectIdentifier: CMTime] = [:]
    // Pausing: samples are dropped while paused, and everything after a pause is
    // shifted back by the paused time so the video has no gap.
    private var paused = false
    private var pauseStart: CMTime?
    private var offset = CMTime.zero
    var onStreamError: ((Error) -> Void)?

    init(url: URL, width: Int, height: Int, fps: Int, systemAudio: Bool, microphone: Bool) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let bitrate = min(50_000_000, max(4_000_000, width * height * fps / 10))
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw RecordingError.writerSetup }
        writer.add(video)
        videoInput = video

        func makeAudioInput() -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }
        var sys: AVAssetWriterInput?
        if systemAudio {
            let input = makeAudioInput()
            if writer.canAdd(input) { writer.add(input); sys = input }
        }
        var mic: AVAssetWriterInput?
        if microphone {
            let input = makeAudioInput()
            if writer.canAdd(input) { writer.add(input); mic = input }
        }
        systemInput = sys
        micInput = mic
        super.init()
    }

    /// Call on the capture queue.
    func setPaused(_ pause: Bool) {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if pause, !paused {
            paused = true
            pauseStart = now
        } else if !pause, paused, let start = pauseStart {
            offset = offset + (now - start)
            paused = false
            pauseStart = nil
        }
    }

    /// The buffer re-timed by the total paused duration.
    private func shifted(_ buffer: CMSampleBuffer) -> CMSampleBuffer? {
        guard offset > .zero else { return buffer }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return nil }
        var timings = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        for i in timings.indices {
            timings[i].presentationTimeStamp = timings[i].presentationTimeStamp - offset
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = timings[i].decodeTimeStamp - offset
            }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: buffer, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timings, sampleBufferOut: &out)
        return out
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer rawBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard rawBuffer.isValid, writer.status != .failed, !paused else { return }

        if type == .screen {
            // Skip idle/blank frames: only complete frames carry new pixels.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(rawBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: raw), status == .complete,
                  let sampleBuffer = shifted(rawBuffer)
            else { return }
            let pts = sampleBuffer.presentationTimeStamp
            if let last = lastVideoPTS, pts <= last { return }

            if !started {
                guard writer.startWriting() else { return }
                writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
                started = true
            }
            if videoInput.isReadyForMoreMediaData, videoInput.append(sampleBuffer) {
                lastVideo = sampleBuffer
                lastVideoPTS = pts
            }
        } else if type == .audio {
            append(rawBuffer, to: systemInput)
        } else if #available(macOS 15.0, *), type == .microphone {
            append(rawBuffer, to: micInput)
        }
    }

    private func append(_ raw: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard started, let input, input.isReadyForMoreMediaData, let buffer = shifted(raw) else { return }
        let key = ObjectIdentifier(input)
        let pts = buffer.presentationTimeStamp
        if let end = lastAudioEnd[key], pts < end { return }   // never overlap after a pause
        if input.append(buffer) {
            lastAudioEnd[key] = pts + buffer.duration
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }

    /// Call on the capture queue. Completes with true when a playable file was written.
    func finish(_ completion: @escaping (Bool) -> Void) {
        guard started, writer.status == .writing else {
            if writer.status == .writing || writer.status == .unknown { writer.cancelWriting() }
            completion(false)
            return
        }
        // Repeat the last frame at "now" so a still screen doesn't cut the video short.
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let end = (paused ? (pauseStart ?? now) : now) - offset
        if let last = lastVideo, end > last.presentationTimeStamp, videoInput.isReadyForMoreMediaData {
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: end,
                                            decodeTimeStamp: .invalid)
            var copy: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: last,
                                                  sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                  sampleBufferOut: &copy)
            if let copy { videoInput.append(copy) }
        }
        lastVideo = nil
        videoInput.markAsFinished()
        systemInput?.markAsFinished()
        micInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        writer.finishWriting { [writer] in
            completion(writer.status == .completed)
        }
    }
}

/// Moves the finished recording into the screenshots folder. When both computer
/// sound and microphone were recorded, mixes them into one audio track so every
/// player (browsers, Slack, phones) plays both.
func finalizeRecording(_ tmp: URL) async throws -> URL {
    let dir = Settings.saveDirectory
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let base = "Recording \(f.string(from: Date()))"
    var out = dir.appendingPathComponent("\(base).mp4")
    var n = 2
    while FileManager.default.fileExists(atPath: out.path) {
        out = dir.appendingPathComponent("\(base) (\(n)).mp4")
        n += 1
    }

    let asset = AVURLAsset(url: tmp)
    let audioTracks = try await asset.loadTracks(withMediaType: .audio)
    if audioTracks.count > 1 {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw RecordingError.exportFailed
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { AVMutableAudioMixInputParameters(track: $0) }
        export.audioMix = mix
        export.outputURL = out
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        guard export.status == .completed else { throw export.error ?? RecordingError.exportFailed }
        try? FileManager.default.removeItem(at: tmp)
    } else {
        try FileManager.default.moveItem(at: tmp, to: out)
    }
    return out
}

// MARK: - Controller (menus, state, start/stop)

@MainActor
final class RecordingController: NSObject {
    weak var statusItem: NSStatusItem?
    var statusMenu: NSMenu?
    var showAlert: (String, String) -> Void = { _, _ in }
    var showPermissionAlert: () -> Void = {}
    var onHotkeyChange: (HotkeyOption) -> Void = { _ in }
    /// Called with true when a recording goes live and false when it stops.
    var onRecordingChange: (Bool) -> Void = { _ in }
    var openEditor: (URL) -> Void = { _ in }

    private(set) var isRecording = false {
        didSet { if isRecording != oldValue { onRecordingChange(isRecording) } }
    }
    private(set) var isPaused = false
    private var pausedTotal: TimeInterval = 0
    private var pauseBegan: Date?
    private var pauseItem: NSStatusItem?
    private var isPreparing = false
    private var isSaving = false
    private var selection: RecordSelection?
    var isBusy: Bool { isRecording || isPreparing || isSaving || selection != nil }

    private var stream: SCStream?
    private var writer: RecordingWriter?
    private let queue = DispatchQueue(label: "app.localshot.recording", qos: .userInitiated)
    private var outline: NSWindow?
    private var startDate = Date()
    private var tickTask: Task<Void, Never>?
    private var monitors: [Any] = []
    private var keyTap: KeyTap?
    private var recordArea = NSRect.zero
    private var keyWindow: NSWindow?
    private var keyView: KeystrokeView?
    private var keyTokens: [KeyToken] = []
    private var keyGeneration = 0
    private static var askedForAccessibility = false

    private var recordItem: NSMenuItem!
    private var soundItem: NSMenuItem!
    private var micItem: NSMenuItem!
    private var countdownItem: NSMenuItem!
    private var revealItem: NSMenuItem!
    private var clicksItem: NSMenuItem!
    private var keysItem: NSMenuItem!
    private var typingItem: NSMenuItem!
    private var editorItem: NSMenuItem!
    private var fpsItems: [NSMenuItem] = []
    private var hotkeyItems: [NSMenuItem] = []

    // MARK: Menus

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        return it
    }

    /// "Record Screen" plus a "Recording Options" submenu for the status menu.
    func makeMenuItems() -> [NSMenuItem] {
        recordItem = item("Record Screen", #selector(toggle))

        let options = NSMenu()
        soundItem = item("Record Computer Sound", #selector(toggleSound))
        micItem = item(microphoneSupported ? "Record Microphone" : "Record Microphone (macOS 15+)",
                       #selector(toggleMic))
        micItem.isEnabled = microphoneSupported
        countdownItem = item("3-2-1 Countdown", #selector(toggleCountdown))
        revealItem = item("Show in Finder When Done", #selector(toggleReveal))
        options.autoenablesItems = false
        clicksItem = item("Highlight Clicks", #selector(toggleClicks))
        keysItem = item("Show Keystrokes", #selector(toggleKeys))
        typingItem = item("Show All Typing (not just shortcuts)", #selector(toggleTyping))
        editorItem = item("Open Editor After Recording", #selector(toggleEditor))
        for it in [soundItem!, micItem!, clicksItem!, keysItem!, typingItem!, countdownItem!, editorItem!, revealItem!] {
            options.addItem(it)
        }
        options.addItem(.separator())

        let fpsMenu = NSMenu()
        for fps in [30, 60] {
            let it = item("\(fps) fps", #selector(chooseFPS(_:)))
            it.tag = fps
            fpsItems.append(it)
            fpsMenu.addItem(it)
        }
        let fpsRoot = NSMenuItem(title: "Frame Rate", action: nil, keyEquivalent: "")
        fpsRoot.submenu = fpsMenu
        options.addItem(fpsRoot)

        let hotkeyMenu = NSMenu()
        for (i, opt) in recordHotkeyOptions.enumerated() {
            let it = item(opt.title, #selector(chooseHotkey(_:)))
            it.tag = i
            hotkeyItems.append(it)
            hotkeyMenu.addItem(it)
        }
        let hotkeyRoot = NSMenuItem(title: "Recording Hotkey", action: nil, keyEquivalent: "")
        hotkeyRoot.submenu = hotkeyMenu
        options.addItem(hotkeyRoot)

        let optionsRoot = NSMenuItem(title: "Recording Options", action: nil, keyEquivalent: "")
        optionsRoot.submenu = options
        return [recordItem, optionsRoot]
    }

    func updateMenu() {
        let hk = recordHotkeyOptions[Settings.recordHotkeyIndex].title
        recordItem?.title = isRecording ? "Stop Recording" : "Record Screen    \(hk)"
        soundItem?.state = Settings.recordSystemAudio ? .on : .off
        micItem?.state = Settings.recordMicrophone && microphoneSupported ? .on : .off
        countdownItem?.state = Settings.recordCountdown ? .on : .off
        revealItem?.state = Settings.revealRecording ? .on : .off
        clicksItem?.state = Settings.highlightClicks ? .on : .off
        keysItem?.state = Settings.showKeystrokes ? .on : .off
        typingItem?.state = Settings.showAllTyping ? .on : .off
        typingItem?.isEnabled = Settings.showKeystrokes
        editorItem?.state = Settings.openEditorAfterRecording ? .on : .off
        for it in fpsItems { it.state = it.tag == Settings.recordFPS ? .on : .off }
        for it in hotkeyItems { it.state = it.tag == Settings.recordHotkeyIndex ? .on : .off }
    }

    @objc private func toggleSound() { Settings.recordSystemAudio.toggle() }
    @objc private func toggleMic() { Settings.recordMicrophone.toggle() }
    @objc private func toggleCountdown() { Settings.recordCountdown.toggle() }
    @objc private func toggleReveal() { Settings.revealRecording.toggle() }
    @objc private func toggleClicks() { Settings.highlightClicks.toggle() }
    @objc private func toggleKeys() { Settings.showKeystrokes.toggle() }
    @objc private func toggleTyping() { Settings.showAllTyping.toggle() }
    @objc private func toggleEditor() { Settings.openEditorAfterRecording.toggle() }
    @objc private func chooseFPS(_ sender: NSMenuItem) { Settings.recordFPS = sender.tag }

    @objc private func chooseHotkey(_ sender: NSMenuItem) {
        Settings.recordHotkeyIndex = sender.tag
        onHotkeyChange(recordHotkeyOptions[sender.tag])
    }

    // MARK: Start / stop

    /// Hotkey, menu and Dock entry point: starts a new recording or stops the current one.
    @objc func toggle() {
        if isRecording {
            stop()
            return
        }
        guard !isPreparing, !isSaving, selection == nil else { return }
        // Let any open menu close first so it isn't in the way.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.beginSelection()
        }
    }

    private func beginSelection() {
        guard !isBusy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            showPermissionAlert()
            return
        }
        guard keystrokePermissionReady() else { return }
        selection = RecordSelection { [weak self] target in
            guard let self else { return }
            self.selection = nil
            guard let target else { return }
            Task { @MainActor in await self.prepareAndStart(target) }
        }
    }

    /// Set when you chose to record without keystrokes for the rest of this launch.
    private static var skipKeystrokeCheck = false

    /// Showing keystrokes needs Accessibility. Without it macOS silently hides key presses
    /// from LocalShot, so say so before recording instead of producing a video without keys.
    /// Returns false when you went to fix the permission first.
    private func keystrokePermissionReady() -> Bool {
        guard Settings.showKeystrokes, !AXIsProcessTrusted(), !Self.skipKeystrokeCheck else { return true }
        let alert = NSAlert()
        alert.messageText = "Allow LocalShot to see keystrokes"
        alert.informativeText = """
            Showing keystrokes in the recording needs the Accessibility permission.

            Open System Settings → Privacy & Security → Accessibility and turn LocalShot on. \
            If LocalShot is already on (for example after an update), select it, remove it with −, \
            and add it again with +: macOS keeps the old version's permission, which no longer applies.
            """
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Record Without Keystrokes")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return false
        case .alertSecondButtonReturn:
            Self.skipKeystrokeCheck = true
            return true
        default:
            return false
        }
    }

    private func prepareAndStart(_ target: RecordTarget) async {
        isPreparing = true
        var useMic = Settings.recordMicrophone && microphoneSupported
        if useMic {
            useMic = await AVCaptureDevice.requestAccess(for: .audio)
        }
        // The border is up during the countdown, so you can see what will be recorded.
        showOutline(for: target)
        if Settings.recordCountdown {
            await runCountdown(on: target)
        }
        do {
            try await start(target, microphone: useMic)
        } catch {
            outline?.orderOut(nil)
            outline = nil
            hideControlBar()
            showAlert("Couldn't start recording", error.localizedDescription)
        }
        isPreparing = false
    }

    private func globalRect(_ t: RecordTarget) -> NSRect {
        let sf = t.screen.frame
        guard let r = t.rect else { return sf }
        return NSRect(x: sf.minX + r.minX, y: sf.maxY - r.maxY, width: r.width, height: r.height)
    }

    @discardableResult
    private func showOutline(for target: RecordTarget) -> NSWindow {
        recordArea = globalRect(target)
        if let outline { return outline }
        let borderFrame = recordArea.insetBy(dx: -6, dy: -6).intersection(target.screen.frame)
        let border = makeClickThroughWindow(frame: borderFrame, view: OutlineView())
        border.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        outline = border
        return border
    }

    // MARK: On-screen control bar (not recorded)

    private var controlBar: NSPanel?
    private var barTime: NSTextField?
    private var barPause: NSButton?

    private func showControlBar(for target: RecordTarget) {
        let screen = target.screen
        let area = recordArea
        let size = NSSize(width: 186, height: 40)
        let visible = screen.visibleFrame
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 14)
        if origin.y < visible.minY { origin.y = area.maxY + 14 }
        if origin.y + size.height > visible.maxY { origin.y = max(visible.minY + 16, area.minY + 16) }
        origin.x = min(max(screen.frame.minX + 4, origin.x), screen.frame.maxX - size.width - 4)

        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.appearance = NSAppearance(named: .darkAqua)
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 11
        fx.layer?.masksToBounds = true

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
        let time = NSTextField(labelWithString: "0:00")
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        time.textColor = .white
        time.setContentHuggingPriority(.defaultLow, for: .horizontal)
        func barButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                             target: self, action: action)
            b.isBordered = false
            b.contentTintColor = .white
            b.toolTip = tip
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 30).isActive = true
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return b
        }
        let pause = barButton("pause.fill", "Pause (\(pauseHotkey.title))", #selector(togglePause))
        let stop = barButton("stop.fill", "Stop and save", #selector(stopTapped))
        stop.contentTintColor = .systemRed
        let stack = NSStackView(views: [dot, time, pause, stop])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 8)
        stack.frame = fx.bounds
        stack.autoresizingMask = [.width, .height]
        fx.addSubview(stack)
        panel.contentView = fx
        panel.orderFrontRegardless()
        controlBar = panel
        barTime = time
        barPause = pause
    }

    private func hideControlBar() {
        controlBar?.orderOut(nil)
        controlBar = nil
        barTime = nil
        barPause = nil
    }

    private func runCountdown(on target: RecordTarget) async {
        let area = globalRect(target)
        let side: CGFloat = 150
        let frame = NSRect(x: area.midX - side / 2, y: area.midY - side / 2, width: side, height: side)
        let view = CountdownView(frame: NSRect(origin: .zero, size: frame.size))
        let w = makeClickThroughWindow(frame: frame, view: view)
        for n in [3, 2, 1] {
            view.number = n
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        w.orderOut(nil)
    }

    private func start(_ target: RecordTarget, microphone: Bool) async throws {
        // The border and control bar are shown first so they can be left out of the video
        // by their window IDs.
        let border = showOutline(for: target)
        showControlBar(for: target)

        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let borderID = CGWindowID(border.windowNumber)
        let barID = controlBar.map { CGWindowID($0.windowNumber) }
        if !content.windows.contains(where: { $0.windowID == borderID }) {
            // A brand-new window can take a moment to be listed.
            try? await Task.sleep(nanoseconds: 200_000_000)
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = target.screen.deviceDescription[key] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value })
        else { throw RecordingError.noDisplay }

        // Capture everything on the display, including LocalShot's click rings and
        // keystroke pill, but not the red border.
        let hidden = content.windows.filter { $0.windowID == borderID || $0.windowID == barID }
        let filter = SCContentFilter(display: display, excludingWindows: hidden)

        // Output size in pixels: even numbers (H.264 needs them), at most 4K.
        let scale = target.screen.backingScaleFactor
        let area = target.rect ?? NSRect(origin: .zero, size: target.screen.frame.size)
        var w = Double(area.width * scale), h = Double(area.height * scale)
        let fit = min(1, 3840 / max(w, h), 2160 / max(1, min(w, h)))
        w = max(2, (w * fit / 2).rounded() * 2)
        h = max(2, (h * fit / 2).rounded() * 2)

        let fps = Settings.recordFPS
        let systemAudio = Settings.recordSystemAudio

        let config = SCStreamConfiguration()
        if target.rect != nil { config.sourceRect = area }
        config.width = Int(w)
        config.height = Int(h)
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.queueDepth = 6
        config.showsCursor = true
        config.colorSpaceName = CGColorSpace.sRGB
        config.capturesAudio = systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        if #available(macOS 15.0, *) {
            config.captureMicrophone = microphone
        }

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalShot-\(UUID().uuidString).mp4")
        let writer = try RecordingWriter(url: tmp, width: Int(w), height: Int(h), fps: fps,
                                         systemAudio: systemAudio, microphone: microphone)
        writer.onStreamError = { [weak self] _ in
            Task { @MainActor in self?.stop() }
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: writer)
        try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: queue)
        if systemAudio {
            try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: queue)
        }
        if microphone {
            if #available(macOS 15.0, *) {
                try stream.addStreamOutput(writer, type: .microphone, sampleHandlerQueue: queue)
            }
        }
        try await stream.startCapture()

        self.stream = stream
        self.writer = writer
        isRecording = true
        isPaused = false
        pausedTotal = 0
        pauseBegan = nil
        startDate = Date()
        startOverlays()
        showRecordingStatus()
    }

    // MARK: Click & keystroke overlays (these are recorded)

    private func startOverlays() {
        if Settings.highlightClicks,
           let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
               let right = event.type == .rightMouseDown
               let point = NSEvent.mouseLocation
               MainActor.assumeIsolated { self?.showClick(at: point, right: right) }
           }) {
            monitors.append(m)
        }

        if Settings.showKeystrokes {
            // Seeing keys pressed in other apps needs Accessibility permission. Ask once per launch.
            if !AXIsProcessTrusted(), !Self.askedForAccessibility {
                Self.askedForAccessibility = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            let typing = Settings.showAllTyping
            let handle: @MainActor (NSEvent) -> Void = { [weak self] event in
                guard !event.isARepeat, !isLocalShotHotkey(event),
                      let token = keyToken(for: event, includeTyping: typing) else { return }
                self?.showKey(token)
            }
            if let tap = KeyTap(handler: handle) {
                keyTap = tap
            } else if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { event in
                MainActor.assumeIsolated { handle(event) }
            }) {
                monitors.append(m)      // no event tap allowed: fall back to a global monitor
            }
        }
    }

    private func stopOverlays() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        keyTap?.stop()
        keyTap = nil
        keyWindow?.orderOut(nil)
        keyWindow = nil
        keyView = nil
        keyTokens.removeAll()
    }

    private func showClick(at point: CGPoint, right: Bool) {
        guard isRecording, !isPaused else { return }
        let side: CGFloat = 54
        let frame = NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
        let view = ClickRippleView(frame: NSRect(origin: .zero, size: frame.size),
                                   color: right ? .systemBlue : .systemYellow)
        let w = makeClickThroughWindow(frame: frame, view: view)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            w.orderOut(nil)
        }
    }

    private func showKey(_ token: KeyToken) {
        guard isRecording, !isPaused else { return }
        if token.isTyping, let last = keyTokens.last, last.isTyping {
            keyTokens[keyTokens.count - 1].text += token.text
        } else {
            keyTokens.append(token)
        }
        if keyTokens.count > 4 { keyTokens.removeFirst(keyTokens.count - 4) }
        if let last = keyTokens.last, last.isTyping, last.text.count > 40 {
            keyTokens[keyTokens.count - 1].text = "…" + String(last.text.suffix(39))
        }

        let text = keyTokens.map(\.text).joined(separator: "    ")
        let size = KeystrokeView.size(for: text)
        // Bottom centre of the recorded area, clear of the Dock; always inside the area.
        let y = max(recordArea.minY + 8, min(recordArea.minY + 70, recordArea.maxY - size.height - 8))
        let frame = NSRect(x: recordArea.midX - size.width / 2, y: y, width: size.width, height: size.height)
        if let w = keyWindow, let v = keyView {
            v.text = text
            w.setFrame(frame, display: true)
        } else {
            let v = KeystrokeView(frame: NSRect(origin: .zero, size: frame.size))
            v.text = text
            keyView = v
            let w = makeClickThroughWindow(frame: frame, view: v)
            w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)   // above everything
            keyWindow = w
        }

        keyGeneration += 1
        let generation = keyGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            guard let self, self.keyGeneration == generation else { return }
            self.keyWindow?.orderOut(nil)
            self.keyWindow = nil
            self.keyView = nil
            self.keyTokens.removeAll()
        }
    }

    @objc private func stopTapped() { stop() }

    // MARK: Pause / resume

    @objc func togglePause() {
        guard isRecording, let writer else { return }
        isPaused.toggle()
        let pause = isPaused
        queue.async { writer.setPaused(pause) }
        if pause {
            pauseBegan = Date()
        } else if let began = pauseBegan {
            pausedTotal += Date().timeIntervalSince(began)
            pauseBegan = nil
        }
        (outline?.contentView as? OutlineView)?.paused = pause
        updatePauseItem()
        updateTimerTitle()
    }

    private var elapsed: TimeInterval {
        let pausedNow = pauseBegan.map { Date().timeIntervalSince($0) } ?? 0
        return max(0, Date().timeIntervalSince(startDate) - pausedTotal - pausedNow)
    }

    private func updateTimerTitle() {
        guard isRecording, let button = statusItem?.button else { return }
        let s = Int(elapsed)
        button.title = String(format: " %d:%02d", s / 60, s % 60)
        button.contentTintColor = isPaused ? .systemOrange : .systemRed
        barTime?.stringValue = String(format: "%d:%02d", s / 60, s % 60) + (isPaused ? "  Paused" : "")
        barTime?.textColor = isPaused ? .systemOrange : .white
    }

    private func updatePauseItem() {
        barPause?.image = NSImage(systemSymbolName: isPaused ? "play.fill" : "pause.fill",
                                  accessibilityDescription: isPaused ? "Resume" : "Pause")
        barPause?.toolTip = isPaused ? "Resume (\(pauseHotkey.title))" : "Pause (\(pauseHotkey.title))"
        guard let button = pauseItem?.button else { return }
        let symbol = isPaused ? "play.circle.fill" : "pause.circle.fill"
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: isPaused ? "Resume" : "Pause")
        img?.isTemplate = true
        button.image = img
        button.contentTintColor = isPaused ? .systemOrange : nil
        button.toolTip = isPaused ? "Resume recording (⌥⇧⌘P)" : "Pause recording (⌥⇧⌘P)"
    }

    func stop() {
        guard isRecording, let stream, let writer else { return }
        isRecording = false
        isSaving = true
        isPaused = false
        pausedTotal = 0
        pauseBegan = nil
        if let pauseItem { NSStatusBar.system.removeStatusItem(pauseItem) }
        pauseItem = nil
        self.stream = nil
        self.writer = nil
        outline?.orderOut(nil)
        outline = nil
        hideControlBar()
        stopOverlays()
        tickTask?.cancel()
        tickTask = nil
        if let button = statusItem?.button {
            button.title = " Saving…"
            button.action = nil
        }

        let queue = self.queue
        Task { @MainActor in
            try? await stream.stopCapture()
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                queue.async {
                    writer.finish { c.resume(returning: $0) }
                }
            }
            var saved: URL?
            var failure: Error?
            if ok {
                do { saved = try await finalizeRecording(writer.url) } catch { failure = error }
            }
            self.isSaving = false
            self.restoreStatus()
            if let saved {
                self.deliver(saved)
            } else {
                try? FileManager.default.removeItem(at: writer.url)
                self.showAlert("Couldn't save the recording",
                               failure?.localizedDescription ?? "Nothing was recorded. Try recording for a little longer.")
            }
        }
    }

    private func deliver(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])   // paste the .mp4 straight into Finder, Slack, Mail…
        NSSound(named: NSSound.Name("Glass"))?.play()
        if Settings.openEditorAfterRecording {
            openEditor(url)
        } else if Settings.revealRecording {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    // MARK: Menu-bar recording indicator

    private func showRecordingStatus() {
        guard let item = statusItem, let button = item.button else { return }
        item.menu = nil
        item.length = NSStatusItem.variableLength
        let img = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Stop recording")
        img?.isTemplate = true
        button.image = img
        button.imagePosition = .imageLeading
        button.contentTintColor = .systemRed
        button.title = " 0:00"
        button.toolTip = "Click to stop recording"
        button.target = self
        button.action = #selector(stopTapped)

        let pause = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        pause.button?.target = self
        pause.button?.action = #selector(togglePause)
        pauseItem = pause
        updatePauseItem()

        tickTask = Task { @MainActor [weak self] in
            while let self, self.isRecording, !Task.isCancelled {
                self.updateTimerTitle()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func restoreStatus() {
        guard let item = statusItem, let button = item.button else { return }
        button.title = ""
        button.contentTintColor = nil
        button.toolTip = nil
        button.target = nil
        button.action = nil
        let img = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "LocalShot")
        img?.isTemplate = true
        button.image = img
        item.length = NSStatusItem.squareLength
        item.menu = statusMenu
    }
}
