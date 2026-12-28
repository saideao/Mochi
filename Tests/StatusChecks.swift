import Foundation

/// Regression fixtures live in an isolated home. No application or real hook is started.
func checkStatuses() throws {
    let fm = FileManager.default, now = Date(), iso = ISO8601DateFormatter()
    let home = fm.temporaryDirectory.appendingPathComponent("mochi-status-" + UUID().uuidString).path
    defer { try? fm.removeItem(atPath: home) }
    let reader = SessionReader(home: home)
    let store = HookStore(home: home)

    func data(_ row: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: row) + Data([10])
    }
    func event(_ type: String, _ ago: Double, _ fields: [String: Any] = [:]) throws -> Data {
        try data(["type": "event_msg", "timestamp": iso.string(from: now.addingTimeInterval(-ago)),
                  "payload": fields.merging(["type": type]) { _, new in new }])
    }
    func write(_ path: String, _ bytes: Data, after: Double = 0) throws {
        let url = URL(fileURLWithPath: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(after)], ofItemAtPath: path)
    }
    func append(_ path: String, _ bytes: Data) throws {
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: bytes)
    }
    func session(_ id: String, _ paths: [String]?, after: Double = 0) -> Session? {
        reader.scan(now: now.addingTimeInterval(after), changedPaths: paths).first { $0.id == id }
    }

    let root = home + "/.codex/sessions/"
    let old = root + "2024/04/01/resumed.jsonl"
    let head = try data(["type": "session_meta", "payload": ["cwd": "/work/项目甲", "originator": "Codex Desktop"]])
    let start = try event("task_started", 60)
    try write(old, head + start)
    for i in 1...15 {
        try fm.createDirectory(atPath: root + String(format: "2026/12/%02d", i), withIntermediateDirectories: true)
    }
    store.record(.codex, input: Data(#"{"session_id":"resumed","hook_event_name":"PermissionRequest"}"#.utf8),
                 now: now.addingTimeInterval(-50))
    check(session("resumed", nil)?.status == .needsApproval, "a recently resumed Codex thread in an older date folder still reports approval")
    let empty = root + "2026/12/15/empty.jsonl"
    try write(empty, Data())
    check(session("empty", [empty]) == nil, "an empty log is not a session yet")
    try append(empty, head + start)
    check(session("empty", reader.changedPaths())?.status == .working,
          "polling notices an open file that gets its first record after creation")

    let scoped = SessionReader(home: home)
    let fallback = Data(#"{"session_id":"early","hook_event_name":"PermissionRequest","cwd":"/work/same"}"#.utf8)
    store.record(.codex, input: fallback, now: now.addingTimeInterval(-10), place: { (22, "second-terminal") })
    let hooksOnly = scoped.scan(now: now, changedPaths: [store.folder + "/codex-early"])
    let shells = [AgentProcess(agent: .codex, pid: 21, cwd: "/work/same", host: "first-terminal"),
                  AgentProcess(agent: .codex, pid: 22, cwd: "/work/same", host: "second-terminal")]
    let hookBoard = Board(sessions: hooksOnly, processes: shells)
    check(hooksOnly.count == 1 && hookBoard.processes[22]?.status == .needsApproval && hookBoard.processes[21] == nil,
          "a first path-only scan reads just that hook and assigns approval to its actual terminal")
    let late = root + "2026/12/15/early.jsonl"
    let cli = try data(["type": "session_meta", "payload": ["cwd": "/work/same", "originator": "codex_cli_rs"]])
    try write(late, cli + start)
    let combined = scoped.scan(now: now, changedPaths: [late])
    check(combined.count == 1 && combined.first?.origin == .other && combined.first?.pid == 22 && combined.first?.status == .needsApproval,
          "a late transcript merges with its hook without losing the caller")
    let child = try data(["type": "session_meta", "payload": ["cwd": "/work/same", "source": ["subagent": "review"]]])
    try write(late, child + start)
    check(scoped.scan(now: now, changedPaths: [late]).isEmpty, "a Codex subagent is excluded even if a hook reported first")
    store.record(.claude, input: fallback, now: now.addingTimeInterval(-10),
                 place: { (23, "com.anthropic.claudefordesktop") })
    let claudeOnly = scoped.scan(now: now, changedPaths: [store.folder + "/claude-early"])
    let desktop = Board(sessions: claudeOnly, processes: [])
    check(claudeOnly.count == 1 && desktop.apps["com.anthropic.claudefordesktop"]?.first?.status == .needsApproval,
          "a Claude permission hook can reach the desktop app before any file exists")

    // Desktop Claude can start a separate claude.app via a small launcher.
    // Existing event files still point at the runtime until the next hook.
    let desktopID = "com.anthropic.claudefordesktop"
    let helper = Agent.claudeRuntime
    let legacy = Session(agent: .claude, id: "helper", folderKey: "", status: .working, since: now,
                         origin: .unknown, host: helper, pid: 74)
    func hostBoard(_ host: String, _ input: Session) -> Board {
        Board(sessions: [input], processes: [AgentProcess(agent: .claude, pid: 74, cwd: "/work", host: host)])
    }
    let desktopRun = hostBoard(desktopID, legacy)
    check(desktopRun.apps[desktopID]?.first?.status == .working && desktopRun.apps[helper] == nil &&
          desktopRun.all.count == 1, "old Claude helper event is shown in its desktop host exactly once")
    for host in ["com.apple.Terminal", OrcaActivity.bundleID] {
        let hosted = hostBoard(host, legacy)
        check(hosted.sessions(for: 74).first?.host == host && hosted.apps[desktopID] == nil &&
              hosted.all.count == 1, "a Claude runtime launched by \(host) stays in that host")
    }
    var stopped = legacy
    stopped.origin = .desktop
    stopped.status = .done
    let final = Board(sessions: [stopped], processes: [])
    check(final.apps[desktopID]?.first?.status == .done, "Claude desktop completion survives the helper exiting")
    let claudeFile = reader.claudeProjects + "/-work/from-claude.jsonl"
    let input = try data(["type": "user", "entrypoint": "claude-desktop", "timestamp": iso.string(from: now)])
    let thinking = try data(["type": "assistant", "entrypoint": "", "message": ["content": [["type": "thinking"]]]])
    try write(claudeFile, input + thinking)
    let live = session("from-claude", [claudeFile])
    check(live?.origin == .desktop && live?.status == .working,
          "a blank entrypoint on a thinking event does not erase a desktop origin")
    let paired = SessionReader(home: home)
    let note = Data(#"{"session_id":"from-claude","hook_event_name":"UserPromptSubmit"}"#.utf8)
    store.record(.claude, input: note, now: now, place: { (74, desktopID) })
    let pair = paired.scan(now: now, changedPaths: [claudeFile, store.folder + "/claude-from-claude"])
    let combinedBoard = Board(sessions: pair, processes: [])
    check(combinedBoard.apps[desktopID]?.map { $0.shown(lastSeen: now) } == [.working] &&
          combinedBoard.all.count == 1, "Claude desktop hook and thinking transcript share one working badge")

    let anti = home + "/.gemini/antigravity-cli/brain/anti/.system_generated/logs/transcript.jsonl"
    let command: [String: Any] = ["name": "run_command", "args": ["BypassSandbox": true, "WaitMsBeforeAsync": 1000]]
    try write(anti, data(["type": "PLANNER_RESPONSE", "status": "DONE", "tool_calls": [command]]), after: -10)
    store.record(.antigravity, input: Data(#"{"conversationId":"anti","hookEventName":"PreInvocation","workspacePaths":["/work/cli"]}"#.utf8),
                 now: now.addingTimeInterval(-11), place: { (25, "terminal") })
    let antiSessions = scoped.scan(now: now, changedPaths: [anti, store.folder + "/antigravity-anti"]).filter { $0.agent == .antigravity }
    check(antiSessions.count == 1 && antiSessions.first?.status == .needsApproval && antiSessions.first?.pid == 25,
          "an Antigravity CLI transcript with a boolean sandbox flag is merged with its hook")

    let large = root + "2026/12/15/large.jsonl"
    let metadata = try data(["type": "session_meta", "payload": ["cwd": "/work/项目乙", "originator": "Codex Desktop",
                                                                  "instructions": String(repeating: "x", count: 300_000)]])
    let issued = try event("function_call", 55, ["name": "exec_command", "call_id": "out"])
    let result = try event("function_call_output", 30, ["call_id": "out", "output": String(repeating: "x", count: 540_000)])
    try write(large, metadata + start + issued + result)
    store.record(.codex, input: Data(#"{"session_id":"large","hook_event_name":"PermissionRequest"}"#.utf8),
                 now: now.addingTimeInterval(-45))
    let loaded = session("large", [large, store.folder])
    check(loaded?.status == .working && loaded?.cwd == "/work/项目乙" && loaded?.since != .distantPast,
          "large metadata and a long tool result do not leave an already-answered permission pending")

    let question = try event("function_call", 20, ["name": "request_user_input", "call_id": "q"])
    let shell = try event("function_call", 15, ["name": "shell", "call_id": "s"])
    try append(large, question + shell)
    check(session("large", [])?.status == .working && reader.changedPaths().contains(large), "clock-only ticks leave the file index alone")
    check(session("large", reader.changedPaths())?.status == .needsYou, "a second concurrent tool does not hide a pending question")
    let answer = try event("function_call_output", 5, ["call_id": "q"])
    try append(large, answer.prefix(17))
    check(session("large", [large])?.status == .needsYou, "a partial tool reply leaves the question pending")
    try append(large, answer.dropFirst(17))
    check(session("large", [large])?.status == .working, "the rest of an appended JSONL record clears the correct request")
    check(session("large", [], after: 100)?.status == .maybeWaiting, "a pending tool times out without rereading JSON")
    try write(large, head + event("task_complete", 1))
    check(session("large", [large])?.status == .done, "replacing a log also replaces its cached turn")
    try fm.removeItem(atPath: large)
    check(session("large", [root + "2026/12/15"]) == nil, "a directory notification drops deleted sessions")
    check(session("resumed", [], after: SessionReader.recent + 1) == nil, "sessions age out on a clock-only tick")

    let first = AgentProcess(agent: .codex, pid: 7, cwd: "/w/项目甲", host: "terminal")
    let second = AgentProcess(agent: .codex, pid: 8, cwd: "/w/项目乙", host: "other-terminal")
    var a = Session(agent: .codex, id: "a", folderKey: folderKey(first.cwd), status: .working,
                    since: now.addingTimeInterval(-20), origin: .other, cwd: first.cwd)
    var b = Session(agent: .codex, id: "b", folderKey: folderKey(second.cwd), status: .needsApproval,
                    since: now.addingTimeInterval(-10), origin: .other, cwd: second.cwd)
    let terminals = Board(sessions: [a, b], processes: [first, second])
    check(a.folderKey == b.folderKey && terminals.processes[7]?.id == "a" && terminals.processes[8]?.id == "b",
          "two Chinese directory names with the same lossy key keep their own terminal statuses")
    a.origin = .editor
    b.origin = .editor
    a.since = now
    let editor = Board(sessions: [a, b], processes: [AgentProcess(agent: .codex, pid: 9, cwd: "/", host: "code")])
    check(editor.sessions(for: 9).count == 2 && editor.processes[9]?.id == "b" && editor.homeless.isEmpty && editor.all.count == 2,
          "one editor server keeps both workspaces, with the pending approval visible")

    let zstd = home + "/.dsh/sessions/work/deep/session.v1.jsonl.zstd"
    try write(zstd, Data([1]))
    _ = session("deep", [zstd])
    try write(zstd, Data([1, 2]), after: 1)
    check(session("deep", [zstd], after: 1)?.status == .working && session("deep", [], after: 40)?.status == .done,
          "repeated DeepSeek writes finish after a quiet period")
    try write(zstd, Data([1, 2, 3]), after: 80)
    check(session("deep", [zstd], after: 80)?.status == .idle, "reopening a finished DeepSeek session once does not restart its last turn")
    try write(zstd, Data([1, 2, 3, 4]), after: 81)
    let resumed = session("deep", [zstd], after: 81)
    check(resumed?.status == .working && (resumed?.since.timeIntervalSince(now) ?? 0) > 80, "a new DeepSeek burst gets its own timestamp")
}
