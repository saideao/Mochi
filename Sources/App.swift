import AppKit
import ServiceManagement

let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
let appName = "Mochi"
func L(_ zh: String, _ en: String) -> String { chinese ? zh : en }

extension Status {
    var color: NSColor? {
        switch self {
        case .needsApproval: return .systemYellow
        case .needsYou, .maybeWaiting: return .systemOrange
        case .working: return .systemBlue
        case .done: return .systemGreen
        case .idle: return nil
        }
    }

    /// Mochi's face in the menu bar.
    var face: String {
        switch self {
        case .needsApproval, .needsYou: return "mochiMenuAsking"
        case .maybeWaiting: return "mochiMenuMaybe"
        case .working: return "mochiMenuWorking"
        case .done: return "mochiMenuDone"
        case .idle: return "mochiMenu"
        }
    }

    // Yellow needs more contrast on the light menu background.
    var detailColor: NSColor {
        guard self == .needsApproval else { return color ?? .secondaryLabelColor }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? .systemYellow : NSColor(srgbRed: 0.49, green: 0.36, blue: 0, alpha: 1)
        }
    }

    /// A guess is a ring, a fact is a dot.
    func drawDot(in rect: NSRect) {
        guard let color else { return }
        if self == .maybeWaiting {
            color.setStroke()
            let line = rect.width * 0.24
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: line / 2, dy: line / 2))
            ring.lineWidth = line
            ring.stroke()
        } else {
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    var label: String {
        switch self {
        case .needsApproval: return L("等你批准", "Needs approval")
        case .needsYou: return L("等你回答", "Needs you")
        case .maybeWaiting: return L("可能在等你", "May need you")
        case .working: return L("运行中", "Working")
        case .done: return L("已完成", "Done")
        case .idle: return L("空闲", "Idle")
        }
    }
}

/// One line in the menu: an app, or an agent running inside a terminal.
struct Row {
    var app: NSRunningApplication
    var pid: Int32             // of the app, or of the agent in it
    var title: String
    var detail: String
    var states: [Status]
    var status: Status { states.max() ?? .idle }
}

/// Apps shown without being asked. Anything else can be ticked in "Choose Apps".
enum KnownApps {
    static let ids: Set<String> = [
        "com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat",
        "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.google.antigravity",
        "com.deepseek.harness", "com.deepseek.dsh", "com.meta.endo", "com.tencent.workbuddy.mac", OrcaActivity.bundleID,
    ]
    static let names: Set<String> = ["claude", "codex", "chatgpt", "cursor", "windsurf", "antigravity", "deepseek", "deepseek harness",
                                    "workbuddy", "opencode", "muse", "muse code"]

    static func shows(_ app: NSRunningApplication, choices: [String: Bool] = KnownApps.choices) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        if let choice = choices[id] { return choice }
        return ids.contains(id) || names.contains((app.localizedName ?? "").lowercased())
    }

    static var choices: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: "apps") as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "apps") }
    }
}

final class Shelf: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let queue = DispatchQueue(label: "scan", qos: .userInitiated)
    private let reader = SessionReader(home: NSHomeDirectory(), environment: ProcessInfo.processInfo.environment)
    private let started = Date()
    private var timer: Timer?
    private var watcher: Watcher?
    private var signal: HookSignal?
    private lazy var live = WriteMonitor { [weak self] path in self?.filesChanged([path]) }
    private var fileUpdateScheduled = false
    private var awake: NSObjectProtocol?
    private var history: [String] = []       // for "Copy Diagnostics"
    private var scanTime: TimeInterval = 0
    private var lastDiscovery = Date.distantPast
    private var lastAppList = Date.distantPast
    private var ordinaryApps: [NSRunningApplication] = []
    private var findingHistory = false
    private var repeatDiscovery = false
    private var batches = HistoryBatches()
    private var lastProcesses = Date.distantPast
    private var lastClock = Date.distantPast
    private var pendingPaths = Set<String>()
    private var fullScan = false
    private var pendingProcesses = false
    private var lastUnplaced = Set<String>()
    private var scanning = false
    private var waiting = false
    private lazy var orca = OrcaMonitor { [weak self] in self?.rebuild() }
    private var openMenu: NSMenu?
    private var menuRows: [Row] = []
    private var board = Board(sessions: [], processes: [])
    private var processes: [AgentProcess] = []
    private var lastSeen: [String: Date] = [:]
    private var rows: [Row] = []
    private var drawn = ""
    #if MOCHI_SPARKLE
    private var updates: Updates?
    #endif
    private lazy var overview = Overview { [weak self] in self?.bringForward($0) }

    private let slot: CGFloat = 24
    private var expanded: Bool {
        get { UserDefaults.standard.bool(forKey: "expanded") }
        set { UserDefaults.standard.set(newValue, forKey: "expanded") }
    }

    private func installer(_ agent: Agent) -> HookInstaller {
        HookInstaller(agent: agent, home: NSHomeDirectory(), program: Bundle.main.executablePath ?? CommandLine.arguments[0],
                      environment: ProcessInfo.processInfo.environment)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Test builds must never redirect an installed copy's hooks into a build folder.
        let location = Bundle.main.bundleURL.standardizedFileURL.path
        let installed = [NSHomeDirectory() + "/Applications/Mochi.app", "/Applications/Mochi.app"]
        if installed.contains(where: { $0.caseInsensitiveCompare(location) == .orderedSame }) {
            #if MOCHI_SPARKLE
            let updater = Updates()
            updates = updater
            updater.start()
            #endif
            OldName.move(environment: ProcessInfo.processInfo.environment)
            for agent in Agent.allCases {
                HookStore(home: NSHomeDirectory()).forget(agent, olderThan: 24 * 3600)
                let hooks = installer(agent)
                if hooks.isOn, !hooks.isCurrent {
                    do { try hooks.turnOn() }
                    catch { history.append("  " + agent.title + ": hook unchanged (check configuration)") }
                }
            }
        }
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
        // macOS slows down an app that has no window, and then a status would come late.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Showing live status")
        scheduleTick(busy: false)
        watcher = Watcher(reader.folders) { [weak self] in self?.filesChanged($0) }
        fullScan = true
        refresh()
    }

    // MARK: Reading

    @objc private func workspaceChanged(_ event: Notification) {
        if event.name == NSWorkspace.didActivateApplicationNotification {
            look()
        } else {
            refresh()
        }
    }

    private func refresh() {
        lastAppList = Date()
        if signal == nil {
            signal = HookSignal(folder: reader.hookFolder) { [weak self] path in
                guard let self else { return }
                self.pendingPaths.insert(path)
                self.look()
            }
        }
        ordinaryApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }
        pendingProcesses = true
        look()
    }

    // Discovery has its own backlog. Sending thousands of recovered paths
    // through the bounded live event buffer would trigger another full scan.
    private func discoverHistory() {
        guard !findingHistory else { repeatDiscovery = true; return }
        findingHistory = true
        DispatchQueue.global(qos: .utility).async { [reader] in
            reader.findHistory { paths in
                DispatchQueue.main.async {
                    self.batches.append(paths)
                    if !self.scanning { self.look() }
                }
            }
            DispatchQueue.main.async {
                self.findingHistory = false
                if self.repeatDiscovery {
                    self.repeatDiscovery = false
                    self.discoverHistory()
                }
            }
        }
    }

    // Coalesce bursts without waiting for the agent to close its log file.
    private func filesChanged(_ paths: [String]?) {
        if let paths, pendingPaths.count + paths.count < 512 {
            pendingPaths.formUnion(paths)
        } else {
            fullScan = true
        }
        guard !fileUpdateScheduled else { return }
        fileUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            guard let self else { return }
            self.fileUpdateScheduled = false
            if self.fullScan || !self.pendingPaths.isEmpty { self.look() }
        }
    }

    private func scheduleTick(busy: Bool) {
        // Socket notifications and write monitors handle the fast path.
        let delay: TimeInterval = busy ? 1 : 3
        let timer = Timer(timeInterval: delay, target: self, selector: #selector(tick), userInfo: nil, repeats: false)
        timer.tolerance = busy ? 0.04 : 0.15
        timer.fireDate = Date(timeIntervalSinceNow: delay)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func tick() {
        let now = Date()
        let busy = rows.contains { $0.states.contains(.working) || $0.status >= .maybeWaiting }
        scheduleTick(busy: busy)
        if now.timeIntervalSince(lastDiscovery) >= 3600 { fullScan = true }
        if now.timeIntervalSince(lastAppList) >= 60 { return refresh() }
        if now.timeIntervalSince(lastProcesses) >= (busy ? 8 : 15) { pendingProcesses = true }
        look()
    }

    /// Deliver file events immediately. Merge changes arriving during a scan;
    /// keep process discovery, file parsing and UI work off each other's hot paths.
    private func look() {
        let now = Date()
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { lastSeen[front] = now }
        guard !scanning else { waiting = true; return }
        let refreshProcesses = pendingProcesses
        let discover = fullScan
        let history = pendingPaths.isEmpty && !discover ? batches.next() : []
        let clock = now.timeIntervalSince(lastClock) >= 1
        waiting = false
        pendingProcesses = false
        fullScan = false
        let paths = pendingPaths.filter { !reader.needsDiscovery($0) }
        let reconcile = discover || paths.count != pendingPaths.count
        pendingPaths.removeAll(keepingCapacity: true)
        if clock { lastClock = now }
        if discover { lastDiscovery = now }
        if reconcile { discoverHistory() }
        if refreshProcesses { lastProcesses = now }
        if clock || refreshProcesses { updateOrca(now: now) }
        scanning = true
        var apps: [Int32: String] = [:]
        if refreshProcesses { for app in ordinaryApps { apps[app.processIdentifier] = app.bundleIdentifier } }
        let known = processes
        queue.async { [reader, apps] in
            let began = Date()
            var changes = (paths.isEmpty && history.isEmpty) || discover || clock ? reader.changedPaths() : []
            if discover { changes.append(reader.hookFolder) }
            changes += paths
            changes += history
            let scan = discover || refreshProcesses || clock || !changes.isEmpty
            let processes = refreshProcesses ? Processes.agents(apps: apps) : known
            let board = scan ? Board(sessions: reader.scan(changedPaths: changes), processes: processes) : nil
            let watch = scan ? reader.livePaths() : []
            let duration = Date().timeIntervalSince(began)
            DispatchQueue.main.async {
                self.scanning = false
                if let board {
                    self.live.follow(watch)
                    let changed = board != self.board
                    if changed { self.note(board) }
                    self.scanTime = duration
                    self.processes = processes
                    self.board = board
                    let unplaced = Set(board.homeless.filter { $0.status != .idle && $0.status != .done }.map(\.id))
                    if !refreshProcesses && !unplaced.isSubset(of: self.lastUnplaced) {
                        self.pendingProcesses = true
                        self.waiting = true
                    }
                    self.lastUnplaced = unplaced
                    if changed || clock || refreshProcesses { self.rebuild() }
                }
                if self.waiting || !self.batches.isEmpty { self.look() }
            }
        }
    }

    /// Remembers each change of status and how long after it happened it was noticed.
    private func note(_ new: Board) {
        let now = Date(), old = Dictionary(board.all.map { ($0.agent.rawValue + $0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
        for s in new.all where !old.isEmpty && old[s.agent.rawValue + s.id] != s.status {
            let clock = DateFormatter.localizedString(from: now, dateStyle: .none, timeStyle: .medium)
            history.append("  \(clock) \(s.agent.title): \(s.status), \(String(format: "%.1f", now.timeIntervalSince(s.since)))s after")
        }
        history = history.suffix(20)
    }

    private func rebuild() {
        let apps = ordinaryApps
        let choices = KnownApps.choices
        let native = choices[OrcaActivity.bundleID] == false ? [] : orca.activities ?? []
        let nativeIDs = Set(native.compactMap(\.providerID))
        var rows: [Row] = []
        for app in apps where KnownApps.shows(app, choices: choices) && !app.isTerminated {
            guard let id = app.bundleIdentifier else { continue }
            let name = id == "com.openai.codex" ? "Codex" : app.localizedName ?? id
            let sessions = (board.apps[id] ?? []) + board.unplaced.filter { $0.agent.owns(app: id, name: name) }
            let seen = lastSeen[id] ?? started
            let opened = app.launchDate ?? .distantPast
            var shown = sessions.filter {
                !nativeIDs.contains($0.id) && ($0.agent.hasFiles || $0.since >= opened)
            }.map { $0.shown(lastSeen: seen) }
            if id == OrcaActivity.bundleID, !native.isEmpty {
                // A native Orca chat can also run a regular agent hook. Count
                // each underlying turn once; keep unrelated terminal sessions.
                shown += OrcaActivity.merged(native, reports: board.all, lastSeen: seen)
            }
            rows.append(Row(app: app, pid: app.processIdentifier, title: name, detail: shown.isEmpty ? L("已打开", "Open") : summary(shown), states: shown))
        }
        for p in processes where p.host != Board.desktop[p.agent] {
            guard let app = apps.first(where: { $0.bundleIdentifier == p.host }), choices[p.host] != false else { continue }
            let all = board.sessions(for: p.pid)
            let sessions = all.filter { !nativeIDs.contains($0.id) }
            if sessions.isEmpty && (!all.isEmpty || (p.host == OrcaActivity.bundleID && !native.isEmpty)) { continue }
            guard let folder = p.cwd == "/" ? sessions.first?.cwd : p.cwd else { continue }
            rows.append(row(app, p.agent, p.pid, folder: folder, sessions))
        }
        // Agents that reported from a terminal but don't run under a name we know.
        var listed = Set(rows.map(\.pid))
        for (host, sessions) in board.apps.sorted(by: { $0.key < $1.key }) {
            guard let app = apps.first(where: { $0.bundleIdentifier == host }), !KnownApps.shows(app, choices: choices), choices[host] != false else { continue }
            let sessions = sessions.filter { !nativeIDs.contains($0.id) }
            for s in sessions where Board.desktop[s.agent] != host {
                guard let pid = s.pid, Processes.isRunning(pid), listed.insert(pid).inserted else { continue }
                rows.append(row(app, s.agent, pid, folder: s.cwd, sessions.filter { $0.pid == pid }))
            }
        }
        self.rows = rows
        draw()
        if let openMenu { showRows(in: openMenu) }
    }

    private func row(_ app: NSRunningApplication, _ agent: Agent, _ pid: Int32, folder: String, _ sessions: [Session]) -> Row {
        let seen = app.bundleIdentifier.flatMap { lastSeen[$0] } ?? started
        let states = sessions.map { $0.shown(lastSeen: seen) }
        let name = (folder as NSString).lastPathComponent
        return Row(app: app, pid: pid, title: name.isEmpty ? (app.localizedName ?? agent.title) : name,
                   detail: "\(agent.title) · \(states.isEmpty ? L("已打开", "Open") : summary(states))", states: states)
    }

    private func summary(_ all: [Status]) -> String {
        let parts = [Status.needsApproval, .needsYou, .maybeWaiting, .working, .done].compactMap { s -> String? in
            let n = all.filter { $0 == s }.count
            return n == 0 ? nil : n == 1 ? s.label : "\(s.label) \(n)"
        }
        return parts.isEmpty ? Status.idle.label : parts.joined(separator: " · ")
    }

    // MARK: Menu bar

    private func draw() {
        guard let button = item.button else { return }
        let key = "\(expanded)|" + rows.map { "\($0.pid)-\($0.app.processIdentifier)\($0.title)\($0.detail)" }.joined(separator: "|")
        guard key != drawn else { return }
        drawn = key
        button.toolTip = rows.map { "\($0.title): \($0.detail)" }.joined(separator: "\n")
        button.attributedTitle = NSAttributedString(string: "")
        if expanded, !rows.isEmpty {
            button.image = strip()
            button.imagePosition = .imageOnly
            return
        }
        // Only what matters most.
        let top = rows.map(\.status).max() ?? .idle
        let symbol = NSImage(named: top.face) ?? NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        symbol?.accessibilityDescription = "\(appName), \(top.label)"
        symbol?.isTemplate = true
        button.image = symbol
        button.imagePosition = .imageLeading
        // What wants a look, then what is still running. The menu has the rest.
        let text = NSMutableAttributedString()
        for (status, count) in Status.badges(rows.flatMap(\.states)) {
            guard let color = status.color else { continue }
            text.append(NSAttributedString(string: status == .maybeWaiting ? " ○" : " ●", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: 9)]))
            text.append(NSAttributedString(string: "\(count)", attributes: [.font: NSFont.menuBarFont(ofSize: 0)]))
        }
        button.attributedTitle = text
    }

    /// The icons side by side, each with its status dot.
    private func strip() -> NSImage {
        let icons = rows.map { icon($0, size: 18) }
        let slot = self.slot
        return NSImage(size: NSSize(width: slot * CGFloat(icons.count), height: 22), flipped: false) { _ in
            for (i, image) in icons.enumerated() {
                image.draw(in: NSRect(x: slot * CGFloat(i) + 3, y: 2, width: 18, height: 18))
            }
            return true
        }
    }

    private func icon(_ row: Row, size: CGFloat) -> NSImage {
        let base = row.app.icon
        let status = row.status
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            base?.draw(in: rect)
            if status.color != nil {
                let d = size * 0.42
                let dot = NSRect(x: size - d, y: 0, width: d, height: d)
                NSColor.white.setFill()
                NSBezierPath(ovalIn: dot).fill()
                status.drawDot(in: dot.insetBy(dx: 1, dy: 1))
            }
            return true
        }
    }

    @MainActor @objc private func clicked() {
        guard let button = item.button else { return }
        let event = NSApp.currentEvent
        let plain = event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) != true
        if expanded, plain, let event, !event.modifierFlags.contains(.option), let image = button.image {
            let x = button.convert(event.locationInWindow, from: nil).x - (button.bounds.width - image.size.width) / 2
            let i = Int((x / slot).rounded(.down))
            if rows.indices.contains(i) { return bringForward(rows[i].app) }
        }
        if plain, event?.modifierFlags.contains(.option) == true || (clickForOverview && !expanded) { return showOverview() }
        let menu = makeMenu()
        menu.delegate = self
        openMenu = menu
        item.menu = menu
        button.performClick(nil)
    }

    func menuDidClose(_ menu: NSMenu) {
        openMenu = nil
        // Without a menu, the next click reaches clicked() again.
        DispatchQueue.main.async { self.item.menu = nil }
    }

    /// Opening an app that is running does what its Dock icon does. It needs no permission.
    private func bringForward(_ app: NSRunningApplication) {
        guard !app.isTerminated else { return }
        if app.isHidden { app.unhide() }
        if app.activate(options: [.activateIgnoringOtherApps]) { return }
        guard let url = app.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
    }

    // MARK: Overview

    private var clickForOverview: Bool {
        get { UserDefaults.standard.bool(forKey: "clickForOverview") }
        set { UserDefaults.standard.set(newValue, forKey: "clickForOverview") }
    }

    @objc private func showOverview() {
        var sources: [Overview.Source] = []
        for row in sortedRows where !sources.contains(where: { $0.app == row.app }) {
            let own = sortedRows.filter { $0.app == row.app }
            let name = row.app.bundleIdentifier == "com.openai.codex" ? "Codex" : row.app.localizedName ?? row.title
            let states = own.flatMap(\.states)
            let fallback = (name + " · " + (states.isEmpty ? L("已打开", "Open") : summary(states)), states.max() ?? .idle)
            sources.append(.init(app: row.app) { windowTitle in
                let match = WindowMatch.index(title: windowTitle, names: own.map(\.title))
                guard let i = match ?? (own.count == 1 ? 0 : nil) else { return fallback }
                let r = own[i]
                let label = r.title == name ? "\(name) · \(r.detail)" : "\(name) · \(r.title) · \(r.detail)"
                return (label, r.status)
            })
        }
        overview.toggle(sources)
    }

    // MARK: Menu

    /// The most urgent first, otherwise in the order they were opened.
    private var sortedRows: [Row] {
        rows.enumerated().sorted { ($1.element.status, $0.offset) < ($0.element.status, $1.offset) }.map(\.element)
    }

    @MainActor private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        fillRows(menu)
        menu.addItem(.separator())
        add(menu, L("铺开全部窗口", "Show All Windows"), #selector(showOverview), key: "a")
        #if MOCHI_SPARKLE
        updates?.addReminder(to: menu)
        #endif
        let more = NSMenuItem(title: L("设置", "Settings"), action: nil, keyEquivalent: "")
        more.submenu = makeSettings()
        menu.addItem(more)
        add(menu, L("退出 \(appName)", "Quit \(appName)"), #selector(quit), key: "q")
        return menu
    }

    /// Marks the items that stand for agents.
    private static let rowTag = 1

    private func fillRows(_ menu: NSMenu) {
        for old in menu.items where old.tag == Self.rowTag { menu.removeItem(old) }
        menuRows = sortedRows
        var items: [NSMenuItem] = []
        for (i, row) in menuRows.enumerated() {
            let entry = NSMenuItem(title: row.title, action: #selector(open(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            entry.keyEquivalentModifierMask = []
            entry.target = self
            entry.representedObject = row.app
            write(row, to: entry)
            items.append(entry)
        }
        if items.isEmpty { items = [NSMenuItem(title: L("没有打开的 agent", "No agents open"), action: nil, keyEquivalent: "")] }
        for (i, entry) in items.enumerated() {
            entry.tag = Self.rowTag
            menu.insertItem(entry, at: i)
        }
    }

    /// Keeps an open menu current. Rows stay where they are, so that none moves away from under the pointer.
    private func showRows(in menu: NSMenu) {
        guard rows.map(\.pid).sorted() == menuRows.map(\.pid).sorted() else { return fillRows(menu) }
        let entries = menu.items.filter { $0.tag == Self.rowTag }
        for (i, old) in menuRows.enumerated() {
            guard let new = rows.first(where: { $0.pid == old.pid }), new.detail != old.detail || new.title != old.title || new.status != old.status else { continue }
            menuRows[i] = new
            write(new, to: entries[i])
        }
    }

    private func write(_ row: Row, to entry: NSMenuItem) {
        entry.image = icon(row, size: 22)
        let text = NSMutableAttributedString(string: row.title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        text.append(NSAttributedString(string: "   " + row.detail, attributes: [
            .font: NSFont.menuFont(ofSize: 11), .foregroundColor: row.status.detailColor,
        ]))
        entry.attributedTitle = text
    }

    @MainActor private func makeSettings() -> NSMenu {
        let menu = NSMenu()
        let choose = NSMenuItem(title: L("选择要收纳的应用", "Choose Apps"), action: nil, keyEquivalent: "")
        let list = NSMenu()
        for app in ordinaryApps.sorted(by: { ($0.localizedName ?? "") < ($1.localizedName ?? "") }) {
            let entry = add(list, app.localizedName ?? app.bundleIdentifier ?? "?", #selector(toggleApp(_:)))
            entry.representedObject = app
            entry.state = KnownApps.shows(app) ? .on : .off
        }
        choose.submenu = list
        menu.addItem(choose)
        let precise = NSMenuItem(title: L("更准的状态", "More Accurate Status"), action: nil, keyEquivalent: "")
        let agents = NSMenu()
        let present = Agent.allCases.filter { installer($0).isPresent }
        var hasDisabled = false
        for agent in present {
            let entry = add(agents, agent.title, #selector(toggleHooks(_:)))
            entry.representedObject = agent.rawValue
            entry.state = installer(agent).isOn ? .on : .off
            if entry.state == .off { hasDisabled = true }
            if agent == .codex && entry.state == .on {
                entry.toolTip = L("已写入配置。点此关闭 Hook，授权步骤见下方指南。", "Configured. Click to turn off hooks. See the guide below for review steps.")
                add(agents, L("Codex 授权指南…", "Codex Hook Guide…"), #selector(showCodexGuide)).indentationLevel = 1
            }
        }
        if hasDisabled {
            agents.addItem(.separator())
            add(agents, L("开启全部 Hook…", "Turn On All Hooks…"), #selector(turnOnAllHooks))
        }
        if orca.nativeStatus || ordinaryApps.contains(where: { $0.bundleIdentifier == OrcaActivity.bundleID })
            || NSWorkspace.shared.urlForApplication(withBundleIdentifier: OrcaActivity.bundleID) != nil {
            if agents.numberOfItems > 0 { agents.addItem(.separator()) }
            let item = add(agents, L("Orca 原生状态", "Orca Native Status"), #selector(toggleOrcaNative))
            item.state = orca.nativeStatus ? .on : .off
            item.toolTip = L("开启后，额外只读查询 Orca 的本地状态库。关闭后仍接收 agent 的 Hook。",
                             "Also read local status from Orca’s database. Agent hooks work with this off.")
        }
        precise.submenu = agents
        menu.addItem(precise)
        menu.addItem(.separator())
        add(menu, L("点图标直接铺开窗口", "Click Icon to Show Windows"), #selector(toggleClick)).state = clickForOverview ? .on : .off
        add(menu, L("在状态栏展开图标", "Show Icons in Menu Bar"), #selector(toggleExpanded)).state = expanded ? .on : .off
        add(menu, L("登录时打开", "Open at Login"), #selector(toggleLogin)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        #if MOCHI_SPARKLE
        updates?.addSettings(to: menu)
        #endif
        menu.addItem(.separator())
        add(menu, L("复制诊断信息", "Copy Diagnostics"), #selector(copyDiagnostics))
        return menu
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        menu.addItem(entry)
        return entry
    }

    @objc private func open(_ sender: NSMenuItem) {
        if let app = sender.representedObject as? NSRunningApplication { bringForward(app) }
    }

    @objc private func toggleApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? NSRunningApplication, let id = app.bundleIdentifier else { return }
        KnownApps.choices[id] = !KnownApps.shows(app)
        if id == OrcaActivity.bundleID { updateOrca() }
        rebuild()
    }

    private func updateOrca(now: Date = Date()) {
        orca.update(visible: ordinaryApps.contains {
            $0.bundleIdentifier == OrcaActivity.bundleID && KnownApps.shows($0) && !$0.isTerminated
        }, now: now)
    }

    @objc private func toggleOrcaNative() {
        orca.nativeStatus.toggle()
        if orca.nativeStatus { updateOrca() }
        rebuild()
    }

    @objc private func toggleHooks(_ sender: NSMenuItem) {
        guard let agent = (sender.representedObject as? String).flatMap(Agent.init) else { return }
        guard installer(agent).isOn else { return turnOnHooks([agent]) }
        NSApp.activate(ignoringOtherApps: true)
        do {
            try installer(agent).turnOff()
            fullScan = true
            refresh()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func turnOnAllHooks() {
        turnOnHooks(Agent.allCases.filter { installer($0).isPresent && !installer($0).isOn })
    }

    @objc private func showCodexGuide() {
        NSApp.activate(ignoringOtherApps: true)
        CodexHookGuide.show(installer(.codex))
    }

    private func turnOnHooks(_ agents: [Agent]) {
        NSApp.activate(ignoringOtherApps: true)
        let names = agents.map(\.title).joined(separator: L("、", ", "))
        let files = agents.map { installer($0).shortPath }.joined(separator: "\n")
        let ask = NSAlert()
        ask.messageText = L("让 \(names) 主动告诉 \(appName) 状态？", "Let \(names) tell \(appName) what they are doing?")
        ask.informativeText = L(
            "会改动或新建这些文件，改动前先备份：\n\(files)\n\n加进去的内容只报告状态，不会替你批准，也不会拦截。随时可以在这里关掉。",
            "This changes or creates these files, and saves a copy before changing one:\n\(files)\n\nWhat it adds only reports the status and never approves or blocks anything. You can turn it off here.")
        ask.addButton(withTitle: L("开启", "Turn On"))
        ask.addButton(withTitle: L("取消", "Cancel"))
        guard ask.runModal() == .alertFirstButtonReturn else { return }

        var done: [Agent] = [], notes: [String] = []
        for agent in agents {
            do {
                try installer(agent).turnOn()
                done.append(agent)
            } catch {
                notes.append("\(agent.title): \(error.localizedDescription)")
            }
        }
        let restart = done.filter { !$0.hasFiles }.map(\.title)
        if !restart.isEmpty {
            notes.append(L("完全退出并重新打开：", "Quit and reopen: ") + restart.joined(separator: L("、", ", ")))
        }
        if done.contains(.codex) {
            return CodexHookGuide.show(installer(.codex), notes: notes)
        }
        guard !notes.isEmpty else { return }
        let next = NSAlert()
        next.messageText = L("还差一步", "One more step")
        next.informativeText = notes.joined(separator: "\n\n")
        next.runModal()
    }

    /// For finding out why a status is missing. It names no folders and holds nothing from a conversation.
    @objc private func copyDiagnostics() {
        let now = Date()
        func ago(_ date: Date) -> String { "\(Int(now.timeIntervalSince(date)))s ago" }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        var out = ["\(appName) \(version), macOS \(system.majorVersion).\(system.minorVersion)"]
        out.append("Apps:")
        for app in ordinaryApps where KnownApps.shows(app) {
            out.append("  \(app.localizedName ?? "?") [\(app.bundleIdentifier ?? "?")] opened \(app.launchDate.map(ago) ?? "?")")
        }
        out.append("Agents:")
        for agent in Agent.allCases {
            let hooks = installer(agent)
            let event = HookStore(home: NSHomeDirectory()).latest(agent).map { "\($0.kind.rawValue) \(ago($0.at)) from \($0.host ?? "unknown")" }
            let state = !hooks.isOn ? "off" : hooks.isCurrent ? "configured" : "outdated"
            out.append("  \(agent.title): \(hooks.isPresent ? "found" : "not found"), hook \(state), last report \(event ?? "none")")
            if agent == .codex && state == "configured" && event == nil {
                out.append("    No recent callback. Check trust in Codex /hooks or Settings → Hooks.")
            }
        }
        if orca.nativeStatus {
            out.append("Orca native: " + (orca.activities.map { "\($0.count) reports" } ?? "waiting or unavailable"))
        } else if ordinaryApps.contains(where: { $0.bundleIdentifier == OrcaActivity.bundleID }) {
            out.append("Orca native: off")
        }
        out.append("Commands:")
        out += processes.map { "  \($0.agent.title) in \($0.host)\(board.processes[$0.pid] == nil ? ", no session" : "")" }
        out.append("Sessions:")
        let placed = board.apps.flatMap { app, sessions in sessions.map { (app, $0) } }
            + board.processes.keys.flatMap { board.sessions(for: $0).map { ("command", $0) } } + board.unplaced.map { ("own app", $0) } + board.homeless.map { ("nowhere", $0) }
        out += placed.sorted { $0.1.since > $1.1.since }.prefix(20).map { "  \($1.agent.title): \($1.status) \(ago($1.since)), \($1.origin), in \($0)" }
        out.append("Changes (last look took \(Int(scanTime * 1000)) ms):")
        out += history
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(out.joined(separator: "\n"), forType: .string)
        NSApp.activate(ignoringOtherApps: true)
        let done = NSAlert()
        done.messageText = L("已复制", "Copied")
        done.informativeText = out.joined(separator: "\n")
        done.runModal()
    }

    @objc private func toggleClick() { clickForOverview.toggle() }

    @objc private func toggleExpanded() {
        expanded.toggle()
        draw()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

@main @MainActor
enum Main {
    private static let shelf = Shelf()      // the app holds its delegate weakly

    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count == 3, arguments[1] == "--hook" {
            // Run by an agent. The answer always means that it carries on as usual.
            guard let agent = Agent(rawValue: arguments[2]) else { return }
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let hooks = HookInstaller(agent: agent, home: NSHomeDirectory(), program: Bundle.main.executablePath ?? arguments[0],
                                      environment: ProcessInfo.processInfo.environment)
            hooks.recordIfEnabled(input: input) { Processes.caller() }
            print(agent.answer(input), terminator: "")
            return
        }
        let app = NSApplication.shared
        app.delegate = shelf
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
