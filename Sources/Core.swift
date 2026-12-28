import Foundation

// Which agent sessions exist and what each is doing, from files the agents already
// write. Everything here is read-only. No AppKit, so it can be tested on its own.

enum Status: Int, Comparable {
    /// From least to most worth your attention.
    case idle, working, done, maybeWaiting, needsYou, needsApproval
    static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
}

enum Agent: String, CaseIterable {
    case claude, codex, antigravity, deepseek, workbuddy, opencode, pi, muse, codebuddy, qwen, kimi

    // A separately bundled Claude Code runtime can sit between a hook
    // and the actual host (Claude Desktop, a terminal or an IDE).
    static let claudeRuntime = "com.anthropic.claude-code"

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .deepseek: return "DeepSeek"
        case .workbuddy: return "WorkBuddy"
        case .opencode: return "OpenCode"
        case .pi: return "Pi"
        case .muse: return "Muse Code"
        case .codebuddy: return "CodeBuddy CLI"
        case .qwen: return "Qwen Code"
        case .kimi: return "Kimi Code"
        }
    }

    /// Claude Code and Codex keep session files that say where each session runs. The others are
    /// placed by what a hook found, or go to the agent's own app.
    var hasFiles: Bool { self == .claude || self == .codex }

    /// The agent's own app, for a report that doesn't say where it came from.
    func owns(app id: String, name: String) -> Bool {
        switch self {
        case .claude: return id == "com.anthropic.claudefordesktop"
        case .codex: return id == "com.openai.codex"
        case .deepseek: return id == "com.deepseek.harness" || id == "com.deepseek.dsh" || name.lowercased().hasPrefix("deepseek")
        case .muse: return id != "com.meta.endo" && ["muse", "muse code"].contains(name.lowercased())
        default: return name.lowercased() == title.lowercased()
        }
    }
}

struct Session: Equatable {
    var agent: Agent
    var id: String
    var folderKey: String      // see folderKey(_:)
    var status: Status
    var since: Date
    var origin: Origin
    var prompt = false         // a permission prompt whose answer nothing will report
    var host: String?          // bundle ID of the app it runs in, when a hook found it
    var pid: Int32?
    var cwd = ""

    enum Origin { case desktop, editor, other, unknown }
}

/// An agent running as a command line process, and the app whose window it is in.
struct AgentProcess: Equatable {
    var agent: Agent
    var pid: Int32
    var cwd: String
    var host: String           // bundle ID
}

/// Claude names a project's folder after its path with everything but letters and
/// digits replaced. This is lossy, so prefer a recorded path whenever available.
func folderKey(_ path: String) -> String {
    String(path.unicodeScalars.map { s -> Character in
        let ok = (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || (s >= "0" && s <= "9")
        return ok ? Character(s) : "-"
    })
}

enum Transcript {
    /// A tool call unanswered for this long is probably a permission prompt. Prompts are
    /// not written to disk, and a long build looks the same, so this is only "maybe".
    static let quietToolCall: TimeInterval = 90
    /// How much longer than it said it would wait a command may take to answer.
    static let grace: TimeInterval = 4
    /// How long a session file that can't be read must be still before its turn counts as over.
    static let quietFile: TimeInterval = 30
    /// A turn with nothing written for this long was most likely cut off.
    static let abandoned: TimeInterval = 30 * 60

    /// `progress` is when a prompt, a tool result or the end of a turn was last written.
    /// Anything a hook reported before that is out of date.
    typealias Reading = (status: Status, since: Date, progress: Date)

    /// Keep only facts about the active turn. Timeouts are evaluated when drawing a
    /// snapshot, so an idle clock tick needs neither a file read nor a JSON parse.
    struct Turn {
        private struct Tool {
            var at: Date
            var question: Bool
            var wait: TimeInterval?
        }
        private var status: Status
        private var since: Date?
        private var progress = Date.distantPast
        private var calls: [String: Tool] = [:]
        private var steps: ArraySlice<Tool> = []
        private var quietTool = false
        var origin: Session.Origin = .unknown
        var cwd = ""

        init(truncated: Bool = false) { status = truncated ? .working : .idle }

        mutating func consume(_ d: [String: Any], agent: Agent, modified: Date) {
            switch agent {
            case .codex: codexEvent(d, modified)
            case .claude:
                guard d["isSidechain"] as? Bool != true else { return }
                if let entry = d["entrypoint"] as? String, !entry.isEmpty {
                    origin = entry.contains("desktop") ? .desktop : .other
                }
                if let path = d["cwd"] as? String, !path.isEmpty { cwd = path }
                guard let turn = claudeTurn(d) else { return }
                let at = date(d["timestamp"]) ?? modified
                status = turn.status
                quietTool = turn.pendingTool
                since = at
                if turn.progress { progress = at }
            case .antigravity: antigravityStep(d, modified)
            default: break
            }
        }

        private mutating func codexEvent(_ d: [String: Any], _ modified: Date) {
            guard let p = d["payload"] as? [String: Any], let type = p["type"] as? String else { return }
            switch type {
            case "task_started", "task_complete", "turn_aborted":
                status = type == "task_started" ? .working : .done
                calls.removeAll()
                progress = date(d["timestamp"]) ?? modified
                since = progress
            case "function_call_output", "custom_tool_call_output":
                if let id = p["call_id"] as? String { calls[id] = nil }
                progress = max(progress, date(d["timestamp"]) ?? modified)
            case "function_call", "custom_tool_call":
                guard let id = p["call_id"] as? String else { return }
                let name = p["name"] as? String ?? ""
                var wait: TimeInterval?
                if name == "exec_command", let arguments = p["arguments"] as? String,
                   let input = object(Data(arguments.utf8)), input["sandbox_permissions"] as? String == "require_escalated" {
                    wait = min((number(input["yield_time_ms"]) ?? 10_000) / 1000, 30)
                }
                calls[id] = Tool(at: date(d["timestamp"]) ?? modified, question: name.contains("request_user_input"), wait: wait)
            default: break
            }
        }

        /// One planner response, then a GENERIC step for each tool that returns.
        private mutating func antigravityStep(_ d: [String: Any], _ modified: Date) {
            guard let type = d["type"] as? String, !["SYSTEM_MESSAGE", "EPHEMERAL_MESSAGE", "CHECKPOINT"].contains(type) else { return }
            let at = date(d["created_at"]) ?? modified
            progress = at
            since = at
            status = .working
            if type == "GENERIC" {
                if !steps.isEmpty { steps.removeFirst() }
                return
            }
            steps = []
            if type == "ERROR_MESSAGE" { status = .done; return }
            guard type == "PLANNER_RESPONSE", d["status"] as? String != "RUNNING" else { return }
            let tools = d["tool_calls"] as? [[String: Any]] ?? []
            if tools.isEmpty { status = .done }
            steps = tools.map { call in
                let input = call["args"] as? [String: Any]
                let name = call["name"] as? String
                let flag = input?["BypassSandbox"]
                let asks = name == "run_command" && ((flag as? Bool) == true || (flag as? String)?.lowercased() == "true")
                return Tool(at: at, question: name == "ask_question",
                            wait: asks ? (number(input?["WaitMsBeforeAsync"]) ?? 10_000) / 1000 : nil)
            }[...]
        }

        func reading(modified: Date, now: Date) -> Reading {
            let began = since ?? (progress == .distantPast ? modified : progress)
            guard status == .working else { return (status, began, progress) }
            // A later parallel command must not cover up an unanswered question.
            if let question = calls.values.filter(\.question).max(by: { $0.at < $1.at }) {
                return (.needsYou, question.at, progress)
            }
            if steps.contains(where: \.question) { return (.needsYou, began, progress) }
            let pending = quietTool || !calls.isEmpty || !steps.isEmpty
            let wait = calls.values.compactMap(\.wait).min() ?? steps.compactMap(\.wait).max()
            let current = open(modified, now, pendingTool: pending, wait: wait)
            return (current, calls.values.map(\.at).max() ?? began, progress)
        }
    }

    private static func read(_ lines: [Data], agent: Agent, truncated: Bool = false, modified: Date, now: Date) -> Reading {
        var turn = Turn(truncated: truncated)
        for line in lines {
            if let d = object(line) { turn.consume(d, agent: agent, modified: modified) }
        }
        return turn.reading(modified: modified, now: now)
    }

    static func claude(_ lines: [Data], modified: Date, now: Date) -> Reading {
        read(lines, agent: .claude, modified: modified, now: now)
    }

    static func codex(_ lines: [Data], truncated: Bool, modified: Date, now: Date) -> Reading {
        read(lines, agent: .codex, truncated: truncated, modified: modified, now: now)
    }

    static func antigravity(_ lines: [Data], modified: Date, now: Date) -> Reading {
        read(lines, agent: .antigravity, modified: modified, now: now)
    }

    private static func claudeTurn(_ d: [String: Any]) -> (status: Status, progress: Bool, pendingTool: Bool)? {
        let message = d["message"] as? [String: Any]
        switch d["type"] as? String {
        case "system" where d["subtype"] as? String == "stop_hook_summary":
            return (.done, true, false)
        case "assistant":
            let parts = message?["content"] as? [[String: Any]] ?? []
            let tools = parts.filter { $0["type"] as? String == "tool_use" }.compactMap { $0["name"] as? String }
            if tools.contains("ExitPlanMode") { return (.needsApproval, false, false) }
            if tools.contains("AskUserQuestion") { return (.needsYou, false, false) }
            if !tools.isEmpty {
                let subagent = tools.contains { ["Task", "Agent"].contains($0) }
                return (.working, false, !subagent)
            }
            if ["end_turn", "stop_sequence", "max_tokens"].contains(message?["stop_reason"] as? String ?? "")
                || d["isApiErrorMessage"] as? Bool == true { return (.done, true, false) }
            return (.working, false, false)
        case "user":
            if d["isMeta"] as? Bool == true { return nil }
            if text(message?["content"]).contains("[Request interrupted by user") { return (.done, true, false) }
            return (.working, true, false)
        default:
            return nil
        }
    }

    /// `wait` is for a command that asks to leave the sandbox, and is how long it may run before the
    /// agent goes on without it. Nothing writes down the prompt itself, but an agent still silent
    /// after that time is waiting for an approval.
    private static func open(_ modified: Date, _ now: Date, pendingTool: Bool, wait: TimeInterval? = nil) -> Status {
        let quiet = now.timeIntervalSince(modified)
        if quiet > abandoned { return .idle }
        if let wait, quiet > wait + grace { return .needsApproval }
        return pendingTool && quiet > quietToolCall ? .maybeWaiting : .working
    }

    /// What a hook reported wins until the file shows that the session moved on.
    static func merge(_ file: Reading, _ hook: HookEvent?, agent: Agent, now: Date) -> (status: Status, since: Date, prompt: Bool) {
        guard let hook else { return (file.status, file.since, false) }
        // Claude reports every permission prompt, so a quiet tool call is only a slow one. A prompt
        // whose neighbour finished first looks answered, so after one the guess still stands.
        let quiet = file.status == .maybeWaiting && agent == .claude && ![.permission, .question].contains(hook.kind)
        let fromFile = (quiet ? Status.working : file.status, file.since, false)
        if file.progress > hook.at { return fromFile }
        switch hook.kind {
        case .permission: return (.needsApproval, hook.at, true)
        case .question: return (.needsYou, hook.at, true)
        case .done: return (.done, hook.at, false)
        case .working:
            // The prompt may not be in the file yet.
            return [.done, .idle].contains(file.status) && now.timeIntervalSince(hook.at) < abandoned ? (.working, hook.at, false) : fromFile
        }
    }

    /// A number, also when it is written as text.
    private static func number(_ any: Any?) -> Double? { any.flatMap { Double("\($0)") } }

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    private static func text(_ content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoWhole = ISO8601DateFormatter()

    static func date(_ any: Any?) -> Date? {
        guard let s = any as? String else { return nil }
        return iso.date(from: s) ?? isoWhole.date(from: s)
    }
}

/// Keeps only the facts needed for the menu. Full scans discover missing events,
/// while file notifications and clock ticks use the same small, in-memory index.
final class SessionReader {
    static let recent: TimeInterval = 12 * 3600
    // Bound recovery reads even if a tool emits a very large JSON record.
    private static let maxBytes: UInt64 = 8 << 20
    private static let chunk: UInt64 = 64 << 10

    private struct Root {
        var path: String
        var agent: Agent?       // nil identifies the hook directory
        var depth: Int          // number of components down to a file
    }
    private struct Stamp: Equatable {
        var modified: Date
        var size: UInt64
        var inode: UInt64
    }
    private enum Content {
        case hook(HookEvent)
        case transcript(Transcript.Turn, offset: UInt64)
        case deepseek(worked: Bool)
        case pending
        case subagent
    }
    private struct File {
        var stamp: Stamp
        var agent: Agent
        var id: String
        var folder: String
        var content: Content
        var key: String { agent.rawValue + "-" + id }
    }

    private let roots: [Root]
    private let hooks: HookStore
    private var files: [String: File] = [:]
    private var superseded: [String: Date] = [:]

    init(home: String, environment: [String: String] = [:]) {
        hooks = HookStore(home: home)
        claudeProjects = (environment["CLAUDE_CONFIG_DIR"] ?? home + "/.claude") + "/projects"
        roots = [
            Root(path: claudeProjects, agent: .claude, depth: 2),
            Root(path: (environment["CODEX_HOME"] ?? home + "/.codex") + "/sessions", agent: .codex, depth: 4),
            Root(path: (environment["DSH_HOME"] ?? home + "/.dsh") + "/sessions", agent: .deepseek, depth: 3),
            Root(path: hooks.folder, agent: nil, depth: 1),
        ] + ["antigravity", "antigravity-ide", "antigravity-cli"].map {
            Root(path: home + "/.gemini/\($0)/brain", agent: .antigravity, depth: 4)
        }
    }

    var folders: [String] { roots.map(\.path) }

    private func stamp(_ path: String) -> Stamp? {
        var s = stat()
        guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size >= 0 else { return nil }
        let time = Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
        return Stamp(modified: Date(timeIntervalSince1970: time), size: UInt64(s.st_size), inode: s.st_ino)
    }

    let claudeProjects: String

    var hookFolder: String { hooks.folder }

    /// Only broad directory notifications need a background walk. A project,
    /// session or single Codex day can be refreshed in place on the scan queue.
    func needsDiscovery(_ path: String) -> Bool {
        guard let root = roots.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }),
              let agent = root.agent else { return false }
        let parts = path.dropFirst(root.path.count).split(separator: "/")
        if parts.isEmpty { return true }
        return agent == .codex && parts.count < 3 && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    private static func codexDay(_ root: String, _ now: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        return root + String(format: "/%04d/%02d/%02d", calendar.component(.year, from: now),
                             calendar.component(.month, from: now), calendar.component(.day, from: now))
    }

    /// Safe on the discovery queue. Do not read or mutate the live file index here.
    func findHistory(now: Date = Date(), report: ([String]) -> Void) {
        Self.discover(roots, now, report)
    }

    static func findClaudeFiles(in root: String, now: Date = Date(), report: ([String]) -> Void) {
        discover([Root(path: root, agent: .claude, depth: 2)], now, report)
    }

    private static func discover(_ roots: [Root], _ now: Date, _ report: ([String]) -> Void) {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-recent).timeIntervalSince1970
        var batch: [String] = []
        func flush() {
            guard !batch.isEmpty else { return }
            report(batch)
            batch.removeAll(keepingCapacity: true)
        }
        func modified(_ path: String, _ kind: mode_t) -> TimeInterval? {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == kind else { return nil }
            return Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        }
        func collect(_ path: String) {
            guard let time = modified(path, S_IFREG), time > cutoff else { return }
            batch.append(path)
            if batch.count == 32 { flush() }
        }
        func children(_ dir: String, newestFirst: Bool = false, _ body: (String) -> Void) {
            autoreleasepool {
                var names = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
                if newestFirst { names.sort(by: >) }
                for name in names where !name.hasPrefix(".") { body(name) }
            }
        }
        func jsonLogs(_ dir: String) {
            children(dir) { file in
                if file.hasSuffix(".jsonl") { collect(dir + "/" + file) }
            }
        }
        func project(_ dir: String, _ agent: Agent) {
            if agent == .claude { jsonLogs(dir); return }
            children(dir) { id in
                let session = dir + "/" + id
                guard !id.contains("~deleting-"), modified(session, S_IFDIR) != nil else { return }
                children(session) { file in
                    if file.hasPrefix("session.") && file.contains(".jsonl") { collect(session + "/" + file) }
                }
            }
        }

        // Deliver even one live record before walking years of archived sessions.
        let codex = roots.first { $0.agent == .codex }?.path
        let today = codex.map { codexDay($0, now) }
        if let today { jsonLogs(today); flush() }
        for root in roots where root.agent == .antigravity {
            children(root.path) { id in
                collect(root.path + "/" + id + "/.system_generated/logs/transcript.jsonl")
            }
            flush()
        }
        // Directory dates order the work only. A resumed session can be fresh
        // even in a project whose directory has not changed in years.
        var later: [(String, Agent)] = []
        for root in roots {
            guard let agent = root.agent, agent == .claude || agent == .deepseek else { continue }
            children(root.path) { name in
                let dir = root.path + "/" + name
                guard let time = modified(dir, S_IFDIR) else { return }
                if time > cutoff { project(dir, agent) } else { later.append((dir, agent)) }
            }
            flush()
        }
        if let codex {
            func dates(_ dir: String, depth: Int) {
                children(dir, newestFirst: true) { name in
                    let path = dir + "/" + name
                    guard path != today, name.allSatisfy(\.isNumber), modified(path, S_IFDIR) != nil else { return }
                    if depth == 1 { jsonLogs(path) } else { dates(path, depth: depth - 1) }
                }
            }
            dates(codex, depth: 3)
            flush()
        }
        for (dir, agent) in later { project(dir, agent) }
        flush()
    }

    /// Observe today's Codex directory and recently written files, including
    /// empty files whose first record has not been flushed yet.
    func livePaths(now: Date = Date()) -> Set<String> {
        let hot = files.filter { path, f in
            guard now.timeIntervalSince(f.stamp.modified) < 120 else { return false }
            switch f.content {
            case .pending, .transcript: return true
            default: return false
            }
        }
        var paths = Set(hot.sorted { $0.value.stamp.modified > $1.value.stamp.modified }.prefix(12).map(\.key))
        if let root = roots.first(where: { $0.agent == .codex }) {
            paths.insert(Self.codexDay(root.path, now))
        }
        return paths
    }

    /// A writer can keep a file open without sending a notification.
    func changedPaths() -> [String] { files.compactMap { stamp($0.key) == $0.value.stamp ? nil : $0.key } }
    func changed() -> Bool { files.contains { stamp($0.key) != $0.value.stamp } }

    /// nil discovers files everywhere, [] only advances the clock. A directory
    /// event covers its subtree, including renamed or deleted sessions.
    func scan(now: Date = Date(), changedPaths: [String]? = nil) -> [Session] {
        for path in Set(changedPaths ?? folders) {
            guard let root = roots.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { continue }
            let parts = path.dropFirst(root.path.count).split(separator: "/").map(String.init)
            guard !parts.contains(".."), !parts.contains(".") else { continue }
            if parts.count < root.depth {
                let prefix = (path.hasSuffix("/") ? path : path + "/")
                var stale = Set(files.keys.filter { $0.hasPrefix(prefix) })
                visit(root, parts, now, &stale)
                for old in stale { files[old] = nil }
            } else if parts.count == root.depth {
                update(root, parts, path, now)
            }
        }
        for (path, file) in files where now.timeIntervalSince(file.stamp.modified) >= Self.recent { files[path] = nil }
        return snapshots(now)
    }

    private func visit(_ root: Root, _ parts: [String], _ now: Date, _ stale: inout Set<String>) {
        let path = ([root.path] + parts).joined(separator: "/")
        if parts.count == root.depth {
            stale.remove(path)
            update(root, parts, path, now)
            return
        }
        // Do not walk unrelated files in the workspace or in the agent's brain.
        if root.agent == .antigravity, !parts.isEmpty {
            visit(root, [parts[0], ".system_generated", "logs", "transcript.jsonl"], now, &stale)
            return
        }
        for item in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] where !item.hasPrefix(".") {
            visit(root, parts + [item], now, &stale)
        }
    }

    private func update(_ root: Root, _ parts: [String], _ path: String, _ now: Date) {
        guard let file = parts.last, !file.hasPrefix(".") else { return }
        let id: String, agent: Agent
        switch root.agent {
        case nil:
            guard let dash = file.firstIndex(of: "-"), let kind = Agent(rawValue: String(file[..<dash])) else { return }
            id = String(file[file.index(after: dash)...])
            agent = kind
        case .deepseek:
            guard !parts[1].contains("~deleting-"), file.hasPrefix("session."), file.contains(".jsonl") else { return }
            id = parts[1]
            agent = .deepseek
        case .antigravity:
            guard Array(parts.dropFirst()) == [".system_generated", "logs", "transcript.jsonl"] else { return }
            id = parts[0]
            agent = .antigravity
        case let kind?:
            guard file.hasSuffix(".jsonl") else { return }
            let name = file.dropLast(6)
            id = String(kind == .codex && name.hasPrefix("rollout-") ? name.suffix(36) : name)
            agent = kind
        }
        guard let info = stamp(path), now.timeIntervalSince(info.modified) < Self.recent else { files[path] = nil; return }
        let old = files[path]
        if let old, old.stamp == info {
            guard case .pending = old.content, info.size > 0 else { return }
        }
        let content: Content
        if root.agent == nil {
            guard let event = hooks.event(agent, id) else { files[path] = nil; return }
            content = .hook(event)
        } else if agent == .deepseek {
            // A single write after a rest only means that the user reopened it.
            let gap = old.map { info.modified.timeIntervalSince($0.stamp.modified) } ?? .infinity
            content = .deepseek(worked: gap > 0 && gap < Transcript.quietFile)
        } else {
            // Keep a newly created empty file in the poll set. Some writers
            // append the first record much later and keep the descriptor open.
            content = info.size == 0 ? .pending : read(path, agent, info, old) ?? .pending
        }
        files[path] = File(stamp: info, agent: agent, id: id, folder: parts[0], content: content)
    }

    private func snapshots(_ now: Date) -> [Session] {
        var events: [String: HookEvent] = [:]
        var extra: [String: Session] = [:]
        var newest: [String: File] = [:]
        var logs: [String: File] = [:]
        for f in files.values {
            switch f.content {
            case let .hook(event) where now.timeIntervalSince(event.at) < Self.recent:
                events[f.key] = event
                if f.agent.hasFiles {
                    // A permission notification can precede discovery of the log.
                    // Do not revive it if the log already showed a later response.
                    guard superseded[f.key] != event.at else { continue }
                    if event.kind == .working && now.timeIntervalSince(event.at) > Transcript.abandoned { continue }
                }
                var session = event.session(agent: f.agent, id: f.id)
                if f.agent.hasFiles { session.prompt = event.kind == .permission || event.kind == .question }
                extra[f.key] = session
            case .deepseek:
                if f.stamp.modified > newest[f.folder]?.stamp.modified ?? .distantPast { newest[f.folder] = f }
            case .transcript, .subagent:
                if f.stamp.modified > logs[f.key]?.stamp.modified ?? .distantPast { logs[f.key] = f }
            default: break
            }
        }
        superseded = superseded.filter { events[$0.key]?.at == $0.value }
        var found: [Session] = []
        for f in logs.values {
            extra[f.key] = nil
            let event = events[f.key]
            guard case let .transcript(turn, _) = f.content else {
                superseded[f.key] = event?.at
                continue
            }
            let reading = turn.reading(modified: f.stamp.modified, now: now)
            if let event, reading.progress > event.at { superseded[f.key] = event.at }
            let r = Transcript.merge(reading, event, agent: f.agent, now: now)
            let cwd = turn.cwd.isEmpty ? event?.cwd ?? "" : turn.cwd
            let folder = f.agent == .claude ? f.folder : folderKey(cwd)
            found.append(Session(agent: f.agent, id: f.id, folderKey: folder, status: r.status, since: r.since,
                                 origin: turn.origin, prompt: r.prompt, host: event?.host, pid: event?.pid, cwd: cwd))
        }
        func key(_ s: String) -> String {
            folderKey(s.replacingOccurrences(of: "~[0-9A-Fa-f]{4}", with: "-", options: .regularExpression)).trimmingCharacters(in: ["-"])
        }
        let reported = extra.values.filter { $0.agent == .deepseek }
        for f in newest.values {
            guard case let .deepseek(worked) = f.content,
                  !reported.contains(where: { $0.id == f.id || key($0.cwd) == key(f.folder) }) else { continue }
            let last = f.stamp.modified
            let status: Status = !worked ? .idle : now.timeIntervalSince(last) < Transcript.quietFile ? .working : .done
            found.append(Session(agent: .deepseek, id: f.id, folderKey: f.folder, status: status, since: last, origin: .unknown))
        }
        return found + extra.values
    }

    /// Parse only appended records, retaining the offset of an unfinished last line.
    /// A replaced or truncated file must be read from a fresh turn.
    private func read(_ path: String, _ agent: Agent, _ info: Stamp, _ old: File?) -> Content? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        do {
            var offset: UInt64 = 0
            var current: Transcript.Turn?
            if let old, old.stamp.inode == info.inode, old.stamp.size < info.size {
                if case .subagent = old.content { return .subagent }
                if case let .transcript(turn, position) = old.content, info.size - position <= Self.maxBytes {
                    current = turn
                    offset = position
                }
            }
            // On a cold start expand the tail until we see a complete turn boundary.
            // In particular, never throw away a long tool result just because it
            // crosses the usual read size.
            var length = current == nil ? min(info.size, Self.chunk) : info.size - offset
            var data = Data()
            while true {
                offset = info.size - length
                try handle.seek(toOffset: offset)
                guard let bytes = try handle.read(upToCount: Int(length)), bytes.count == length else { return nil }
                data = bytes
                if current != nil || offset == 0 || length >= Self.maxBytes { break }
                if let nl = bytes.firstIndex(of: 10), nl + 1 < bytes.count {
                    let tail = bytes[(nl + 1)...]
                    if agent != .codex || Self.boundaries.contains(where: { tail.range(of: $0) != nil }) { break }
                }
                length = min(length * 2, info.size, Self.maxBytes)
            }
            var turn = current ?? Transcript.Turn(truncated: offset > 0)
            if current == nil, agent == .codex {
                guard let p = try metadata(handle) else { return nil }
                if (p["source"] as? [String: Any])?["subagent"] != nil { return .subagent }
                let from = (p["originator"] as? String ?? "").lowercased()
                turn.cwd = p["cwd"] as? String ?? ""
                turn.origin = from.isEmpty ? .unknown : from.contains("desktop") ? .desktop : from.contains("vscode") ? .editor : .other
            }
            var start = data.startIndex
            if current == nil, offset > 0 { start = data.firstIndex(of: 10).map { $0 + 1 } ?? data.endIndex }
            while start < data.endIndex {
                let end = data[start...].firstIndex(of: 10) ?? data.endIndex
                if let row = Transcript.object(data[start..<end]) {
                    turn.consume(row, agent: agent, modified: info.modified)
                } else if end == data.endIndex { break }
                start = min(end + 1, data.endIndex)
            }
            return .transcript(turn, offset: offset + UInt64(start))
        } catch { return nil }
    }

    private static let boundaries = ["task_started", "task_complete", "turn_aborted"].map { Data("\"\($0)\"".utf8) }

    /// Codex files are filed by their creation date and carry the real path on
    /// the first line. Large initial instructions can make it longer than 256 KiB.
    private func metadata(_ handle: FileHandle) throws -> [String: Any]? {
        try handle.seek(toOffset: 0)
        var head = Data()
        while head.count < Self.maxBytes, let chunk = try handle.read(upToCount: Int(Self.chunk)), !chunk.isEmpty {
            if let end = chunk.firstIndex(of: 10) {
                head.append(chunk[..<end])
                break
            }
            head.append(chunk)
        }
        return Transcript.object(head)?["payload"] as? [String: Any]
    }
}

/// Which app or command line agent each session belongs to.
struct Board: Equatable {
    var apps: [String: [Session]] = [:]          // by bundle ID
    var processes: [Int32: Session] = [:]        // by pid
    var unplaced: [Session] = []                 // of an agent's own app
    var homeless: [Session] = []                 // a command line session with no running command

    private var additional: [Int32: [Session]] = [:]

    func sessions(for pid: Int32) -> [Session] {
        guard let primary = processes[pid] else { return [] }
        return [primary] + (additional[pid] ?? [])
    }

    var all: [Session] { apps.values.flatMap { $0 } + processes.keys.flatMap { sessions(for: $0) } + unplaced + homeless }

    static let desktop: [Agent: String] = [.claude: "com.anthropic.claudefordesktop", .codex: "com.openai.codex"]

    /// Reserve exact process matches before guessing from paths. A host can
    /// have several terminals in one directory, and an editor can have many
    /// active workspaces served by a single process.
    init(sessions: [Session], processes: [AgentProcess]) {
        var free = processes
        var remaining: [Session] = []
        for var s in sessions.sorted(by: { $0.since == $1.since ? $0.id < $1.id : $0.since > $1.since }) {
            // Older hook files named the helper itself. Prefer its live parent,
            // then let the normal transcript and directory rules decide.
            if s.agent == .claude && s.host == Agent.claudeRuntime {
                s.host = processes.first { $0.agent == .claude && $0.pid == s.pid }?.host
            }
            // A hook knows its host even when an embedded agent identifies
            // itself as a desktop client in the transcript.
            if let app = Self.desktop[s.agent], s.host == app || (s.host == nil && s.origin == .desktop) {
                apps[app, default: []].append(s)
            } else if let pid = s.pid, processes.contains(where: {
                $0.pid == pid && $0.agent == s.agent && (s.host == nil || $0.host == s.host)
            }) {
                free.removeAll { $0.pid == pid }
                add(s, to: pid)
            } else {
                remaining.append(s)
            }
        }
        for s in remaining {
            let app = Self.desktop[s.agent]
            func matches(_ p: AgentProcess) -> Bool {
                p.agent == s.agent && p.host != app && (s.host == nil || s.host == p.host)
            }
            if s.origin == .editor {
                let server = free.first { matches($0) && $0.cwd == "/" } ??
                    processes.first { matches($0) && $0.cwd == "/" }
                if let server {
                    free.removeAll { $0.pid == server.pid }
                    add(s, to: server.pid)
                } else if let host = s.host { apps[host, default: []].append(s) }
                else { homeless.append(s) }
            } else if let i = free.firstIndex(where: { matches($0) && Self.sameFolder(s, $0) }) {
                add(s, to: free.remove(at: i).pid)
            } else if let host = s.host {
                apps[host, default: []].append(s)
            } else if let app {
                if s.origin == .other { homeless.append(s) } else { apps[app, default: []].append(s) }
            } else {
                unplaced.append(s)
            }
        }
    }

    private static func sameFolder(_ s: Session, _ p: AgentProcess) -> Bool {
        if s.cwd.isEmpty { return !s.folderKey.isEmpty && folderKey(p.cwd) == s.folderKey }
        return p.cwd == s.cwd || URL(fileURLWithPath: p.cwd, isDirectory: true).standardizedFileURL.path ==
            URL(fileURLWithPath: s.cwd, isDirectory: true).standardizedFileURL.path
    }

    private mutating func add(_ s: Session, to pid: Int32) {
        // Keep the most urgent workspace available to older one-session callers.
        guard let current = processes[pid] else { processes[pid] = s; return }
        if s.origin == .editor && s.status > current.status {
            processes[pid] = s
            additional[pid, default: []].append(current)
        } else {
            additional[pid, default: []].append(s)
        }
    }
}

extension Session {
    private static let noticed: TimeInterval = 10

    /// A finished turn is news only until you have looked at its app. Nothing reports that a
    /// prompt was answered until its tool ends, so once you have looked it is only a maybe.
    func shown(lastSeen: Date) -> Status {
        // It stays for a moment even if you were looking, or it would never be seen.
        if status == .done { return lastSeen.timeIntervalSince(since) > Self.noticed ? .idle : .done }
        guard prompt, status >= .needsYou, lastSeen.timeIntervalSince(since) > Self.noticed else { return status }
        return .maybeWaiting
    }
}
