import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Every agent window side by side over the whole screen. Picking one brings it to the front.
/// The windows themselves aren't moved or resized.
final class Overview: NSObject, NSWindowDelegate {
    /// An app whose windows are wanted, and what is written under them.
    struct Source {
        var app: NSRunningApplication
        var label: (_ windowTitle: String) -> (String, Status)
    }

    private var panel: NSWindow?
    private var captureTask: Task<Void, Never>?
    private let bringForward: (NSRunningApplication) -> Void

    init(bringForward: @escaping (NSRunningApplication) -> Void) { self.bringForward = bringForward }

    func toggle(_ sources: [Source]) {
        if panel != nil { return dismiss() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }

        let picked = Windows.pick(Self.windows(), pids: sources.map { $0.app.processIdentifier })
        let cards = picked.compactMap { w in
            sources.first { $0.app.processIdentifier == w.pid }.map { Card(window: w, source: $0) }
        }
        let view = OverviewView(cards: cards, notice: notice(cards), top: screen.safeAreaInsets.top)
        view.choose = { [weak self] card in self?.choose(card, among: cards) }
        view.cancel = { [weak self] in self?.dismiss() }

        let panel = OverviewWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Above the Dock and the menu bar.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let back = NSVisualEffectView(frame: NSRect(origin: .zero, size: screen.frame.size))
        back.material = .fullScreenUI
        back.blendingMode = .behindWindow
        back.state = .active
        view.frame = back.bounds
        back.addSubview(view)
        panel.contentView = back
        panel.delegate = self
        self.panel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)

        if #available(macOS 14.0, *), CGPreflightScreenCaptureAccess() {
            let scale = screen.backingScaleFactor
            captureTask = Task { @MainActor [weak view] in
                await Self.capture(cards, sizes: view?.frames.map(\.size) ?? [], scale: scale) { view?.show($1, at: $0) }
            }
        }
    }

    private func close() {
        captureTask?.cancel()
        captureTask = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func dismiss() {
        close()
        NSApp.hide(nil)      // gives the keyboard back to the app that had it
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func choose(_ card: Card, among cards: [Card]) {
        close()
        guard !card.source.app.isTerminated else { return }
        if !card.window.onScreen || cards.contains(where: { $0.window.pid == card.window.pid && $0.window.id != card.window.id }) {
            Self.raise(card.window)
        }
        bringForward(card.source.app)
    }

    // MARK: Permissions. Both are optional.

    private func notice(_ cards: [Card]) -> OverviewView.Notice? {
        if #available(macOS 14.0, *), !CGPreflightScreenCaptureAccess() {
            return .init(text: L("点这里允许“录屏”，就能看到窗口画面，而不只是图标。画面只在本机显示，不保存。",
                                 "Click here to allow Screen Recording and see the windows, not only icons. Pictures stay on this Mac and aren't saved.")) { [weak self] in
                self?.close()
                if !CGRequestScreenCaptureAccess() { Self.openSettings("Privacy_ScreenCapture") }
            }
        }
        let several = Set(cards.map(\.window.pid)).count < cards.count
        if several || cards.contains(where: { !$0.window.onScreen }), !AXIsProcessTrusted() {
            return .init(text: L("点这里允许“辅助功能”，就能选择具体窗口或还原最小化的窗口。",
                                 "Click here to allow Accessibility to switch to a specific window or restore a minimized one.")) { [weak self] in
                self?.close()
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            }
        }
        return nil
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }

    // MARK: Windows

    private static func windows() -> [WindowInfo] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard let id = d[kCGWindowNumber as String] as? NSNumber, let pid = d[kCGWindowOwnerPID as String] as? NSNumber,
                  let bounds = d[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0 else { return nil }
            return WindowInfo(id: id.uint32Value, pid: pid.int32Value, layer: (d[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                              frame: frame, onScreen: (d[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
                              title: d[kCGWindowName as String] as? String ?? "")
        }
    }

    /// Takes one picture of each window.
    @available(macOS 14.0, *) @MainActor
    private static func capture(_ cards: [Card], sizes: [CGSize], scale: CGFloat, show: @escaping @MainActor (Int, CGImage) -> Void) async {
        guard !Task.isCancelled, !cards.isEmpty, sizes.count == cards.count,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return }
        await withTaskGroup(of: Void.self) { group in
            for (i, card) in cards.enumerated() {
                if i >= 4 { await group.next() }
                guard !Task.isCancelled else { break }
                guard let window = content.windows.first(where: { $0.windowID == card.window.id }) else { continue }
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int(sizes[i].width * scale))
                configuration.height = max(1, Int(sizes[i].height * scale))
                configuration.showsCursor = false
                configuration.ignoreShadowsSingleWindow = true
                let filter = SCContentFilter(desktopIndependentWindow: window)
                group.addTask { @MainActor in
                    guard !Task.isCancelled,
                          let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
                          !Task.isCancelled else { return }
                    show(i, image)
                }
            }
        }
    }

    /// Makes one window its app's front window. Does nothing without permission.
    private static func raise(_ window: WindowInfo) {
        guard AXIsProcessTrusted() else { return }
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var out: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
        }
        let app = AXUIElementCreateApplication(window.pid)
        AXUIElementSetMessagingTimeout(app, 1)
        let all = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let attributes = [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute] as CFArray
        let candidates = all.map { element -> (String, CGRect?) in
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) == .success,
                  let list = values as? [CFTypeRef], list.count == 3 else { return ("", nil) }
            let title = list[0] as? String ?? ""
            var origin = CGPoint.zero, size = CGSize.zero
            guard CFGetTypeID(list[1]) == AXValueGetTypeID(), CFGetTypeID(list[2]) == AXValueGetTypeID(),
                  AXValueGetValue(list[1] as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(list[2] as! AXValue, .cgSize, &size) else { return (title, nil) }
            return (title, CGRect(origin: origin, size: size))
        }
        guard let index = Windows.match(window, in: candidates) else { return }
        let target = all[index]
        if value(target, kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(target, kAXRaiseAction as CFString)
    }
}

struct Card {
    var window: WindowInfo
    var source: Overview.Source
    var image: CGImage?
}

final class OverviewWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class OverviewView: NSView {
    struct Notice {
        var text: String
        var action: () -> Void
    }

    var choose: (Card) -> Void = { _ in }
    var cancel: () -> Void = {}
    private(set) var frames: [CGRect] = []
    private var cards: [Card]
    private let notice: Notice?
    private let top: CGFloat
    private var noticeFrame = CGRect.zero
    private var selected = 0

    init(cards: [Card], notice: Notice?, top: CGFloat) {
        self.cards = cards
        self.notice = notice
        self.top = top
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let area = CGRect(x: 48, y: top + 48, width: max(size.width - 96, 1), height: max(size.height - top - 130, 1))
        frames = Windows.layout(cards.map(\.window.frame.size), in: area, gap: 32, label: 34)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    func show(_ image: CGImage, at i: Int) {
        cards[i].image = image
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        if cards.isEmpty {
            text(L("没有打开的 agent 窗口", "No agent windows open"), size: 20, color: .secondaryLabelColor, center: CGPoint(x: bounds.midX, y: bounds.midY))
        }
        for (i, frame) in frames.enumerated() where cards.indices.contains(i) {
            draw(cards[i], frame, selected: i == selected)
        }
        if let notice {
            noticeFrame = text(notice.text, size: 13, color: .linkColor, center: CGPoint(x: bounds.midX, y: bounds.height - 44)).insetBy(dx: -16, dy: -10)
        }
    }

    private func draw(_ card: Card, _ frame: CGRect, selected: Bool) {
        let shape = NSBezierPath(roundedRect: frame, xRadius: 10, yRadius: 10)
        if let image = card.image {
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSImage(cgImage: image, size: frame.size).draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor.windowBackgroundColor.withAlphaComponent(0.7).setFill()
            shape.fill()
            let side = min(96, frame.height * 0.5, frame.width * 0.5)
            card.source.app.icon?.draw(in: CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side),
                                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if selected {
            NSColor.controlAccentColor.setStroke()
            let ring = NSBezierPath(roundedRect: frame.insetBy(dx: -4, dy: -4), xRadius: 13, yRadius: 13)
            ring.lineWidth = 4
            ring.stroke()
        }
        let (title, status) = card.source.label(card.window.title)
        let center = CGPoint(x: frame.midX, y: frame.maxY + 21)
        if frame.width < 52 {
            status.drawDot(in: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
        } else {
            let label = text(title, size: 13, color: .labelColor, center: center, width: frame.width - 30)
            status.drawDot(in: CGRect(x: label.minX - 15, y: label.midY - 4.5, width: 9, height: 9))
        }
    }

    @discardableResult
    private func text(_ string: String, size: CGFloat, color: NSColor, center: CGPoint, width: CGFloat? = nil) -> CGRect {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color, .paragraphStyle: style])
        let natural = line.size()
        let w = min(ceil(natural.width) + 1, width ?? bounds.width - 40)
        let rect = CGRect(x: center.x - w / 2, y: center.y - natural.height / 2, width: w, height: natural.height)
        line.draw(in: rect)
        return rect
    }

    // MARK: Input

    private func card(at event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        return frames.firstIndex { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + 34).contains(p) }
    }

    private func select(_ i: Int) {
        guard i != selected else { return }
        selected = i
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { if let i = card(at: event) { select(i) } }

    override func mouseUp(with event: NSEvent) {
        if let i = card(at: event) { return choose(cards[i]) }
        if let notice, noticeFrame.contains(convert(event.locationInWindow, from: nil)) { return notice.action() }
        cancel()
    }

    override func keyDown(with event: NSEvent) {
        func go(_ dx: CGFloat, _ dy: CGFloat) { if !cards.isEmpty { select(Windows.next(from: selected, dx: dx, dy: dy, frames)) } }
        switch event.keyCode {
        case 53: cancel()                                                       // Esc
        case 36, 76: if !cards.isEmpty { choose(cards[selected]) }              // Return, Enter
        case 123: go(-1, 0)
        case 124: go(1, 0)
        case 125: go(0, 1)
        case 126: go(0, -1)
        default:
            if let n = event.charactersIgnoringModifiers.flatMap(Int.init), cards.indices.contains(n - 1) { choose(cards[n - 1]) }
        }
    }
}
