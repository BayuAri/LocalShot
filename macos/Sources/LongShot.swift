// LocalShot — long (scrolling) screenshots.
//
// After an area is chosen, LocalShot puts the mouse in the middle of it and scrolls,
// capturing the area after each step and stitching the frames into one tall image.
// It stops at the end of the page, at the height limit, or on Done / Esc. Moving the
// mouse, scrolling or typing hands scrolling over to you: LocalShot keeps capturing
// while you scroll at your own pace. Without the Accessibility permission (needed to
// scroll for you) it starts that way.
//
// The result opens in a window where it can be annotated, then copied or saved. The same
// window edits any image file (Edit Image…, or dropped on the Dock icon or the window).

import Cocoa
import Carbon.HIToolbox
import CoreImage
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Long screenshot hotkey.
let longHotkey = HotkeyOption(title: "⌥⇧⌘L", keyCode: kVK_ANSI_L, modifiers: optionKey | shiftKey | cmdKey)

// MARK: - Stitching

struct StitchFrame {
    let w: Int
    let h: Int
    var rgba: [UInt8]
}

enum StitchStep: Equatable {
    /// Same as the last frame: nothing scrolled.
    case same
    /// This many new rows were added.
    case added(Int)
    /// It changed but doesn't line up with the last frame (scrolled too far or back up).
    case noMatch
}

/// Puts frames of a scrolling area together. Each row of a frame gets a small colour
/// signature; the scroll distance is the shift that lines up the new frame's rows with
/// the last one's, ignoring rows that stayed put (sticky headers and footers). A sticky
/// footer ends up once, at the bottom; a sticky header once, at the top.
final class Stitcher: @unchecked Sendable {
    private static let maxCells = 96
    private static let cellTolerance = 6
    private static let rowTolerance = 3
    private static let minOverlap = 16

    let w: Int
    let h: Int
    let maxHeight: Int
    private let cells: Int
    private(set) var out: [UInt8]
    private var lastSig: [UInt8]

    init(first: StitchFrame, maxHeight: Int) {
        w = first.w
        h = first.h
        self.maxHeight = maxHeight
        cells = min(Self.maxCells, max(1, first.w))
        out = first.rgba
        lastSig = []
        lastSig = signatures(first)
    }

    var height: Int { out.count / (w * 4) }
    var isFull: Bool { height >= maxHeight }

    private func signatures(_ f: StitchFrame) -> [UInt8] {
        var sig = [UInt8](repeating: 0, count: f.h * cells * 3)
        let cells = self.cells
        f.rgba.withUnsafeBufferPointer { px in
            sig.withUnsafeMutableBufferPointer { out in
                for y in 0..<f.h {
                    let row = y * f.w * 4
                    for c in 0..<cells {
                        let x0 = c * f.w / cells
                        let x1 = max((c + 1) * f.w / cells, x0 + 1)
                        var r = 0, g = 0, b = 0
                        for x in x0..<x1 {
                            let i = row + x * 4
                            r += Int(px[i]); g += Int(px[i + 1]); b += Int(px[i + 2])
                        }
                        let n = x1 - x0
                        let o = (y * cells + c) * 3
                        out[o] = UInt8(r / n); out[o + 1] = UInt8(g / n); out[o + 2] = UInt8(b / n)
                    }
                }
            }
        }
        return sig
    }

    private func sameRow(_ a: UnsafeBufferPointer<UInt8>, _ ra: Int, _ b: UnsafeBufferPointer<UInt8>, _ rb: Int) -> Bool {
        var off = 0
        let oa = ra * cells * 3, ob = rb * cells * 3
        for c in 0..<cells {
            let i = c * 3
            let d = abs(Int(a[oa + i]) - Int(b[ob + i])) + abs(Int(a[oa + i + 1]) - Int(b[ob + i + 1]))
                + abs(Int(a[oa + i + 2]) - Int(b[ob + i + 2]))
            if d > Self.cellTolerance {
                off += 1
                if off > Self.rowTolerance { return false }
            }
        }
        return true
    }

    /// Rows with detail. Plain rows match anything, so they can't place the content.
    private func informative(_ s: UnsafeBufferPointer<UInt8>, _ r: Int) -> Bool {
        let o = r * cells * 3
        let r0 = Int(s[o]), g0 = Int(s[o + 1]), b0 = Int(s[o + 2])
        for c in 1..<max(cells, 1) {
            let i = o + c * 3
            if abs(Int(s[i]) - r0) + abs(Int(s[i + 1]) - g0) + abs(Int(s[i + 2]) - b0) > 24 { return true }
        }
        return false
    }

    func push(_ f: StitchFrame) -> StitchStep {
        guard f.w == w, f.h == h else { return .noMatch }
        let newSig = signatures(f)
        let h = self.h
        let result: (Int, Int)? = lastSig.withUnsafeBufferPointer { a in
            newSig.withUnsafeBufferPointer { b -> (Int, Int)? in
                var top = 0
                while top < h, sameRow(a, top, b, top) { top += 1 }
                if top == h { return (-1, 0) }
                var bottom = 0
                while bottom < h, sameRow(a, h - 1 - bottom, b, h - 1 - bottom) { bottom += 1 }
                top = min(top, h / 3)
                bottom = min(bottom, h / 3)
                guard h - top - bottom > Self.minOverlap else { return nil }
                guard let dy = findShift(a, b, lo: top, hi: h - bottom) else { return nil }
                return (dy, bottom)
            }
        }
        guard let (dy, bottom) = result else { return .noMatch }
        if dy < 0 { return .same }

        // Drop the last frame's footer, then add the new rows and the new footer.
        let row = w * 4
        let room = max(0, maxHeight - (height - bottom))
        let add = min(dy + bottom, room)
        out.removeLast(bottom * row)
        let from = h - bottom - dy
        out.append(contentsOf: f.rgba[(from * row)..<((from + add) * row)])
        lastSig = newSig
        return .added(dy)
    }

    /// The smallest shift `dy` for which new rows `r` match old rows `r + dy` in [lo, hi).
    private func findShift(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>, lo: Int, hi: Int) -> Int? {
        var best: (bad: Int, dy: Int)?
        let maxShift = hi - lo - Self.minOverlap
        guard maxShift >= 1 else { return nil }
        for dy in 1...maxShift {
            var useful = 0
            for r in lo..<(hi - dy) where informative(b, r) { useful += 1 }
            if useful < 4 { continue }
            let budget = useful / 20
            let limit = best.map { min($0.bad, budget) } ?? budget
            var bad = 0
            var ok = true
            for r in lo..<(hi - dy) where !sameRow(b, r, a, r + dy) {
                bad += 1
                if bad > limit { ok = false; break }
            }
            if ok, best == nil || bad < best!.bad {
                best = (bad, dy)
                if bad == 0 { break }
            }
        }
        return best?.dy
    }

    func makeImage() -> CGImage? {
        let data = Data(out)
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

func rgbaFrame(_ img: CGImage) -> StitchFrame? {
    let w = img.width, h = img.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    let ok = data.withUnsafeMutableBytes { buf -> Bool in
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return ok ? StitchFrame(w: w, h: h, rgba: data) : nil
}

// MARK: - Capture controller

@MainActor
final class LongShotController: NSObject {
    var showAlert: (String, String) -> Void = { _, _ in }
    var showPermissionAlert: () -> Void = {}
    var onFinished: (CGImage, CGFloat) -> Void = { _, _ in }

    private(set) var isRunning = false
    private var selection: RecordSelection?
    private enum Stop { case run, done, cancel }
    private var stopState = Stop.run
    private var manual = false
    private var parked: CGPoint?            // Cocoa screen coordinates
    private var lastOwnScroll = Date.distantPast
    private var monitors: [Any] = []
    private var border: NSWindow?
    private var bar: NSPanel?
    private var sizeLabel: NSTextField?
    private var stateLabel: NSTextField?
    private static let yourTurn = "Your turn: scroll, then Done"
    /// Height limit of a long screenshot, in pixels.
    private static let maxPixelHeight = 30_000

    /// Menu and hotkey: choose an area first.
    func begin() {
        guard !isRunning, selection == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            showPermissionAlert()
            return
        }
        selection = RecordSelection(purpose: .long) { [weak self] target in
            guard let self else { return }
            self.selection = nil
            guard let target else { return }
            self.start(target)
        }
    }

    func finish() { if stopState == .run { stopState = .done } }
    func cancel() { stopState = .cancel }

    func start(_ target: RecordTarget) {
        guard !isRunning else { return }
        isRunning = true
        stopState = .run
        Task { @MainActor in
            do {
                try await run(target)
            } catch {
                showAlert("Long screenshot", error.localizedDescription)
            }
            cleanUp()
            isRunning = false
        }
    }

    // MARK: Helpers

    private func cleanUp() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        border?.orderOut(nil)
        border = nil
        bar?.orderOut(nil)
        bar = nil
        parked = nil
    }

    private func takeOver() {
        guard !manual else { return }
        manual = true
        stateLabel?.stringValue = Self.yourTurn
    }

    private func watchInput() {
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .scrollWheel, .leftMouseDown,
                                                                    .rightMouseDown, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
            if e.keyCode == UInt16(kVK_Escape) {
                MainActor.assumeIsolated { self?.finish() }
                return nil
            }
            return e
        }
        monitors = [global, local].compactMap { $0 }
    }

    private func handle(_ e: NSEvent) {
        switch e.type {
        case .keyDown:
            if e.keyCode == UInt16(kVK_Escape) { finish() } else { takeOver() }
        case .mouseMoved:
            if let p = parked {
                let m = NSEvent.mouseLocation
                if abs(m.x - p.x) + abs(m.y - p.y) > 8 { takeOver() }
            }
        case .scrollWheel:
            if Date().timeIntervalSince(lastOwnScroll) > 0.25 { takeOver() }
        case .leftMouseDown, .rightMouseDown:
            takeOver()
        default:
            break
        }
    }

    /// Scroll by `points` (positive: further down the page) under the parked mouse.
    private func scroll(_ points: CGFloat, direction: CGFloat) {
        lastOwnScroll = Date()
        let amount = Int32((points * direction).rounded())
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                            wheel1: amount, wheel2: 0, wheel3: 0)
        event?.post(tap: .cghidEventTap)
        lastOwnScroll = Date()
    }

    private func showHelpers(area: NSRect, screen: NSScreen) {
        let outline = OutlineView()
        outline.color = .systemBlue
        let b = makeClickThroughWindow(frame: area.insetBy(dx: -6, dy: -6).intersection(screen.frame), view: outline)
        b.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        border = b

        let sizeText = NSTextField(labelWithString: "0 px")
        sizeText.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        sizeText.textColor = .white
        let stateTexts = manual ? ["Scroll, then Done"] : ["Auto-scrolling · move the mouse to take over", Self.yourTurn]
        let state = NSTextField(labelWithString: stateTexts[0])
        state.font = .systemFont(ofSize: 11)
        state.textColor = NSColor(white: 1, alpha: 0.65)
        state.lineBreakMode = .byTruncatingTail
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
        cancelButton.bezelStyle = .rounded
        let doneButton = NSButton(title: "Done", target: self, action: #selector(doneTapped))
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        let stack = NSStackView(views: [sizeText, state, cancelButton, doneButton])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 8)
        // Room for the longest texts from the start, so the growing height never pushes
        // the buttons out of the bar.
        reserveWidth(of: sizeText, for: ["\(Self.maxPixelHeight.formatted()) px"])
        reserveWidth(of: state, for: stateTexts)

        let size = NSSize(width: ceil(stack.fittingSize.width), height: 44)
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - size.height - 14)
        if origin.y < screen.visibleFrame.minY { origin.y = area.maxY + 14 }
        if origin.y + size.height > screen.visibleFrame.maxY { origin.y = area.minY + 20 }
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

        stack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            stack.topAnchor.constraint(equalTo: fx.topAnchor),
            stack.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
        ])
        panel.contentView = fx
        panel.orderFrontRegardless()
        bar = panel
        sizeLabel = sizeText
        stateLabel = state
    }

    /// Fixes a label's width to its longest text.
    private func reserveWidth(of label: NSTextField, for texts: [String]) {
        let shown = label.stringValue
        let width = texts.map { text -> CGFloat in
            label.stringValue = text
            return ceil(label.intrinsicContentSize.width)
        }.max() ?? 0
        label.stringValue = shown
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
    }

    @objc private func doneTapped() { finish() }
    @objc private func cancelTapped() { cancel() }

    // MARK: Run

    private enum LongError: LocalizedError {
        case noDisplay, tooSmall, captureFailed
        var errorDescription: String? {
            switch self {
            case .noDisplay: return "That display isn't available."
            case .tooSmall: return "Choose a taller area for a long screenshot (at least 60 points)."
            case .captureFailed: return "The screen couldn't be captured."
            }
        }
    }

    private func run(_ target: RecordTarget) async throws {
        let screen = target.screen
        let sf = screen.frame
        let local = target.rect ?? NSRect(origin: .zero, size: sf.size)
        guard local.width >= 20, local.height >= 60 else { throw LongError.tooSmall }
        let area = NSRect(x: sf.minX + local.minX, y: sf.maxY - local.maxY, width: local.width, height: local.height)
        let scale = screen.backingScaleFactor

        // Scrolling for you needs Accessibility; without it you scroll yourself.
        manual = !AXIsProcessTrusted()
        if manual {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }

        try? await Task.sleep(nanoseconds: 300_000_000) // let the selection overlay go away
        showHelpers(area: area, screen: screen)
        try? await Task.sleep(nanoseconds: 150_000_000)

        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ours = Set([border?.windowNumber, bar?.windowNumber].compactMap { $0 }.map { CGWindowID($0) })
        if !ours.allSatisfy({ id in content.windows.contains { $0.windowID == id } }) {
            try? await Task.sleep(nanoseconds: 200_000_000)
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value })
        else { throw LongError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { ours.contains($0.windowID) })
        let config = SCStreamConfiguration()
        config.sourceRect = local
        config.width = Int((local.width * scale).rounded())
        config.height = Int((local.height * scale).rounded())
        config.showsCursor = false
        config.colorSpaceName = CGColorSpace.sRGB

        func grab() async throws -> StitchFrame {
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let f = rgbaFrame(img) else { throw LongError.captureFailed }
            return f
        }
        /// Capture once the screen stops changing (smooth scrolling, lazy loading).
        func settled() async throws -> StitchFrame {
            var last = try await grab()
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 70_000_000)
                let next = try await grab()
                if next.rgba == last.rgba { return next }
                last = next
            }
            return last
        }
        func push(_ s: Stitcher, _ f: StitchFrame) async -> StitchStep {
            await Task.detached(priority: .userInitiated) { s.push(f) }.value
        }

        let first = try await settled()
        let stitcher = Stitcher(first: first, maxHeight: min(max(120_000_000 / max(first.w, 1), 2_000), Self.maxPixelHeight))
        sizeLabel?.stringValue = "\(stitcher.height.formatted()) px"
        watchInput()

        // Put the mouse in the middle of the area so scrolling goes to what's under it.
        let center = CGPoint(x: area.midX, y: area.midY)
        if !manual {
            parked = center
            let primaryHeight = NSScreen.screens.first?.frame.maxY ?? sf.maxY
            CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primaryHeight - center.y))
            CGAssociateMouseAndMouseCursorPosition(1)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }

        var step = local.height * 0.5               // points per scroll
        var direction: CGFloat = -1                 // flipped once if the page doesn't move
        var flipped = false
        var anyAdded = false
        var same = 0
        var misses = 0

        while stopState == .run, !stitcher.isFull {
            if manual {
                try? await Task.sleep(nanoseconds: 90_000_000)
                let f = try await grab()
                let r = await push(stitcher, f)
                if case .added = r {
                    sizeLabel?.stringValue = "\(stitcher.height.formatted()) px"
                }
                continue
            }
            scroll(step, direction: direction)
            let f = try await settled()
            if manual {
                _ = await push(stitcher, f)
                continue
            }
            let r = await push(stitcher, f)
            switch r {
            case .added(let dy):
                anyAdded = true
                same = 0
                misses = 0
                sizeLabel?.stringValue = "\(stitcher.height.formatted()) px"
                // Aim for about half a frame per step.
                let want = CGFloat(stitcher.h) * 0.5
                step = min(max(20, step * want / CGFloat(max(dy, 1))), local.height * 0.8)
            case .same:
                if !anyAdded && !flipped {
                    flipped = true
                    direction = -direction
                    continue
                }
                same += 1
                if same >= 2 { stopState = .done }
                try? await Task.sleep(nanoseconds: 400_000_000)
            case .noMatch:
                misses += 1
                if misses > 4 { stopState = .done; break }
                scroll(-step, direction: direction)
                let back = try await settled()
                _ = await push(stitcher, back)
                step = max(20, step / 2)
            }
        }

        if stopState == .cancel { return }
        guard let image = stitcher.makeImage() else { throw LongError.captureFailed }
        cleanUp()
        onFinished(image, scale)
    }
}

// MARK: - Editor window for the result

enum LongTool: Int, CaseIterable {
    case move, pen, line, arrow, rect, marker, text, spotlight, blur, crop
}

enum LongKind {
    case shape, spotlight, blur
}

struct LongItem {
    let id: Int
    var kind: LongKind
    var shape: Annotation
}

@MainActor
final class LongShotEditor: NSObject, NSWindowDelegate {
    var onClose: (LongShotEditor) -> Void = { _ in }
    var onCopy: (CGImage) -> Void = { _ in }
    var onSave: (CGImage) -> Void = { _ in }
    var onOpen: () -> Void = {}
    var onOpenFiles: ([URL]) -> Void = { _ in }

    private let window: NSWindow
    private let canvas: LongCanvasView
    private let scrollView = NSScrollView()
    private var toolButtons: [NSButton] = []
    private var swatches: [NSButton] = []

    init(image: CGImage, scale: CGFloat, source: URL? = nil) {
        canvas = LongCanvasView(image: image, scale: scale)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = source.map { "Edit — \($0.lastPathComponent)" } ?? "Long screenshot — \(image.width) × \(image.height)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 640, height: 420)
        build()
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        window.layoutIfNeeded()
        fitWidth()
    }

    func windowWillClose(_ notification: Notification) { onClose(self) }
    func windowDidResize(_ notification: Notification) { fitWidth() }

    /// A tall image (a long screenshot) fits the width and scrolls; anything else fits the window.
    private func fitWidth() {
        let size = canvas.frame.size
        let availW = scrollView.contentSize.width - 40
        let availH = scrollView.contentSize.height - 40
        let tall = size.height > size.width * 2.2
        let fit = tall ? availW / size.width : min(availW / size.width, availH / size.height)
        scrollView.magnification = min(1, max(0.05, fit))
    }

    private func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let b = NSButton(image: img, target: self, action: action)
        b.bezelStyle = .texturedRounded
        b.setButtonType(.pushOnPushOff)
        b.toolTip = tip
        return b
    }

    private func build() {
        let tools: [(String, String)] = [
            ("cursorarrow", "Move (V)"), ("scribble", "Pen (P)"), ("line.diagonal", "Line (L)"),
            ("arrow.up.right", "Arrow (A)"), ("rectangle", "Box (R)"), ("highlighter", "Marker (M)"),
            ("textformat", "Text (T)"), ("sun.max", "Spotlight (S)"), ("eye.slash", "Blur (B)"),
            ("crop", "Crop (C): drag the part to keep, then Return"),
        ]
        var items: [NSView] = []
        for (i, t) in tools.enumerated() {
            let b = button(t.0, t.1, #selector(toolTapped(_:)))
            b.tag = i
            toolButtons.append(b)
            items.append(b)
        }
        for (i, c) in palette.enumerated() {
            let b = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
            b.isBordered = false
            b.tag = i
            b.wantsLayer = true
            b.layer?.backgroundColor = c.cgColor
            b.layer?.cornerRadius = 9
            b.layer?.borderColor = NSColor.controlAccentColor.cgColor
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 18).isActive = true
            b.heightAnchor.constraint(equalToConstant: 18).isActive = true
            swatches.append(b)
            items.append(b)
        }
        let open = NSButton(title: "Open…", target: self, action: #selector(openTapped))
        open.bezelStyle = .rounded
        open.toolTip = "Open another image (⌘O) · or drop images on this window"
        let undo = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo") ?? NSImage(),
                            target: self, action: #selector(undoTapped))
        undo.bezelStyle = .texturedRounded
        undo.toolTip = "Undo (⌘Z)"
        items.append(undo)
        cropButton.bezelStyle = .rounded
        cropButton.toolTip = "Keep only the chosen part (Return)"
        cropButton.isHidden = true
        items.append(cropButton)
        items.append(open)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        items.append(spacer)
        info.textColor = .secondaryLabelColor
        items.append(info)
        let save = NSButton(title: "Save…", target: self, action: #selector(saveTapped))
        save.bezelStyle = .rounded
        save.toolTip = "Save (⌘S)"
        items.append(save)
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyTapped))
        copy.bezelStyle = .rounded
        copy.toolTip = "Copy (⌘C)"
        items.append(copy)

        let bar = NSStackView(views: items)
        bar.orientation = .horizontal
        bar.spacing = 4
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        bar.translatesAutoresizingMaskIntoConstraints = false

        scrollView.contentView = CenteringClipView()
        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 4
        scrollView.backgroundColor = NSColor(white: 0.1, alpha: 1)
        scrollView.drawsBackground = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(wrappingLabelWithString: "Scroll to move through the image · double-click text to edit · drag corners to resize · ⌥ + scroll changes thickness · C crops · Delete removes · ⌘Z undo")
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 2
        hint.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(bar)
        root.addSubview(scrollView)
        root.addSubview(hint)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hint.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 4),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -10),
            hint.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
        ])
        window.contentView = root

        canvas.onChange = { [weak self] in self?.refresh() }
        canvas.onResize = { [weak self] in
            self?.fitWidth()
            self?.refresh()
        }
        canvas.onCopy = { [weak self] in self?.copyTapped() }
        canvas.onSave = { [weak self] in self?.saveTapped() }
        canvas.onOpen = { [weak self] in self?.onOpen() }
        canvas.onOpenFiles = { [weak self] urls in self?.onOpenFiles(urls) }
        refresh()
    }

    private let cropButton = NSButton(title: "Crop", target: nil, action: nil)
    private let info = NSTextField(labelWithString: "")

    private func refresh() {
        cropButton.target = self
        cropButton.action = #selector(cropTapped)
        cropButton.isHidden = !canvas.hasCropDraft
        info.stringValue = "\(canvas.pixelWidth.formatted()) × \(canvas.pixelHeight.formatted()) px"
        for (i, b) in toolButtons.enumerated() { b.state = canvas.tool.rawValue == i ? .on : .off }
        for (i, b) in swatches.enumerated() { b.layer?.borderWidth = canvas.colorIndex == i ? 3 : 0 }
    }

    @objc private func toolTapped(_ sender: NSButton) {
        canvas.setTool(LongTool(rawValue: sender.tag) ?? .move)
        window.makeFirstResponder(canvas)
        refresh()
    }

    @objc private func colorTapped(_ sender: NSButton) {
        canvas.setColor(sender.tag)
        window.makeFirstResponder(canvas)
        refresh()
    }

    @objc private func undoTapped() { canvas.undo() }
    @objc private func cropTapped() {
        canvas.applyCrop()
        window.makeFirstResponder(canvas)
    }
    @objc private func openTapped() { onOpen() }

    @objc private func copyTapped() {
        guard let img = canvas.render() else { NSSound.beep(); return }
        onCopy(img)
    }

    @objc private func saveTapped() {
        guard let img = canvas.render() else { NSSound.beep(); return }
        onSave(img)
    }
}

/// The tall image with its annotations. Coordinates are points of the image
/// (pixels / backing scale), so annotation sizes match normal screenshots.
@MainActor
final class LongCanvasView: NSView, NSTextFieldDelegate {
    var onChange: () -> Void = {}
    var onCopy: () -> Void = {}
    var onSave: () -> Void = {}
    var onOpen: () -> Void = {}
    var onOpenFiles: ([URL]) -> Void = { _ in }
    /// The image changed size (crop or undoing one).
    var onResize: () -> Void = {}

    private var image: CGImage
    private let scale: CGFloat
    var pixelWidth: Int { image.width }
    var pixelHeight: Int { image.height }

    private(set) var tool: LongTool = .arrow
    private(set) var colorIndex = 0
    private var items: [LongItem] = []
    /// Undo steps: annotations and, since crops can be undone, the image.
    private var history: [(items: [LongItem], image: CGImage)] = []
    /// The part to keep, while choosing a crop.
    private var cropDraft: NSRect?
    var hasCropDraft: Bool { cropDraft != nil }
    private var selectedID: Int?
    private var drawing: LongItem?
    private var nextID = 1
    private var lineWidth: CGFloat = 4
    private var fontSize: CGFloat = 24
    private var lastScrollEdit: (id: Int, time: Date)?
    private var pixelCache: [String: CGImage] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private enum Drag {
        case none
        case crop(CGPoint)
        case draw
        case move(Int, [CGPoint], CGPoint)
        case endpoint(Int, Int, CGPoint)
        case corner(Int, Annotation, Int, CGPoint)
    }
    private var drag: Drag = .none

    private var editor: NSTextField?
    private var editorOrigin = CGPoint.zero
    private var editingID: Int?

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = max(scale, 1)
        super.init(frame: NSRect(x: 0, y: 0, width: CGFloat(image.width) / max(scale, 1),
                                 height: CGFloat(image.height) / max(scale, 1)))
        registerForDraggedTypes([.fileURL])
    }

    // Images dropped on the window open in editors of their own.
    private func droppedImages(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) ?? false }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        droppedImages(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedImages(sender)
        guard !urls.isEmpty else { return false }
        onOpenFiles(urls)
        return true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var handleRadius: CGFloat {
        9 / max(enclosingScrollView?.magnification ?? 1, 0.05)
    }

    private func item(_ id: Int?) -> LongItem? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    private func update(_ id: Int, _ change: (inout LongItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    private func pushHistory() {
        history.append((items, image))
        if history.count > 200 { history.removeFirst() }
    }

    func undo() {
        if editor != nil { cancelText(); return }
        if cropDraft != nil { cancelCrop(); return }
        guard let prev = history.popLast() else { return }
        items = prev.items
        if prev.image !== image { setImage(prev.image) }
        if item(selectedID) == nil { selectedID = nil }
        needsDisplay = true
    }

    private func setImage(_ img: CGImage) {
        image = img
        pixelCache.removeAll()
        setFrameSize(NSSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale))
        scroll(.zero)
        onResize()
    }

    // MARK: Crop

    /// Keep only the chosen part; annotations move with the image. Undoable.
    func applyCrop() {
        guard let r = cropDraft else { return }
        cropDraft = nil
        let px = pixelRect(r)
        guard px.width >= 4, px.height >= 4, let cropped = image.cropping(to: px) else {
            needsDisplay = true
            onChange()
            return
        }
        pushHistory()
        let dx = px.minX / scale, dy = px.minY / scale
        for i in items.indices {
            items[i].shape.points = items[i].shape.points.map { CGPoint(x: $0.x - dx, y: $0.y - dy) }
        }
        selectedID = nil
        setImage(cropped)
        needsDisplay = true
        onChange()
    }

    private func cancelCrop() {
        cropDraft = nil
        needsDisplay = true
        onChange()
    }

    private func drawCropDraft(mag: CGFloat) {
        guard let r = cropDraft else { return }
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: r))
        path.windingRule = .evenOdd
        NSColor(white: 0, alpha: 0.55).setFill()
        path.fill()
        let border = NSBezierPath(rect: r)
        border.lineWidth = 1.5 / mag
        border.setLineDash([6 / mag, 4 / mag], count: 2, phase: 0)
        NSColor.white.setStroke()
        border.stroke()
        let px = pixelRect(r)
        let label = NSAttributedString(string: " \(Int(px.width)) × \(Int(px.height))  ·  Return to crop · Esc to cancel ",
                                       attributes: [.font: NSFont.systemFont(ofSize: 12 / mag, weight: .semibold),
                                                    .foregroundColor: NSColor.white,
                                                    .backgroundColor: NSColor(white: 0, alpha: 0.75)])
        let y = r.minY > 30 / mag ? r.minY - 24 / mag : r.minY + 6 / mag
        label.draw(at: CGPoint(x: r.minX, y: y))
    }

    func setTool(_ t: LongTool) {
        commitText()
        if t != .crop, cropDraft != nil { cancelCrop() }
        tool = t
        if t != .move { selectedID = nil }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    func setColor(_ i: Int) {
        colorIndex = i
        editor?.textColor = palette[i]
        if let id = selectedID, let it = item(id), it.kind == .shape, editor == nil {
            pushHistory()
            update(id) { $0.shape.color = palette[i] }
        }
        needsDisplay = true
    }

    // MARK: Drawing

    private func pixelRect(_ r: NSRect) -> CGRect {
        CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    private func drawImage(in r: NSRect) {
        let px = pixelRect(r)
        guard px.width >= 1, px.height >= 1, let crop = image.cropping(to: px) else { return }
        let dest = NSRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: crop, size: dest.size).draw(in: dest, from: .zero, operation: .copy, fraction: 1,
                                                    respectFlipped: true, hints: nil)
    }

    /// Mosaic over a region: unreadable, and the same on screen and in the file.
    private func pixelated(_ r: NSRect) -> (CGImage, NSRect)? {
        let px = pixelRect(r)
        guard px.width >= 2, px.height >= 2, let crop = image.cropping(to: px) else { return nil }
        let key = "\(px)"
        let dest = NSRect(x: px.minX / scale, y: px.minY / scale, width: px.width / scale, height: px.height / scale)
        if let cached = pixelCache[key] { return (cached, dest) }
        let block = max(8, min(24, (min(r.width, r.height) / 8).rounded())) * scale
        let input = CIImage(cgImage: crop)
        let output = input.clampedToExtent()
            .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block,
                                                        kCIInputCenterKey: CIVector(x: 0, y: 0)])
            .cropped(to: input.extent)
        guard let cg = ciContext.createCGImage(output, from: input.extent) else { return nil }
        if pixelCache.count > 64 { pixelCache.removeAll() }
        pixelCache[key] = cg
        return (cg, dest)
    }

    private func drawItems(_ list: [LongItem], skip: Int?) {
        let order: (LongKind) -> Int = { $0 == .blur ? 0 : $0 == .spotlight ? 1 : 2 }
        for it in list.sorted(by: { order($0.kind) < order($1.kind) }) where it.id != skip {
            let r = annotationBounds(it.shape)
            switch it.kind {
            case .blur:
                if let (cg, dest) = pixelated(r) {
                    NSGraphicsContext.current?.imageInterpolation = .none
                    NSImage(cgImage: cg, size: dest.size).draw(in: dest, from: .zero, operation: .copy, fraction: 1,
                                                               respectFlipped: true, hints: nil)
                }
            case .spotlight:
                let path = NSBezierPath(rect: bounds)
                path.append(NSBezierPath(rect: r))
                path.windingRule = .evenOdd
                NSColor(white: 0, alpha: 0.6).setFill()
                path.fill()
            case .shape:
                drawAnnotation(it.shape)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        drawImage(in: dirtyRect)
        let all = drawing.map { items + [$0] } ?? items
        drawItems(all, skip: editingID)
        let mag = max(enclosingScrollView?.magnification ?? 1, 0.05)
        for it in all where it.kind != .shape {
            let p = NSBezierPath(rect: annotationBounds(it.shape))
            p.lineWidth = 1 / mag
            p.setLineDash([4 / mag, 3 / mag], count: 2, phase: 0)
            NSColor(white: 1, alpha: 0.6).setStroke()
            p.stroke()
        }
        drawCropDraft(mag: mag)
        guard let sel = item(selectedID), sel.id != editingID else { return }
        if sel.kind == .shape, sel.shape.tool == .line || sel.shape.tool == .arrow {
            for p in sel.shape.points { handle(at: p, round: true, mag: mag) }
        } else {
            let box = selectionBox(sel)
            let path = NSBezierPath(rect: box)
            path.lineWidth = 1.5 / mag
            path.setLineDash([4 / mag, 3 / mag], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
            for c in corners(box) { handle(at: c, round: false, mag: mag) }
        }
    }

    private func handle(at p: CGPoint, round: Bool, mag: CGFloat) {
        let s = 9 / mag
        let r = NSRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s)
        let path = round ? NSBezierPath(ovalIn: r) : NSBezierPath(rect: r)
        NSColor.white.setFill()
        path.fill()
        path.lineWidth = 1.5 / mag
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }

    private func selectionBox(_ it: LongItem) -> NSRect {
        let pad = max(4, it.shape.width / 2 + 3)
        return annotationBounds(it.shape).insetBy(dx: -pad, dy: -pad)
    }

    private func corners(_ r: NSRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    // MARK: Export

    /// The full-resolution image with the annotations burned in.
    func render() -> CGImage? {
        commitText()
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawItems(items, skip: nil)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // MARK: Mouse

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    private func hit(_ p: CGPoint) -> Int? {
        items.reversed().first { it in
            it.kind == .shape ? annotationHit(it.shape, p)
                : annotationBounds(it.shape).insetBy(dx: -6, dy: -6).contains(p)
        }?.id
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: tool == .move ? .arrow : tool == .text ? .iBeam : .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if editor != nil { commitText(); return }
        let p = clamp(convert(event.locationInWindow, from: nil))

        if tool == .crop {
            drag = .crop(p)
            cropDraft = NSRect(origin: p, size: .zero)
            needsDisplay = true
            return
        }

        if event.clickCount == 2, let id = hit(p), let it = item(id), it.kind == .shape, it.shape.tool == .text {
            editText(it)
            return
        }

        if let sel = item(selectedID) {
            if sel.kind == .shape, sel.shape.tool == .line || sel.shape.tool == .arrow {
                if let k = sel.shape.points.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
                    pushHistory()
                    drag = .endpoint(sel.id, k, sel.shape.points[k])
                    return
                }
            } else if let c = corners(selectionBox(sel)).firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius }) {
                pushHistory()
                drag = .corner(sel.id, sel.shape, c, p)
                return
            }
        }

        let grab = hit(p)
        if tool == .move || (grab != nil && tool != .pen && tool != .marker) {
            selectedID = grab
            if let g = grab, let it = item(g) {
                pushHistory()
                drag = .move(g, it.shape.points, p)
                NSCursor.closedHand.set()
            }
            needsDisplay = true
            onChange()
            return
        }
        selectedID = nil
        if tool == .text { beginText(at: p); return }

        let id = nextID
        nextID += 1
        switch tool {
        case .spotlight, .blur:
            drawing = LongItem(id: id, kind: tool == .blur ? .blur : .spotlight,
                               shape: Annotation(tool: .rect, color: .black, width: 0, points: [p, p]))
        default:
            let map: [LongTool: Tool] = [.pen: .pen, .line: .line, .arrow: .arrow, .rect: .rect, .marker: .marker]
            let t = map[tool] ?? .arrow
            let freehand = t == .pen || t == .marker
            drawing = LongItem(id: id, kind: .shape,
                               shape: Annotation(tool: t, color: palette[colorIndex],
                                                 width: t == .marker ? lineWidth * 4 : lineWidth,
                                                 points: freehand ? [p] : [p, p], fontSize: fontSize))
        }
        drag = .draw
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        let p = clamp(convert(event.locationInWindow, from: nil))
        switch drag {
        case .crop(let a):
            cropDraft = NSRect(x: min(a.x, p.x), y: min(a.y, p.y), width: abs(p.x - a.x), height: abs(p.y - a.y))
        case .draw:
            guard var d = drawing else { return }
            if d.shape.tool == .pen || d.shape.tool == .marker {
                d.shape.points.append(p)
            } else if event.modifierFlags.contains(.shift), d.shape.tool == .rect {
                let a = d.shape.points[0]
                let m = max(abs(p.x - a.x), abs(p.y - a.y))
                d.shape.points[1] = clamp(CGPoint(x: a.x + (p.x >= a.x ? m : -m), y: a.y + (p.y >= a.y ? m : -m)))
            } else if event.modifierFlags.contains(.shift) {
                let a = d.shape.points[0]
                let step = CGFloat.pi / 4
                let ang = (atan2(p.y - a.y, p.x - a.x) / step).rounded() * step
                let len = hypot(p.x - a.x, p.y - a.y)
                d.shape.points[1] = clamp(CGPoint(x: a.x + len * cos(ang), y: a.y + len * sin(ang)))
            } else {
                d.shape.points[1] = p
            }
            drawing = d
        case .move(let id, let orig, let start):
            update(id) { $0.shape.points = orig.map { CGPoint(x: $0.x + p.x - start.x, y: $0.y + p.y - start.y) } }
        case .endpoint(let id, let k, _):
            update(id) { $0.shape.points[k] = p }
        case .corner(let id, let orig, let c, let start):
            let b = annotationBounds(orig)
            let cs = corners(b)
            let moving = cs[c], anchor = cs[3 - c]
            let target = clamp(CGPoint(x: moving.x + p.x - start.x, y: moving.y + p.y - start.y))
            func ratio(_ n: CGFloat, _ o: CGFloat, _ a: CGFloat) -> CGFloat {
                let span = o - a
                if abs(span) <= 1 { return 1 }
                return max((n - a) / span, 8 / abs(span))
            }
            var sx = ratio(target.x, moving.x, anchor.x), sy = ratio(target.y, moving.y, anchor.y)
            if b.width <= 1 { sx = sy }
            if b.height <= 1 { sy = sx }
            if orig.tool == .text || event.modifierFlags.contains(.shift) {
                let k = abs(sx - 1) > abs(sy - 1) ? sx : sy
                sx = k; sy = k
            }
            update(id) { $0.shape = scaledShape(orig, anchor: anchor, sx: sx, sy: sy) }
        case .none:
            return
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let finished = drag
        drag = .none
        if case .crop = finished, let r = cropDraft, r.width < 4 || r.height < 4 {
            cropDraft = nil
        }
        if case .draw = finished, let d = drawing {
            drawing = nil
            let b = annotationBounds(d.shape)
            let freehand = d.shape.tool == .pen || d.shape.tool == .marker
            let tiny = d.kind == .shape ? (!freehand && max(b.width, b.height) < 4) : (b.width < 8 || b.height < 8)
            if !tiny {
                pushHistory()
                items.append(d)
                selectedID = d.id
            }
        }
        NSCursor.arrow.set()
        needsDisplay = true
        onChange()
    }

    /// Scroll moves through the page; ⌥ + scroll changes thickness or text size
    /// (⌥⇧ + scroll scales the whole annotation).
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.option) else {
            super.scrollWheel(with: event)
            return
        }
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard abs(delta) > 0.5 else { return }
        let step: CGFloat = delta > 0 ? 1 : -1
        let p = convert(event.locationInWindow, from: nil)
        guard let id = hit(p) ?? selectedID, let it = item(id) else {
            lineWidth = min(max(1, lineWidth + step), 60)
            fontSize = min(max(10, fontSize + step * 2), 200)
            return
        }
        if lastScrollEdit?.id != id || Date().timeIntervalSince(lastScrollEdit!.time) > 0.8 { pushHistory() }
        lastScrollEdit = (id, Date())
        selectedID = id
        update(id) { item in
            if event.modifierFlags.contains(.shift) || it.kind != .shape {
                let b = annotationBounds(item.shape)
                let k: CGFloat = step > 0 ? 1.06 : 1 / 1.06
                item.shape = scaledShape(item.shape, anchor: CGPoint(x: b.midX, y: b.midY), sx: k, sy: k)
            } else if item.shape.tool == .text {
                item.shape.fontSize = min(max(8, item.shape.fontSize + step * 2), 300)
            } else {
                item.shape.width = min(max(1, item.shape.width + step * (item.shape.tool == .marker ? 4 : 1)), 120)
            }
        }
        needsDisplay = true
    }

    // MARK: Keyboard

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), editor == nil else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": undo(); return true
        case "c": onCopy(); return true
        case "s": onSave(); return true
        case "o": onOpen(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        let sel = item(selectedID)
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if cropDraft != nil { applyCrop() } else { super.keyDown(with: event) }
            return
        case kVK_Escape:
            if cropDraft != nil { cancelCrop(); return }
            selectedID = nil
            needsDisplay = true
            return
        case kVK_Delete, kVK_ForwardDelete:
            if let sel {
                pushHistory()
                items.removeAll { $0.id == sel.id }
                selectedID = nil
                needsDisplay = true
            }
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            guard let sel else { super.keyDown(with: event); return }
            let s: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let code = Int(event.keyCode)
            let dx: CGFloat = code == kVK_LeftArrow ? -s : code == kVK_RightArrow ? s : 0
            let dy: CGFloat = code == kVK_UpArrow ? -s : code == kVK_DownArrow ? s : 0
            if !event.isARepeat { pushHistory() }
            update(sel.id) { $0.shape.points = $0.shape.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
            needsDisplay = true
            return
        default:
            break
        }
        let keys: [String: LongTool] = ["v": .move, "p": .pen, "l": .line, "a": .arrow, "r": .rect,
                                         "m": .marker, "t": .text, "s": .spotlight, "b": .blur, "c": .crop]
        if let k = event.charactersIgnoringModifiers?.lowercased(), let t = keys[k] {
            setTool(t)
            onChange()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: Text

    private func editText(_ it: LongItem) {
        pushHistory()
        editingID = it.id
        selectedID = it.id
        beginText(at: it.shape.points[0], text: it.shape.text, color: it.shape.color, size: it.shape.fontSize)
    }

    private func beginText(at p: CGPoint, text: String = "", color: NSColor? = nil, size: CGFloat? = nil) {
        let size = size ?? fontSize
        let field = NSTextField(string: text)
        field.font = textFont(size)
        field.textColor = color ?? palette[colorIndex]
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor(white: 1, alpha: 0.75)
        field.focusRingType = .none
        field.delegate = self
        field.frame = NSRect(x: p.x - 2, y: p.y, width: max(200, field.fittingSize.width + 30), height: field.fittingSize.height)
        addSubview(field)
        window?.makeFirstResponder(field)
        editor = field
        editorOrigin = p
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = editor else { return }
        f.setFrameSize(NSSize(width: max(200, f.fittingSize.width + 30), height: f.frame.height))
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    private func removeEditor() -> NSTextField? {
        guard let f = editor else { return nil }
        editor = nil
        f.removeFromSuperview()
        window?.makeFirstResponder(self)
        return f
    }

    private func cancelText() {
        guard removeEditor() != nil else { return }
        if editingID != nil { _ = history.popLast(); editingID = nil }
        needsDisplay = true
    }

    private func commitText() {
        guard let f = removeEditor() else { return }
        let text = f.stringValue
        let color = f.textColor ?? palette[colorIndex]
        let size = f.font?.pointSize ?? fontSize
        let empty = text.trimmingCharacters(in: .whitespaces).isEmpty
        if let id = editingID {
            editingID = nil
            if empty {
                items.removeAll { $0.id == id }
                selectedID = nil
            } else {
                update(id) { $0.shape.text = text; $0.shape.color = color }
            }
        } else if !empty {
            pushHistory()
            let id = nextID
            nextID += 1
            items.append(LongItem(id: id, kind: .shape,
                                  shape: Annotation(tool: .text, color: color, width: 0, points: [editorOrigin],
                                                    text: text, fontSize: size)))
            selectedID = id
        }
        needsDisplay = true
        onChange()
    }
}

/// Scales an annotation relative to `anchor`. Text scales uniformly via its font size.
func scaledShape(_ a: Annotation, anchor: CGPoint, sx: CGFloat, sy: CGFloat) -> Annotation {
    var out = a
    if a.tool == .text {
        out.fontSize = min(max(8, a.fontSize * sx), 300)
        let real = out.fontSize / a.fontSize
        let p = a.points[0]
        out.points = [CGPoint(x: anchor.x + (p.x - anchor.x) * real, y: anchor.y + (p.y - anchor.y) * real)]
    } else {
        out.points = a.points.map { CGPoint(x: anchor.x + ($0.x - anchor.x) * sx, y: anchor.y + ($0.y - anchor.y) * sy) }
    }
    return out
}

/// Keeps a document smaller than the window centred instead of pinned to a corner.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
        if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
        return rect
    }
}
