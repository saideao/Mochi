import AppKit

/// A short-lived, nonactivating panel. The settings tree stays a native NSMenu.
final class MenuPanel: NSPanel, NSWindowDelegate {
    private let commands: NSMenu
    private let anchor: NSStatusBarButton
    private let closed: () -> Void
    private let scroll = NSScrollView()
    private let list = MenuList()
    private var buttons = [Int: MenuButton]()
    private var observed: Any?
    private var selection: Int?
    private var trackingSettings = false
    private var dismissed = false
    override var canBecomeKey: Bool { true }

    init(menu: NSMenu, anchor: NSStatusBarButton, closed: @escaping () -> Void) {
        self.commands = menu
        self.anchor = anchor
        self.closed = closed
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        let surface = NSVisualEffectView()
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 18
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        contentView = surface
        let tint = MenuTint()
        tint.frame = surface.bounds
        tint.autoresizingMask = [.width, .height]
        surface.addSubview(tint)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = list
        scroll.autoresizingMask = [.width, .height]
        surface.addSubview(scroll)
        delegate = self
    }

    func present() {
        layoutItems()
        guard !dismissed else { return }
        anchor.highlight(true)
        makeKeyAndOrderFront(nil)
        observed = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, !self.trackingSettings else { return }
            self.dismiss()
        }
    }

    func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        if let observed { NSEvent.removeMonitor(observed) }
        observed = nil
        delegate = nil
        anchor.highlight(false)
        orderOut(nil)
        closed()
    }

    func windowDidResignKey(_ notification: Notification) {
        if !trackingSettings { dismiss() }
    }

    /// Keep the existing buttons and order for live status changes.
    func refresh() {
        guard !dismissed, !trackingSettings else { return }
        let items = commands.items
        if buttons.count != items.filter({ !$0.isSeparatorItem }).count ||
            buttons.contains(where: { !items.indices.contains($0.key) || items[$0.key] !== $0.value.command }) {
            selection = nil
            layoutItems()
        } else {
            for button in buttons.values { button.refresh() }
        }
    }

    private func layoutItems() {
        guard let host = anchor.window, let screen = host.screen ?? NSScreen.main else { return dismiss() }
        let area = screen.visibleFrame
        let center = host.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let top = min(center.minY - 5, area.maxY - 3)
        let width = min(area.width - 12, MenuButton.width(for: commands.items))
        let x = max(area.minX + 6, min(center.midX - width/2, area.maxX - 6 - width))
        for v in list.subviews { v.removeFromSuperview() }
        buttons.removeAll()
        var y: CGFloat = 0
        for (i, command) in commands.items.enumerated() {
            if command.isSeparatorItem {
                let line = NSView(frame: NSRect(x: 19, y: y + 4, width: width - 38, height: 1))
                line.wantsLayer = true
                line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.15).cgColor
                list.addSubview(line)
                y += 9
                continue
            }
            let height: CGFloat = command.representedObject is Row ? 34 : 40
            let button = MenuButton(command, frame: NSRect(x: 7, y: y, width: width - 14, height: height))
            button.tag = i
            button.target = self
            button.action = #selector(chosen(_:))
            button.hover = { [weak self] inside in
                guard let self, !self.trackingSettings else { return }
                if inside { self.select(i) } else if self.selection == i { self.select(nil) }
            }
            list.addSubview(button)
            buttons[i] = button
            y += height
        }
        let height = min(y + 16, top - area.minY - 6)
        setFrame(NSRect(x: round(x), y: top - height, width: width, height: height), display: false)
        scroll.frame = NSRect(x: 0, y: 8, width: width, height: height - 16)
        list.frame = NSRect(x: 0, y: 0, width: width, height: y)
        invalidateShadow()
    }

    private func select(_ index: Int?) {
        if let selection { buttons[selection]?.selected = false }
        selection = index
        if let index { buttons[index]?.selected = true }
    }

    @objc private func chosen(_ button: MenuButton) {
        let item = button.command
        guard !dismissed, button.isEnabled, commands.items.contains(item) else { return }
        if let settings = item.submenu {
            // Anchor the native submenu to the free side of the panel.
            trackingSettings = true
            select(button.tag)
            let size = settings.size
            let right = (screen?.visibleFrame.maxX ?? frame.maxX) - frame.maxX >= size.width + 4
            let point = NSPoint(x: right ? frame.maxX + 3 : frame.minX - size.width - 3,
                                y: convertToScreen(button.convert(button.bounds, to: nil)).maxY + 4)
            item.submenu = nil
            settings.popUp(positioning: nil, at: point, in: nil)
            trackingSettings = false
            dismiss()
        } else {
            dismiss()
            if let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased(),
           let item = buttons.values.first(where: { $0.command.keyEquivalent == key && $0.command.keyEquivalentModifierMask == .command }) {
            chosen(item)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let keys = buttons.keys.sorted().filter { buttons[$0]?.isEnabled == true }
        switch event.keyCode {
        case 53: dismiss()
        case 125, 126:
            guard !keys.isEmpty else { return }
            let down = event.keyCode == 125
            let start = selection.flatMap { keys.firstIndex(of: $0) } ?? (down ? -1 : 0)
            let next = keys[(start + (down ? 1 : -1) + keys.count) % keys.count]
            select(next)
            if let button = buttons[next] { button.scrollToVisible(button.bounds) }
        case 36, 76, 49, 124:
            if let selection, let button = buttons[selection], event.keyCode != 124 || button.command.submenu != nil { chosen(button) }
        default:
            if let key = event.charactersIgnoringModifiers, !key.isEmpty,
               event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
               let button = buttons.values.first(where: { $0.command.keyEquivalent == key && $0.command.keyEquivalentModifierMask.isEmpty }) {
                chosen(button)
            } else { super.keyDown(with: event) }
        }
    }
}

private final class MenuList: NSView {
    override var isFlipped: Bool { true }
}

private final class MenuTint: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let top = NSColor(srgbRed: 0.17, green: 0.18, blue: 0.23, alpha: 0.87)
        let bottom = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.15, alpha: 0.90)
        NSGradient(starting: top, ending: bottom)?.draw(in: bounds, angle: -85)
    }
}

private final class MenuButton: NSButton {
    let command: NSMenuItem
    var hover: ((Bool) -> Void)?
    var selected = false { didSet { needsDisplay = true } }
    private static let nameFont = NSFont.systemFont(ofSize: 16, weight: .medium)
    private static let detailFont = NSFont.systemFont(ofSize: 13.5, weight: .medium)

    static func width(for items: [NSMenuItem]) -> CGFloat {
        var width: CGFloat = 326
        for item in items {
            guard let row = item.representedObject as? Row else { continue }
            width = max(width, 111 + (row.title as NSString).size(withAttributes: [.font: nameFont]).width +
                        (row.detail as NSString).size(withAttributes: [.font: detailFont]).width)
        }
        return min(ceil(width), 460)
    }

    init(_ item: NSMenuItem, frame: NSRect) {
        command = item
        super.init(frame: frame)
        isBordered = false
        focusRingType = .none
        isEnabled = item.action != nil || item.submenu != nil
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if isEnabled { hover?(true) } }
    override func mouseExited(with event: NSEvent) { hover?(false) }

    func refresh() {
        let row = command.representedObject as? Row
        let label = row.map { $0.title + ", " + $0.detail } ?? command.title
        setAccessibilityLabel(label)
        toolTip = row == nil ? nil : label
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || isHighlighted {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.17 : 0.11).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 10, yRadius: 10).fill()
        }
        let right = bounds.maxX - 13
        let white = NSColor(white: isEnabled ? 0.97 : 0.68, alpha: 1)
        let muted = NSColor(white: 0.65, alpha: 1)
        @discardableResult
        func label(_ value: String, _ font: NSFont, _ color: NSColor, x: CGFloat, max: CGFloat, trailing: Bool = false) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let str = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            let size = str.size()
            let width = min(ceil(size.width) + 1, max)
            str.draw(in: NSRect(x: trailing ? x - width : x, y: round(bounds.midY - size.height/2), width: width, height: ceil(size.height)))
            return width
        }
        if let row = command.representedObject as? Row {
            command.image?.draw(in: CGRect(x: 10, y: bounds.midY - 13.5, width: 27, height: 27), from: .zero,
                                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let space = right - 47 - 30
            let need = ceil((row.detail as NSString).size(withAttributes: [.font: Self.detailFont]).width) + 1
            let width = label(row.title, Self.nameFont, white, x: 47, max: space - min(need, space * 0.64))
            label(row.detail, Self.detailFont, row.status.color ?? muted, x: 56 + width, max: space - width)
        } else {
            let x: CGFloat = command.image == nil ? 13 : 39
            command.image?.draw(in: CGRect(x: 13, y: bounds.midY-9, width: 18, height: 18), from: .zero,
                                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            label(command.title, .systemFont(ofSize: 16), white, x: x, max: right - x - 50)
        }
        if command.submenu != nil {
            label("›", .systemFont(ofSize: 24, weight: .medium), white, x: right, max: 22, trailing: true)
        } else if !command.keyEquivalent.isEmpty {
            let prefix = command.keyEquivalentModifierMask.contains(.command) ? "⌘ " : ""
            label(prefix + command.keyEquivalent.uppercased(), .systemFont(ofSize: 15), muted, x: right, max: 48, trailing: true)
        }
    }
}
