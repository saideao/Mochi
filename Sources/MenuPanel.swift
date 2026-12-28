import AppKit

/// Match the original NSMenu's typography and let AppKit measure the menu width.
enum MenuStyle {
    static let iconSize: CGFloat = 22
    static let nameFont = NSFont.menuFont(ofSize: 0)
    static let detailFont = NSFont.menuFont(ofSize: 11)
    static let gap = "   "
    static let gapWidth = (gap as NSString).size(withAttributes: [.font: detailFont]).width

    static func title(for row: Row) -> NSAttributedString {
        let text = NSMutableAttributedString(string: row.title, attributes: [.font: nameFont])
        text.append(NSAttributedString(string: gap + row.detail, attributes: [.font: detailFont]))
        return text
    }
}

/// A short-lived, nonactivating panel. The settings tree stays a native NSMenu.
final class MenuPanel: NSPanel, NSWindowDelegate {
    private let commands: NSMenu
    private let anchor: NSStatusBarButton
    private let closed: () -> Void
    private let chrome = MenuList()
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
        chrome.autoresizingMask = [.width, .height]
        contentView = Self.surface(around: chrome)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = list
        chrome.addSubview(scroll)
        delegate = self
    }

    // Use one sheet of regular glass. The system handles tint, contrast and motion.
    private static func surface(around content: NSView) -> NSView {
        let radius: CGFloat = 20
        if #available(macOS 26, *), !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            // Also support building on a Mac whose Command Line Tools predate SDK 26.
            if let type = NSClassFromString("NSGlassEffectView") as? NSView.Type {
                let glass = type.init(frame: .zero)
                if glass.responds(to: NSSelectorFromString("setContentView:")),
                   glass.responds(to: NSSelectorFromString("setCornerRadius:")) {
                    glass.setValue(radius, forKey: "cornerRadius")
                    glass.setValue(content, forKey: "contentView")
                    return glass
                }
            }
        }
        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 0.5
        surface.addSubview(content)
        return surface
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
        let top = min(center.minY - 2, area.maxY - 1)
        let width = min(area.width - 12, max(248, commands.size.width), 380)
        let x = max(area.minX + 6, min(center.midX - width/2, area.maxX - 6 - width))
        for view in chrome.subviews where view !== scroll { view.removeFromSuperview() }
        for view in list.subviews { view.removeFromSuperview() }
        buttons.removeAll()

        let header: CGFloat = 42, footer: CGFloat = 44, rowHeight: CGFloat = 28
        let entries = commands.items.enumerated().filter { !$0.element.isSeparatorItem }
        let count = entries.filter { MenuButton.kind(of: $0.element) == .entry }.count
        let body = rowHeight * CGFloat(count)
        let height = min(header + body + footer, top - area.minY - 6)
        setFrame(NSRect(x: round(x), y: top - height, width: width, height: height), display: false)
        scroll.frame = NSRect(x: 0, y: header, width: width, height: height - header - footer)
        list.frame = NSRect(x: 0, y: 0, width: width, height: body)

        let title = NSTextField(labelWithString: appName)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .labelColor
        title.sizeToFit()
        title.frame.origin = NSPoint(x: 16, y: round((header + 2 - title.frame.height) / 2))
        chrome.addSubview(title)
        let rule = NSBox(frame: NSRect(x: 0, y: height - footer + 4, width: width, height: 1))
        rule.boxType = .separator
        chrome.addSubview(rule)

        // Only the list scrolls. Keep the settings gear and window action within reach.
        var y: CGFloat = 0
        for (i, command) in entries {
            let kind = MenuButton.kind(of: command)
            let frame: NSRect
            switch kind {
            case .settings: frame = NSRect(x: width - 39, y: 8, width: 28, height: 28)
            case .overview: frame = NSRect(x: 6, y: height - 36, width: width - 80, height: 30)
            case .quit: frame = NSRect(x: width - 70, y: height - 36, width: 64, height: 30)
            case .entry:
                frame = NSRect(x: 6, y: y, width: width - 12, height: rowHeight)
                y += rowHeight
            }
            let button = MenuButton(command, kind: kind, frame: frame)
            button.tag = i
            button.target = self
            button.action = #selector(chosen(_:))
            button.hover = { [weak self] inside in
                guard let self, !self.trackingSettings else { return }
                if inside { self.select(i) } else if self.selection == i { self.select(nil) }
            }
            (kind == .entry ? list : chrome).addSubview(button)
            buttons[i] = button
        }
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
        let keys = buttons.values.filter(\.isEnabled)
            .sorted { ($0.kind.rawValue, $0.tag) < ($1.kind.rawValue, $1.tag) }.map(\.tag)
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if superview is NSVisualEffectView {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                superview?.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
            }
        }
    }
}

private final class MenuSymbol: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MenuButton: NSButton {
    enum Kind: Int { case entry, overview, quit, settings }

    static func kind(of item: NSMenuItem) -> Kind {
        if item.submenu != nil { return .settings }
        if item.keyEquivalentModifierMask == .command {
            if item.keyEquivalent == "a" { return .overview }
            if item.keyEquivalent == "q" { return .quit }
        }
        return .entry
    }

    let kind: Kind
    let command: NSMenuItem
    var hover: ((Bool) -> Void)?
    var selected = false { didSet { needsDisplay = true } }

    init(_ item: NSMenuItem, kind: Kind, frame: NSRect) {
        self.kind = kind
        command = item
        super.init(frame: frame)
        isBordered = false
        let symbol: String?
        switch kind {
        case .settings: symbol = "gearshape"
        case .overview: symbol = "square.grid.2x2"
        case .quit: symbol = "power"
        case .entry: symbol = nil
        }
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let icon = MenuSymbol(image: image)
            icon.setAccessibilityElement(false)
            let size: CGFloat = kind == .settings ? 17 : 14
            icon.frame = NSRect(x: round(kind == .settings ? (frame.width - size) / 2 : 10),
                                y: round((frame.height - size) / 2), width: size, height: size)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.contentTintColor = .labelColor.withAlphaComponent(0.72)
            addSubview(icon)
        }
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
        toolTip = command.keyEquivalentModifierMask == .command && !command.keyEquivalent.isEmpty
            ? label + "  ⌘" + command.keyEquivalent.uppercased() : label
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.08).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 9, yRadius: 9).fill()
        }
        let right = bounds.maxX - 11
        let primary: NSColor = isEnabled ? .labelColor : .secondaryLabelColor
        let muted = NSColor.secondaryLabelColor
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
        switch kind {
        case .settings: return
        case .overview, .quit:
            let text = kind == .quit ? L("退出", "Quit") : command.title
            label(text, .systemFont(ofSize: 12), primary, x: 30, max: bounds.width - 33)
            return
        case .entry: break
        }
        if let row = command.representedObject as? Row {
            let icon = MenuStyle.iconSize
            command.image?.draw(in: CGRect(x: 10, y: bounds.midY - icon/2, width: icon, height: icon), from: .zero,
                                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let x = 10 + icon + 7
            let space = right - x - MenuStyle.gapWidth - 20
            let need = ceil((row.detail as NSString).size(withAttributes: [.font: MenuStyle.detailFont]).width) + 1
            let width = label(row.title, MenuStyle.nameFont, primary, x: x, max: space - min(need, space * 0.64))
            let light = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
            let detail: NSColor
            switch row.status {
            case .needsApproval where light: detail = NSColor(srgbRed: 0.51, green: 0.36, blue: 0, alpha: 1)
            case .done where light: detail = NSColor(srgbRed: 0.06, green: 0.46, blue: 0.21, alpha: 1)
            case .needsYou where light, .maybeWaiting where light: detail = NSColor(srgbRed: 0.67, green: 0.30, blue: 0, alpha: 1)
            default: detail = row.status.color ?? muted
            }
            label(row.detail, MenuStyle.detailFont, detail, x: x + width + MenuStyle.gapWidth, max: space - width)
        } else {
            let x: CGFloat = command.image == nil ? 11 : 33
            command.image?.draw(in: CGRect(x: 11, y: bounds.midY-8, width: 16, height: 16), from: .zero,
                                operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let reserve: CGFloat = command.keyEquivalent.isEmpty && command.submenu == nil ? 0 : 36
            label(command.title, MenuStyle.nameFont, primary, x: x, max: right - x - reserve)
        }
        if !command.keyEquivalent.isEmpty {
            label(command.keyEquivalent, .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                  muted, x: right, max: 20, trailing: true)
        }
    }
}
