import AppKit

/// Shared by first-time setup and the read-only guide beneath the Codex switch.
enum CodexHookGuide {
    static let settings = URL(string: "codex://settings")!

    static var desktop: URL? {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: settings),
              Bundle(url: app)?.bundleIdentifier == "com.openai.codex" else { return nil }
        return app
    }

    static func show(_ hooks: HookInstaller, notes: [String] = []) {
        // Read event metadata only when opening the guide, never on a menu refresh.
        let last = HookStore(home: NSHomeDirectory()).latest(.codex)?.at
        let app = desktop
        let alert = makeAlert(hooks, last: last, hasDesktop: app != nil, notes: notes)
        let result = alert.runModal()
        if result == .alertFirstButtonReturn, let app {
            NSWorkspace.shared.open([settings], withApplicationAt: app, configuration: .init()) { _, error in
                if let error { DispatchQueue.main.async { NSAlert(error: error).runModal() } }
            }
        } else if result == (app == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("/hooks", forType: .string)
        }
    }

    static func makeAlert(_ hooks: HookInstaller, last: Date?, hasDesktop: Bool, notes: [String]) -> NSAlert {
        let alert = NSAlert()
        let text: String
        if let review = hooks.codexReview {
            alert.messageText = L("在 Codex 中审核 Mochi 的 Hook", "Review Mochi’s hooks in Codex")
            let steps = hasDesktop
                ? L("在桌面版打开「设置 → Hooks」，\n或在 Codex CLI 中输入 /hooks。",
                    "Open Settings → Hooks in the desktop app\nor type /hooks in the Codex CLI.")
                : L("在 Codex CLI 中输入 /hooks。", "Type /hooks in the Codex CLI.")
            text = steps + "\n\n" + L("逐项核对，只信任与下方命令一致的 Hook。",
                                       "Only trust hooks that match the command below.")
            alert.accessoryView = details(review, path: hooks.shortPath, last: last)
        } else {
            alert.messageText = L("请先检查 Codex 配置", "Check your Codex configuration")
            text = L("Mochi 无法确认三条命令都指向当前应用。请先不要授权，检查 \(hooks.shortPath) 后再试。",
                     "Mochi couldn’t verify all three commands for this copy of the app. Check \(hooks.shortPath) before trusting any hooks.")
        }
        alert.informativeText = ([text] + notes).joined(separator: "\n\n")
        if hasDesktop { alert.addButton(withTitle: L("打开 Codex 设置", "Open Codex Settings")) }
        alert.addButton(withTitle: L("复制 /hooks", "Copy /hooks"))
        alert.addButton(withTitle: L("关闭", "Close")).keyEquivalent = "\u{1b}"
        return alert
    }

    private static func details(_ review: HookInstaller.CodexReview, path: String, last: Date?) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        let width: CGFloat = 332
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        @discardableResult
        func label(_ text: String, font: NSFont = .systemFont(ofSize: 12), secondary: Bool = false) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = font
            field.textColor = secondary ? .secondaryLabelColor : .labelColor
            field.preferredMaxLayoutWidth = width
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(field)
            return field
        }

        let labels = ["UserPromptSubmit": L("开始运行", "Task started"),
                      "PermissionRequest": L("请求批准", "Approval requested"),
                      "Stop": L("运行结束", "Task finished")]
        for event in review.events {
            let name = NSTextField(labelWithString: event)
            name.font = mono
            let meaning = NSTextField(labelWithString: labels[event] ?? "")
            meaning.font = .systemFont(ofSize: 12)
            let row = NSStackView(views: [name, meaning])
            row.distribution = .equalSpacing
            row.widthAnchor.constraint(equalToConstant: width).isActive = true
            stack.addArrangedSubview(row)
        }
        if let row = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: row) }
        label(path, secondary: true)
        let command = label(review.commands.joined(separator: "\n"), font: mono)
        command.isSelectable = true
        if review.usesPal {
            label(L("已确认 Pal.app 指向当前的 Mochi。", "Verified that Pal.app points to this copy of Mochi."), secondary: true)
        }
        if let row = stack.arrangedSubviews.last { stack.setCustomSpacing(12, after: row) }
        if let last {
            let time = DateFormatter.localizedString(from: last, dateStyle: .short, timeStyle: .medium)
            label(L("上次收到 Codex 回调  \(time)", "Last Codex hook received  \(time)"), secondary: true)
        } else {
            label(L("暂无回调记录。审核后，在新会话中发一条消息，再打开指南查看接收时间。",
                    "No hook events on record. After review, send a message in a new chat and reopen this guide to check for an event."), secondary: true)
        }
        stack.setFrameSize(stack.fittingSize)
        return stack
    }
}
