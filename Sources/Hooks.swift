import Darwin
import Foundation

// Optional hooks: each agent runs a command of ours when a turn starts, stops or needs
// permission. It only notes the event. It never answers or blocks the agent.

struct HookEvent: Equatable {
    enum Kind: String { case working, permission, question, done }
    var kind: Kind
    var at: Date
    var cwd = ""
    var host: String?
    var pid: Int32?

    func session(agent: Agent, id: String) -> Session {
        let status: Status
        switch kind {
        case .permission: status = .needsApproval
        case .question: status = .needsYou
        case .done: status = .done
        case .working: status = .working
        }
        let inferred = agent.hasFiles || [Agent.workbuddy, .muse, .codebuddy, .qwen].contains(agent)
        let prompt = inferred && (kind == .permission || kind == .question)
        return Session(agent: agent, id: id, folderKey: folderKey(cwd), status: status,
                       since: at, origin: .unknown, prompt: prompt, host: host, pid: pid, cwd: cwd)
    }
}

extension Agent {
    /// What a hook prints for "no opinion", in the form each agent reads.
    func answer(_ input: Data) -> String {
        switch self {
        case .muse, .kimi: return ""
        case .antigravity where Transcript.object(input)?["hookEventName"] as? String == "Stop": return #"{"decision": "stop"}"#
        default: return "{}"
        }
    }
}

/// A best-effort wakeup. A datagram names a file to reread and never carries an
/// event payload. The files and FSEvents remain authoritative if delivery fails.
final class HookSignal {
    private let source: DispatchSourceRead

    private static func socketPath(_ folder: String) -> String? {
        var info = stat()
        let path = folder + "/.mochi-signal"
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path),
              !path.utf8.contains(0), lstat(folder, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { return nil }
        return path
    }

    private static func withAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Bool) -> Bool {
        var address = sockaddr_un()
        let size = MemoryLayout<sockaddr_un>.size
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(size)) }
        }
    }

    static func post(_ basename: String, folder: String) {
        var info = stat()
        guard let path = socketPath(folder), lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else { return }
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = withAddress(path) { address, size in
            Array(basename.utf8).withUnsafeBytes {
                sendto(fd, $0.baseAddress, $0.count, MSG_DONTWAIT, address, size) == $0.count
            }
        }
    }

    init?(folder: String, receive: @escaping (String) -> Void) {
        guard let path = Self.socketPath(folder) else { return nil }
        // Lock the directory itself so a second copy cannot remove the listener.
        // The hook writer locks a separate, regular file.
        let directory = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        guard flock(directory, LOCK_EX | LOCK_NB) == 0 else { close(directory); return nil }
        let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { close(directory); return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var bound = stat()
        guard Self.withAddress(path, { address, size in
            // After a crash reclaim only an abandoned socket, never a file or link.
            if lstat(path, &bound) == 0 {
                guard bound.st_mode & S_IFMT == S_IFSOCK, bound.st_uid == geteuid(),
                      connect(fd, address, size) == -1, errno == ECONNREFUSED, unlink(path) == 0 else { return false }
            }
            return bind(fd, address, size) == 0 && lstat(path, &bound) == 0
        }) else { close(fd); close(directory); return nil }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        self.source = source
        source.setEventHandler {
            var bytes = [UInt8](repeating: 0, count: 256)
            for _ in 0..<64 {
                let count = recv(fd, &bytes, 256, MSG_DONTWAIT)
                guard count >= 0 else { break }
                guard count < 256, let name = String(bytes: bytes.prefix(count), encoding: .utf8),
                      let dash = name.firstIndex(of: "-"), Agent(rawValue: String(name[..<dash])) != nil,
                      HookStore.validSession(String(name[name.index(after: dash)...])) else { continue }
                receive(folder + "/" + name)
            }
        }
        source.setCancelHandler { [bound] in
            var info = stat()
            if lstat(path, &info) == 0, info.st_dev == bound.st_dev, info.st_ino == bound.st_ino { unlink(path) }
            close(fd)
            close(directory)
        }
        source.resume()
    }

    deinit { source.cancel() }
}

/// One small file per session, holding its latest event and nothing from the conversation.
struct HookStore {
    let folder: String

    init(home: String) { folder = home + "/Library/Application Support/Pal/events" }

    private func path(_ agent: Agent, _ session: String) -> String { "\(folder)/\(agent.rawValue)-\(session)" }

    fileprivate static func validSession(_ session: String) -> Bool {
        !session.isEmpty && session.unicodeScalars.allSatisfy {
            $0.isASCII && ($0 == "-" || $0 == "_" || Character($0).isLetter || Character($0).isNumber)
        }
    }

    private static func kind(_ name: String, _ d: [String: Any]) -> HookEvent.Kind? {
        switch name {
        case "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "PreInvocation", "PermissionResult": return .working
        case "PermissionRequest":
            let questions = ["AskUserQuestion", "request_user_input", "ask_user_question"]
            return questions.contains(d["tool_name"] as? String ?? "") ? .question : .permission
        case "Question": return .question
        // Antigravity can stop while work it started goes on.
        case "Stop": return d["fullyIdle"] as? Bool == false ? .working : .done
        case "StopFailure", "Interrupt": return .done
        default: return nil
        }
    }

    /// `input` is what the agent passes on standard input. `place` finds the process and app it runs in.
    func record(_ agent: Agent, input: Data, now: Date = Date(), enabled: () -> Bool = { true },
                place: () -> (pid: Int32?, host: String?) = { (nil, nil) }) {
        guard let d = Transcript.object(input), let session = (d["session_id"] ?? d["conversationId"]) as? String, Self.validSession(session),
              let name = (d["hook_event_name"] ?? d["hookEventName"]) as? String
        else { return }
        // Claude's agent_type also appears on a main session started with --agent.
        // Only an actual child ID indicates a separate worker.
        if [Agent.claude, .codebuddy, .qwen, .kimi].contains(agent),
           let id = d["agent_id"] as? String, !id.isEmpty, id != "main" { return }
        if agent == .codex, let source = d["source"] as? [String: Any],
           let child = source["subagent"], !(child is NSNull) { return }
        let kind = Self.kind(name, d)
        guard kind != nil || name == "SessionEnd" else { return }
        let found: (pid: Int32?, host: String?) = kind == nil ? (nil, nil) : place()
        let at = (d["at"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? now
        let cwd = d["cwd"] as? String ?? ""
        let folders = d["workspacePaths"] as? [String] ?? []

        // Check under the same lock as forget(). An in-flight callback either finishes
        // before the uninstall clears the events or sees the disabled hook.
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let lock = acquireLock() else { return }
        defer { close(lock) }
        guard enabled() else { return }
        let file = path(agent, session)
        let timestamp = at.timeIntervalSince1970
        if let data = FileManager.default.contents(atPath: file), let previous = Transcript.object(data),
           let last = previous["at"] as? Double {
            if last > timestamp + 0.000001 || (last >= timestamp - 0.000001 && previous["kind"] == nil) { return }
        }
        // SessionEnd retains only a timestamp. Late events cannot bring back a closed
        // session and readers ignore entries without a kind.
        var out: [String: Any] = ["at": timestamp]
        if let kind {
            out["kind"] = kind.rawValue
            out["cwd"] = cwd.isEmpty ? folders.first ?? "" : cwd
            out["host"] = found.host
            out["pid"] = found.pid.map { Int($0) }
        }
        if let data = try? JSONSerialization.data(withJSONObject: out),
           (try? data.write(to: URL(fileURLWithPath: file), options: .atomic)) != nil {
            HookSignal.post("\(agent.rawValue)-\(session)", folder: folder)
        }
    }

    private func acquireLock() -> Int32? {
        let fd = open(folder + "/.lock", O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX) == 0 else { close(fd); return nil }
        return fd
    }

    func event(_ agent: Agent, _ session: String) -> HookEvent? { read(path(agent, session)) }

    private func read(_ path: String) -> HookEvent? {
        guard let data = FileManager.default.contents(atPath: path), let d = Transcript.object(data),
              let kind = (d["kind"] as? String).flatMap(HookEvent.Kind.init), let at = d["at"] as? Double else { return nil }
        return HookEvent(kind: kind, at: Date(timeIntervalSince1970: at), cwd: d["cwd"] as? String ?? "",
                         host: d["host"] as? String, pid: (d["pid"] as? Int).flatMap { Int32(exactly: $0) })
    }

    /// Sessions of the agents that are known only from their hooks.
    func sessions(now: Date, recent: TimeInterval) -> [Session] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).compactMap { name in
            guard let dash = name.firstIndex(of: "-"), let agent = Agent(rawValue: String(name[..<dash])), !agent.hasFiles,
                  let e = read(folder + "/" + name), now.timeIntervalSince(e.at) < recent else { return nil }
            return e.session(agent: agent, id: String(name[name.index(after: dash)...]))
        }
    }

    /// The newest event of an agent.
    func latest(_ agent: Agent) -> HookEvent? {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasPrefix(agent.rawValue + "-") }.compactMap { read(folder + "/" + $0) }.max { $0.at < $1.at }
    }

    /// Drops an agent's events, or only old ones.
    func forget(_ agent: Agent, olderThan age: TimeInterval = 0, now: Date = Date()) {
        guard let lock = acquireLock() else { return }
        defer { close(lock) }
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where name.hasPrefix(agent.rawValue + "-") {
            let path = folder + "/" + name
            if age > 0 {
                guard let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                      now.timeIntervalSince(modified) >= age else { continue }
            }
            try? fm.removeItem(atPath: path)
        }
    }
}

/// Adds our hooks to an agent's settings and takes them out again. Every other
/// setting keeps its exact text and place.
struct HookInstaller {
    struct Problem: LocalizedError {
        var text: String
        var errorDescription: String? { text }
    }

    enum Form {
        case settings       // JSON with a "hooks" object, as Claude Code has it
        case named          // JSON with one entry per hook set, as Antigravity has it
        case toml           // Kimi Code's top-level [[hooks]] tables
        case plugin         // a script in the agent's plugin folder
        case patch          // a script, and lines in a YAML list that load it
    }

    /// Keep the existing storage keys and markers across the Pal → mochi rename.
    /// Changing them would register a second plugin in an existing installation.
    struct Brand {
        var name = "Pal"
        var key = "pal"

        func recognizes(_ path: String) -> Bool {
            path.hasSuffix("/" + name) || (key == "pal" && path.hasSuffix("/mochi"))
        }
    }

    let agent: Agent
    let brand: Brand
    let path: String
    let program: String
    let form: Form
    private let home: String
    private let traces: [String]

    init(agent: Agent, home: String, program: String, environment: [String: String] = [:], brand: Brand = Brand()) {
        self.agent = agent
        self.brand = brand
        // A launch through either old symlink should still install new hooks using mochi.
        if brand.key == "pal", brand.recognizes(program), FileManager.default.fileExists(atPath: program) {
            let target = URL(fileURLWithPath: program).resolvingSymlinksInPath()
            self.program = target.lastPathComponent == "mochi" ? target.path : program
        } else {
            self.program = program
        }
        self.home = home
        let config = environment["XDG_CONFIG_HOME"] ?? home + "/.config"
        func at(_ folder: String, _ file: String, _ form: Form, _ traces: [String] = []) -> (String, Form, [String]) {
            (folder + "/" + file, form, [folder] + traces)
        }
        switch agent {
        case .claude: (path, form, traces) = at(environment["CLAUDE_CONFIG_DIR"] ?? home + "/.claude", "settings.json", .settings)
        case .codex: (path, form, traces) = at(environment["CODEX_HOME"] ?? home + "/.codex", "hooks.json", .settings)
        case .workbuddy: (path, form, traces) = at(home + "/.workbuddy", "settings.json", .settings)
        case .codebuddy: (path, form, traces) = at(home + "/.codebuddy", "settings.json", .settings)
        case .qwen: (path, form, traces) = at(home + "/.qwen", "settings.json", .settings)
        case .kimi:
            let shared = environment["KIMI_CODE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            (path, form, traces) = at(shared ?? home + "/.kimi-code", "config.toml", .toml)
        case .muse: (path, form, traces) = at(config + "/muse", "settings.json", .settings)
        case .antigravity:
            (path, form, traces) = at(home + "/.gemini/config", "hooks.json", .named, [home + "/.gemini/antigravity", home + "/.gemini/antigravity-cli"])
        case .opencode:
            (path, form, traces) = at(config + "/opencode/plugins", brand.key + ".js", .plugin, [config + "/opencode", home + "/.local/share/opencode"])
        case .pi: (path, form, traces) = at(home + "/.pi/agent/extensions", brand.key + ".js", .plugin, [home + "/.pi"])
        case .deepseek: (path, form, traces) = at(environment["DSH_HOME"] ?? home + "/.dsh", "cordis.patch.yml", .patch)
        }
    }

    /// Whether the agent has been used on this Mac.
    var isPresent: Bool { traces.contains { FileManager.default.fileExists(atPath: $0) } }
    var shortPath: String { path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }
    var backup: String { path + ".\(brand.key)-backup" }
    private var script: String { form == .patch ? home + "/Library/Application Support/\(brand.name)/deepseek.mjs" : path }

    private var events: [String] {
        switch agent {
        case .claude: return ["UserPromptSubmit", "PermissionRequest", "Stop", "StopFailure", "SessionEnd"]
        case .codex: return ["UserPromptSubmit", "PermissionRequest", "Stop"]
        case .antigravity: return ["PreInvocation", "Stop"]
        case .kimi: return ["UserPromptSubmit", "PermissionRequest", "PermissionResult", "PostToolUse", "Stop", "Interrupt", "StopFailure"]
        default: return ["UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop"]
        }
    }

    private func command(_ path: String) -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "[ ! -x \(quoted) ] || \(quoted) --hook \(agent.rawValue)"
    }

    /// Leave trusted command text alone if the old executable still points here.
    private func callsThisCopy(_ path: String) -> Bool {
        if path == program { return true }
        // Compare the actual targets: old commands can use either a symlink
        // or the former lower-case spelling on a case-insensitive volume.
        var old = stat(), current = stat()
        return !program.isEmpty && stat(path, &old) == 0 && stat(program, &current) == 0 &&
            old.st_dev == current.st_dev && old.st_ino == current.st_ino
    }

    /// Match the complete command we generate, including both copies of the quoted path.
    /// A user's wrapper around mochi is not one of our settings.
    private func commandProgram(_ handler: [String: Any]) -> String? {
        guard handler["type"] as? String == "command", let c = handler["command"] as? String else { return nil }
        return commandProgram(c)
    }

    private func commandProgram(_ c: String) -> String? {
        if !program.isEmpty, c == command(program) { return program }
        let prefix = "[ ! -x '", suffix = "' --hook \(agent.rawValue)"
        guard c.hasPrefix(prefix), c.hasSuffix(suffix) else { return nil }
        let paths = String(c.dropFirst(prefix.count).dropLast(suffix.count)).components(separatedBy: "' ] || '")
        guard paths.count == 2, paths[0] == paths[1], brand.recognizes(paths[0]) else { return nil }
        let path = paths[0].replacingOccurrences(of: "'\\''", with: "'")
        return c == command(path) ? path : nil
    }

    private func handler(_ event: String) -> String {
        // Only Claude Code and Codex can run it in the background. A session that is ending wouldn't wait.
        let mode = agent.hasFiles && event != "SessionEnd" ? "\"async\": true, \"timeout\": 10" : "\"timeout\": \(event == "SessionEnd" ? 1 : 5)"
        return "{\"type\": \"command\", \"command\": \(JSONText.quote(command(program))), \(mode)}"
    }

    var isOn: Bool {
        switch form {
        case .settings, .named: return !commands().isEmpty
        case .toml: return read(path)?.contains(tomlStart) == true
        case .plugin: return read(path)?.hasPrefix(scriptMark) == true
        case .patch: return read(path)?.contains(patchStart) == true
        }
    }

    /// On, and calling this copy of the app.
    var isCurrent: Bool {
        switch form {
        case .settings, .named:
            return currentCommands() != nil
        case .toml:
            guard let text = read(path), let block = installedTOML(text) else { return false }
            return callsThisCopy(block.program)
        case .plugin: return scriptIsCurrent
        case .patch: return read(path).map(normalizeNewlines)?.contains(patchLines) == true && scriptIsCurrent
        }
    }

    private func currentCommands() -> [(event: String, program: String)]? {
        let installed = commands()
        guard installed.map(\.event).sorted() == events.sorted(),
              Set(installed.map(\.program)).allSatisfy(callsThisCopy) else { return nil }
        return installed
    }

    /// Show the actual command Codex will present, including a verified Pal alias.
    /// Configuration and delivery are observable here. Trust belongs to Codex.
    struct CodexReview {
        let events: [String]
        let commands: [String]
        let usesPal: Bool
    }

    var codexReview: CodexReview? {
        guard agent == .codex, let installed = currentCommands() else { return nil }
        let paths = Set(installed.map(\.program))
        return CodexReview(events: events, commands: paths.sorted().map(command),
                           usesPal: paths.contains { $0.contains("/Pal.app/") })
    }

    private func read(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

    private func commands() -> [(event: String, program: String)] {
        guard let data = FileManager.default.contents(atPath: path),
              let entries = Transcript.object(data)?[form == .named ? brand.key : "hooks"] as? [String: Any] else { return [] }
        var out: [(String, String)] = []
        for (event, value) in entries {
            for case let group as [String: Any] in value as? [Any] ?? [] {
                let handlers = form == .named ? [group] : group["hooks"] as? [[String: Any]] ?? []
                for handler in handlers {
                    if let p = commandProgram(handler) { out.append((event, p)) }
                }
            }
        }
        return out
    }

    /// A plugin can stay loaded after its file is removed. Check the live installation
    /// before publishing an event, including when mochi itself is not running.
    func recordIfEnabled(input: Data, now: Date = Date(), place: () -> (pid: Int32?, host: String?) = { (nil, nil) }) {
        HookStore(home: home).record(agent, input: input, now: now, enabled: { isOn }, place: place)
    }

    func turnOn() throws { if !isCurrent { try edit(adding: true) } }
    func turnOff() throws {
        if isOn { try edit(adding: false) }
        if brand.key == Brand().key { HookStore(home: home).forget(agent) }
    }

    /// Avoid adding a second plugin beside a user-customized legacy installation.
    var canMigrate: Bool {
        guard isOn else { return false }
        if form == .plugin || form == .patch {
            guard (try? scriptChange(adding: false)) != nil else { return false }
        }
        if form == .patch {
            guard let text = read(path), changePatch(text, adding: false) != nil else { return false }
        }
        if form == .toml {
            guard let text = read(path), installedTOML(text) != nil else { return false }
        }
        return true
    }

    /// Validate every affected file before changing either half of a DeepSeek installation.
    private func edit(adding: Bool) throws {
        switch form {
        case .settings, .named:
            let config = try prepare(path) { original in
                let original = original ?? ""
                let text = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : original
                guard Transcript.object(Data(text.utf8)) != nil,
                      let after = change(text, adding: adding),
                      Transcript.object(Data(after.utf8)) != nil else { throw invalidConfig }
                return after
            }
            try config.apply()
        case .toml:
            try prepare(path) { try changeTOML($0 ?? "", adding: adding) }.apply()
        case .plugin:
            try scriptChange(adding: adding).apply()
        case .patch:
            let config = try prepare(path) { original in
                guard let after = changePatch(original ?? "", adding: adding) else { throw invalidConfig }
                return after
            }
            let plugin = try scriptChange(adding: adding)
            // Install the script first and remove it last. Never leave a live reference
            // to a missing script. Roll back the first write if the second fails.
            let (first, second) = adding ? (plugin, config) : (config, plugin)
            try first.apply()
            do {
                try second.apply()
            } catch {
                try first.undo()
                throw error
            }
        }
    }

    private var invalidConfig: Problem {
        Problem(text: "Mochi found a conflicting hook or an unsupported format in \(shortPath). Nothing was changed.")
    }

    private func scriptChange(adding: Bool) throws -> Change {
        try prepare(script) { original in
            if let original, !isGeneratedScript(original) {
                throw Problem(text: "\(script) contains custom code. Move it aside before changing this hook.")
            }
            return adding ? source(program) : nil
        }
    }

    /// The first backup survives moves and toggles. Keep one additional copy
    /// immediately preceding the latest edit so intervening user edits are recoverable.
    private struct Change {
        let file: String, target: String, key: String
        let before: Data?, after: Data?
        let mode: Int

        private func write(_ data: Data?, replacing expected: Data?) throws {
            let fm = FileManager.default
            guard URL(fileURLWithPath: file).resolvingSymlinksInPath().path == target,
                  fm.contents(atPath: target) == expected,
                  expected != nil || !fm.fileExists(atPath: target) else {
                throw Problem(text: "\(file) changed just now. Please try again.")
            }
            if let data {
                try data.write(to: URL(fileURLWithPath: target), options: .atomic)
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target)
            } else {
                try fm.removeItem(atPath: target)
            }
        }

        func apply() throws {
            guard before != after else { return }
            let fm = FileManager.default
            try fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if let before {
                let initial = file + ".\(key)-backup"
                let backup = fm.fileExists(atPath: initial) ? file + ".\(key)-latest-backup" : initial
                try before.write(to: URL(fileURLWithPath: backup), options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup)
            }
            try write(after, replacing: before)
        }

        func undo() throws {
            if before != after { try write(before, replacing: after) }
        }
    }

    private func prepare(_ file: String, transform: (String?) throws -> String?) throws -> Change {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: file).resolvingSymlinksInPath().path
        // Follow settings links, but never delete a linked script or replace a broken link.
        if (try? fm.destinationOfSymbolicLink(atPath: file)) != nil,
           file == script && (form == .plugin || form == .patch) || !fm.fileExists(atPath: target) {
            throw Problem(text: "Check the symbolic link at \(file). Nothing was changed.")
        }
        let before = fm.contents(atPath: target)
        let text = before.flatMap { String(data: $0, encoding: .utf8) }
        if text == nil, before != nil || fm.fileExists(atPath: target) {
            throw Problem(text: "\(file) couldn't be read as UTF-8. Nothing was changed.")
        }
        let result = try transform(text)
        let mode = (try? fm.attributesOfItem(atPath: target))?[.posixPermissions] as? Int ?? 0o600
        return Change(file: file, target: target, key: brand.key, before: before, after: result.map { Data($0.utf8) }, mode: mode)
    }

    // MARK: JSON

    private func change(_ text: String, adding: Bool) -> String? {
        guard var top = JSONText.members(text) else { return nil }
        // Muse Code ignores a settings file without this.
        if agent == .muse, adding, !top.contains(where: { $0.key == "schema_version" }) { top.insert(("schema_version", "1"), at: 0) }
        let key = form == .named ? brand.key : "hooks"
        guard top.filter({ $0.key == key }).count <= 1 else { return nil }
        let at = top.firstIndex { $0.key == key }
        guard var hooks = JSONText.members(at.map { top[$0].value } ?? "{}") else { return nil }
        var found = false
        for i in hooks.indices.reversed() {
            guard let groups = JSONText.elements(hooks[i].value) else { return nil }
            let kept = form == .named ? groups.filter { !ours($0) } : groups.compactMap(withoutOurs)
            if kept == groups { continue }
            found = true
            if kept.isEmpty { hooks.remove(at: i) } else { hooks[i].value = JSONText.array(kept, indent: "    ") }
        }
        // Antigravity lets users choose their own group names. A "pal" key by
        // itself is not proof that we own any of the handlers in it.
        if form == .named, at != nil, !found { return nil }
        if adding {
            for event in events {
                let group = form == .named ? handler(event) : "{\"hooks\": [\(handler(event))]}"
                if let i = hooks.firstIndex(where: { $0.key == event }) {
                    guard let groups = JSONText.elements(hooks[i].value) else { return nil }
                    hooks[i].value = JSONText.array(groups + [group], indent: "    ")
                } else {
                    hooks.append((event, JSONText.array([group], indent: "    ")))
                }
            }
        }
        let value = JSONText.object(hooks, indent: "  ")
        if let at {
            if hooks.isEmpty { top.remove(at: at) } else { top[at].value = value }
        } else if !hooks.isEmpty {
            top.append((key, value))
        }
        return JSONText.object(top, indent: "") + "\n"
    }

    private func ours(_ text: String) -> Bool {
        guard let handler = Transcript.object(Data(text.utf8)) else { return false }
        return commandProgram(handler) != nil
    }

    /// The group as it was, rebuilt without our command, or nil if nothing else was in it.
    private func withoutOurs(_ group: String) -> String? {
        guard var parts = JSONText.members(group),
              let i = parts.firstIndex(where: { $0.key == "hooks" }), let list = JSONText.elements(parts[i].value) else { return group }
        let kept = list.filter { !ours($0) }
        if kept.count == list.count { return group }
        if kept.isEmpty { return nil }
        parts[i].value = JSONText.array(kept, indent: "        ")
        return JSONText.object(parts, indent: "      ")
    }
}

// MARK: Kimi Code

extension HookInstaller {
    private var tomlLabel: String { brand.key == "pal" ? "mochi" : brand.name }
    private var tomlStart: String { "# \(tomlLabel): begin Kimi hooks" }
    private var tomlEnd: String { "# \(tomlLabel): end Kimi hooks" }

    private func tomlBlock(_ path: String) -> String {
        let cmd = JSONText.quote(command(path))
        let rules = events.map { "[[hooks]]\nevent = \"\($0)\"\ncommand = \(cmd)\ntimeout = 5" }
        return tomlStart + "\n" + rules.joined(separator: "\n\n") + "\n" + tomlEnd
    }

    /// The whole marked block must match. Never take ownership of a user's [[hooks]].
    private func installedTOML(_ text: String) -> (range: Range<String.Index>, program: String)? {
        guard let start = text.range(of: tomlStart)?.lowerBound, let end = text.range(of: tomlEnd)?.upperBound,
              start < end, start == text.startIndex || text[text.index(before: start)].isNewline,
              end == text.endIndex || text[end].isNewline else { return nil }
        let block = normalizeNewlines(String(text[start..<end]))
        let prefix = "command = "
        guard let line = block.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }),
              let cmd = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(prefix.count).utf8), options: .fragmentsAllowed) as? String,
              let path = commandProgram(cmd), block == tomlBlock(path) else { return nil }
        return (start..<end, path)
    }

    /// Only append to ordinary one-line values and table headers. Multi-line values,
    /// quoted keys and inline hooks arrays need a TOML editor, so leave those files alone.
    private func supportsTOML(_ text: String) -> Bool {
        let key = #"[A-Za-z0-9_-]+(?:\s*\.\s*[A-Za-z0-9_-]+)*"#
        let scalar = #"(?:true|false|[+-]?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?|'[^']*'|"(?:[^"\\]|\\["\\btnfr]|\\u[0-9A-Fa-f]{4})*")"#
        let value = "\(scalar)|\\[\\s*(?:\(scalar)\\s*(?:,\\s*\(scalar)\\s*)*,?)?\\]"
        let table = "\\[\\s*\(key)\\s*\\]|\\[\\[\\s*\(key)\\s*\\]\\]"
        let pattern = "^(?:\(table)|\(key)\\s*=\\s*(?:\(value)))\\s*(?:#.*)?$"
        for line in text.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.isEmpty || s.hasPrefix("#") { continue }
            guard s.range(of: pattern, options: .regularExpression) != nil else { return false }
            if s.range(of: #"^\[*\s*hooks\s*[\].=]"#, options: .regularExpression) != nil,
               s.range(of: #"^\[\[\s*hooks\s*\]\]"#, options: .regularExpression) == nil { return false }
        }
        return true
    }

    private func changeTOML(_ text: String, adding: Bool) throws -> String {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let block = tomlBlock(program).replacingOccurrences(of: "\n", with: newline)
        if !text.contains(tomlStart) && !text.contains(tomlEnd) {
            guard adding, supportsTOML(text) else { throw invalidConfig }
            return text + newline + block + newline
        }
        guard let own = installedTOML(text) else { throw invalidConfig }
        var before = String(text[..<own.range.lowerBound])
        var after = String(text[own.range.upperBound...])
        let rest = before + after
        guard !rest.contains(tomlStart), !rest.contains(tomlEnd), supportsTOML(rest) else { throw invalidConfig }
        // Extra fields after the end marker would still belong to our last table.
        let next = after.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        if let next, !next.hasPrefix("[") { throw invalidConfig }
        if adding { return before + block + after }
        if after.first?.isNewline == true { after.removeFirst() }
        if before.last?.isNewline == true && (after.isEmpty || after.first?.isNewline == true) { before.removeLast() }
        return before + after
    }
}

// MARK: Scripts

extension HookInstaller {
    fileprivate var scriptMark: String { "// Added by \(brand.name)." }
    fileprivate var patchStart: String { "# \(brand.name): start" }
    private var patchEnd: String { "# \(brand.name): end" }

    fileprivate var patchLines: String {
        """
        \(patchStart)
        - insert:
            - id: \(brand.key)
              name: \(JSONText.quote(script))
        \(patchEnd)

        """
    }

    private func normalizeNewlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    /// The file is a list, so our lines can go at its end. Strip only an exact,
    /// complete block, preserving every other line including its line endings.
    fileprivate func changePatch(_ text: String, adding: Bool) -> String? {
        var rest = text
        if text.contains(patchStart) || text.contains(patchEnd) {
            guard let start = text.range(of: patchStart)?.lowerBound, let end = text.range(of: patchEnd)?.upperBound,
                  start < end, start == text.startIndex || text[text.index(before: start)].isNewline,
                  end == text.endIndex || text[end].isNewline,
                  normalizeNewlines(String(text[start..<end])) == String(patchLines.dropLast()) else { return nil }
            rest.removeSubrange(start..<(end == text.endIndex ? end : text.index(after: end)))
            guard !rest.contains(patchStart), !rest.contains(patchEnd) else { return nil }
        } else if !adding {
            return nil
        }
        guard adding else { return rest }
        let lines = normalizeNewlines(rest).components(separatedBy: "\n")
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") }
        if let first = content.first {
            guard first.hasPrefix("- "), !content.contains(where: { $0.hasPrefix("---") || $0.hasPrefix("...") }) else { return nil }
        }
        // A hand-written plugin with the same id would make insertion ambiguous.
        for line in content {
            var field = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            if field.hasPrefix("- ") { field = field.dropFirst(2).trimmingCharacters(in: .whitespaces) }
            if field.hasPrefix("id:") {
                let id = field.dropFirst(3).trimmingCharacters(in: .whitespaces)
                if [brand.key, "'\(brand.key)'", JSONText.quote(brand.key)].contains(id) { return nil }
            }
        }
        let newline = rest.contains("\r\n") ? "\r\n" : "\n"
        if rest.last?.isNewline == false { rest += newline }
        return rest + patchLines.replacingOccurrences(of: "\n", with: newline)
    }

    private func scriptProgram(_ contents: String) -> String? {
        guard let start = contents.range(of: "const child = spawn(")?.upperBound,
              let end = contents.range(of: #", ["--hook", "#, range: start..<contents.endIndex)?.lowerBound,
              let path = try? JSONSerialization.jsonObject(with: Data(contents[start..<end].utf8), options: .fragmentsAllowed) as? String
        else { return nil }
        return path
    }

    private var scriptIsCurrent: Bool {
        guard let contents = read(script).map(normalizeNewlines), let path = scriptProgram(contents) else { return false }
        return contents == source(path) && callsThisCopy(path)
    }

    /// The path is the only variable in a generated plugin. Reconstruct the script
    /// with its original path, so moving mochi is safe and custom edits are retained.
    private func isGeneratedScript(_ text: String) -> Bool {
        let contents = normalizeNewlines(text)
        guard let path = scriptProgram(contents) else { return false }
        let current = source(path)
        if contents == current { return true }

        // Pal 0.8.1 reported questions as permission requests. Recreate each old
        // template in full so even a one-line local customization blocks replacement.
        guard brand.name == "Pal", brand.key == "pal" else { return false }
        switch agent {
        case .pi:
            return contents == current.replacingOccurrences(of: #"waiting = tell("Question")"#,
                                                            with: #"waiting = tell("PermissionRequest")"#)
        case .opencode:
            let separate = """
                case "permission.asked":
                  report(id, "PermissionRequest", cwd)
                  break
                case "question.asked":
                  report(id, "Question", cwd)
            """
            let combined = """
                case "permission.asked":
                case "question.asked":
                  report(id, "PermissionRequest", cwd)
            """
            return contents == current.replacingOccurrences(of: separate, with: combined)
        default: return false
        }
    }

    /// Tells the app what a session is doing. Failures are ignored, so the agent isn't affected.
    private func source(_ program: String) -> String {
        let send = """
        \(scriptMark) Reports whether a session is working, waiting or done, and nothing else.
        import { spawn } from "node:child_process"

        const last = new Map()
        function report(id, event, cwd) {
          if (!id || last.get(id) === event) return
          last.set(id, event)
          try {
            const child = spawn(\(JSONText.quote(program)), ["--hook", "\(agent.rawValue)"], { stdio: ["pipe", "ignore", "ignore"] })
            child.on("error", () => {})
            child.stdin.on("error", () => {})
            child.stdin.end(JSON.stringify({ session_id: String(id), hook_event_name: event, cwd, at: Date.now() / 1000 }))
            child.unref()
          } catch {}
        }

        """
        switch agent {
        case .opencode: return send + #"""

        const parents = new Map()
        function handle(event, cwd) {
          const data = event?.properties ?? event?.data ?? {}
          const info = data.info ?? data
          if (event.type === "session.created" && info.parentID) parents.set(info.id ?? info.sessionID, info.parentID)
          const child = parents.has(data.sessionID)
          let id = data.sessionID
          while (parents.has(id)) id = parents.get(id)
          switch (event.type) {
            case "session.status":
              if (!child) report(id, data.status?.type === "idle" ? "Stop" : "UserPromptSubmit", cwd)
              break
            case "session.idle":
              if (!child) report(id, "Stop", cwd)
              break
            case "permission.asked":
              report(id, "PermissionRequest", cwd)
              break
            case "question.asked":
              report(id, "Question", cwd)
              break
            case "permission.replied":
            case "question.replied":
            case "question.rejected":
              report(id, "UserPromptSubmit", cwd)
              break
            case "session.deleted":
              report(info.id ?? id, "SessionEnd", cwd)
              break
          }
        }

        export default {
          id: "\#(brand.key)",
          // OpenCode 1
          server: async ({ directory }) => ({ event: async ({ event }) => handle(event, directory) }),
          // OpenCode 2
          setup: async (ctx) => {
            const events = ctx.event.subscribe()[Symbol.asyncIterator]()
            ;(async () => {
              for (let next = await events.next(); !next.done; next = await events.next()) handle(next.value, ctx.location?.directory)
            })().catch(() => {})
            return () => void events.return?.()
          },
        }

        """#
        case .pi: return send + #"""

        export default function (pi) {
          let running = false
          const tell = (event) => (_, ctx) => {
            try { report(ctx.sessionManager.getSessionId(), event, ctx.cwd) } catch {}
          }
          const started = tell("UserPromptSubmit"), waiting = tell("Question"), settled = tell("Stop"), ended = tell("SessionEnd")
          pi.on("agent_start", (e, ctx) => { running = true; started(e, ctx) })
          pi.on("agent_settled", (e, ctx) => { running = false; settled(e, ctx) })
          pi.on("ui_prompt_start", (e, ctx) => { if (running) waiting(e, ctx) })
          pi.on("ui_prompt_end", (e, ctx) => { if (running) started(e, ctx) })
          pi.on("session_shutdown", ended)
        }

        """#
        default: return send + #"""

        export const name = "\#(brand.key)"
        export const inject = ["sessions"]

        export function apply(ctx) {
          ctx.on("session/event", (session, event) => {
            try {
              const parent = session.header?.parentSession
              const id = parent ?? session.id, cwd = session.header?.cwd
              if (event.type === "approval/asked") report(id, "PermissionRequest", cwd)
              else if (event.type === "approval/decided") report(id, "UserPromptSubmit", cwd)
              else if (parent) return
              else if (event.type === "turn/start") report(id, "UserPromptSubmit", cwd)
              else if (event.type === "turn/end") report(id, "Stop", cwd)
            } catch {}
          })
          ctx.on("session/disposed", (session) => {
            try { if (!session.header?.parentSession) report(session.id, "SessionEnd") } catch {}
          })
        }

        """#
        }
    }
}

/// Splits valid JSON one level at a time and keeps the text of each part, so that
/// changing one setting doesn't reorder or reformat the others.
enum JSONText {
    static func members(_ text: String) -> [(key: String, value: String)]? {
        guard let parts = split(text, "{", "}") else { return nil }
        var out: [(key: String, value: String)] = []
        for p in parts {
            let b = Array(p.utf8)
            guard b.first == 34, let end = stringEnd(b, 0) else { return nil }
            guard let colon = b[end...].firstIndex(of: 58),
                  let key = (try? JSONSerialization.jsonObject(with: Data("[".utf8 + b[0..<end] + "]".utf8))) as? [String] else { return nil }
            out.append((key[0], String(decoding: b[(colon + 1)...], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return out
    }

    static func elements(_ text: String) -> [String]? { split(text, "[", "]") }

    static func object(_ members: [(key: String, value: String)], indent: String) -> String {
        members.isEmpty ? "{}" : "{\n" + members.map { "\(indent)  \(quote($0.key)): \($0.value)" }.joined(separator: ",\n") + "\n\(indent)}"
    }

    static func array(_ elements: [String], indent: String) -> String {
        elements.isEmpty ? "[]" : "[\n" + elements.map { "\(indent)  \($0)" }.joined(separator: ",\n") + "\n\(indent)]"
    }

    static func quote(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s], options: .withoutEscapingSlashes)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    private static func split(_ text: String, _ open: Character, _ close: Character) -> [String]? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.first == open, t.last == close, t.count >= 2 else { return nil }
        let b = Array(t.utf8.dropFirst().dropLast())
        var out: [String] = [], start = 0, depth = 0, i = 0
        func part(_ end: Int) -> String { String(decoding: b[start..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        while i < b.count {
            switch b[i] {
            case 34:
                guard let end = stringEnd(b, i) else { return nil }
                i = end
                continue
            case 91, 123: depth += 1
            case 93, 125: depth -= 1
            case 44 where depth == 0:
                out.append(part(i))
                start = i + 1
            default: break
            }
            i += 1
        }
        let last = part(b.count)
        if !last.isEmpty { out.append(last) }
        return out
    }

    /// The index after the closing quote of the string that opens at `i`.
    private static func stringEnd(_ b: [UInt8], _ i: Int) -> Int? {
        var j = i + 1
        while j < b.count {
            if b[j] == 92 { j += 2; continue }
            if b[j] == 34 { return j + 1 }
            j += 1
        }
        return nil
    }
}
