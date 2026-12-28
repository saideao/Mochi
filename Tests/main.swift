import Foundation

// Core checks against made-up session files in a temporary folder. Run: ./test.sh
var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "ok   " : "FAIL ", what); if !ok { failures += 1 } }

let now = Date()
let home = NSTemporaryDirectory() + "mochi-\(UUID().uuidString)"
let iso = ISO8601DateFormatter()
func stamp(_ ago: TimeInterval) -> String { iso.string(from: now.addingTimeInterval(-ago)) }
func write(_ path: String, _ lines: [[String: Any]], ago: TimeInterval = 0) {
    let full = home + "/" + path
    try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    let text = lines.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }.joined(separator: "\n") + "\n"
    try! text.write(toFile: full, atomically: true, encoding: .utf8)
    try! FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ago)], ofItemAtPath: full)
}
func user(_ text: String) -> [String: Any] { ["type": "user", "timestamp": stamp(5), "message": ["content": text]] }
func said(_ stop: String, _ tools: [String] = [], side: Bool = false) -> [String: Any] {
    ["type": "assistant", "timestamp": stamp(5), "isSidechain": side,
     "message": ["stop_reason": stop, "content": tools.map { ["type": "tool_use", "name": $0] }]]
}
func event(_ type: String, _ more: [String: Any] = [:]) -> [String: Any] {
    ["timestamp": stamp(5), "type": "event_msg", "payload": more.merging(["type": type]) { a, _ in a }]
}
func meta(_ cwd: String, _ originator: String, source: Any = "cli") -> [String: Any] {
    ["type": "session_meta", "payload": ["cwd": cwd, "originator": originator, "source": source]]
}
func scan() -> [String: Session] {
    Dictionary(uniqueKeysWithValues: SessionReader(home: home).scan(now: now).map { ($0.id, $0) })
}

let c = ".claude/projects/-Users-me-app/"
write(c + "done.jsonl", [user("hi"), said("end_turn"), ["type": "file-history-snapshot"]])
write(c + "typing.jsonl", [said("end_turn"), user("next")])
write(c + "tool.jsonl", [user("hi"), said("tool_use", ["Bash"])])
write(c + "quiet.jsonl", [user("hi"), said("tool_use", ["Bash"])], ago: 200)
write(c + "subagent.jsonl", [user("hi"), said("tool_use", ["Agent"])], ago: 200)
write(c + "asks.jsonl", [user("hi"), said("tool_use", ["AskUserQuestion"])])
write(c + "stopped.jsonl", [user("[Request interrupted by user]")])
write(c + "side.jsonl", [user("hi"), said("end_turn"), said("tool_use", ["Bash"], side: true)])
write(c + "cut.jsonl", [user("hi")], ago: 3600)
write(c + "old.jsonl", [user("hi")], ago: 13 * 3600)
let x = ".codex/sessions/2026/12/27/"
write(x + "xdone.jsonl", [meta("/Users/me/app", "Codex Desktop"), event("task_started"), event("task_complete")])
write(x + "xwork.jsonl", [meta("/Users/me/app", "codex_cli_rs"), event("task_complete"), event("task_started")])
write(x + "xasks.jsonl", [meta("/a", "Codex Desktop"), event("task_started"), event("function_call", ["name": "request_user_input", "call_id": "1"])])
write(x + "xanswered.jsonl", [meta("/a", "Codex Desktop"), event("task_started"), event("function_call", ["name": "request_user_input", "call_id": "1"]),
                             event("function_call_output", ["call_id": "1"])])
write(x + "xquiet.jsonl", [meta("/a", "Codex Desktop"), event("task_started"), event("function_call", ["name": "shell", "call_id": "1"])], ago: 200)
write(x + "xnew.jsonl", [meta("/a", "Codex Desktop")])
write(x + "xsub.jsonl", [meta("/a", "Codex Desktop", source: ["subagent": "review"]), event("task_started")])
write(x + "xlong.jsonl", [meta("/a", "Codex Desktop"), event("task_started")] + Array(repeating: event("agent_message", ["message": String(repeating: "a", count: 4000)]), count: 300))

let s = scan()
let wanted: [String: Status] = [
    "done": .done, "typing": .working, "tool": .working, "quiet": .maybeWaiting, "subagent": .working, "asks": .needsYou,
    "stopped": .done, "side": .done, "cut": .idle,
    "xdone": .done, "xwork": .working, "xasks": .needsYou, "xanswered": .working, "xquiet": .maybeWaiting, "xnew": .idle, "xlong": .working,
]
for (id, status) in wanted.sorted(by: { $0.key < $1.key }) { check(s[id]?.status == status, "\(id) is \(status), got \(s[id].map { "\($0.status)" } ?? "none")") }
check(s["old"] == nil, "a session untouched for 13 hours is left out")
check(s["xsub"] == nil, "a Codex subagent is left out")
check(s["xdone"]?.origin == .desktop && s["xwork"]?.origin == .other, "Codex origin")
check(folderKey("/Users/me/my.app_1") == "-Users-me-my-app-1", "folder key")

// A changed file is read again by the same reader.
let reader = SessionReader(home: home)
_ = reader.scan(now: now)
write(c + "done.jsonl", [user("hi"), said("end_turn"), user("again, longer")])
check(reader.scan(now: now).first { $0.id == "done" }?.status == .working, "a changed file is read again")

// Placing sessions
func session(_ id: String, _ origin: Session.Origin, ago: TimeInterval, agent: Agent = .claude) -> Session {
    Session(agent: agent, id: id, folderKey: "-a", status: .working, since: now.addingTimeInterval(-ago), origin: origin)
}
let term = AgentProcess(agent: .claude, pid: 7, cwd: "/a", host: "com.apple.Terminal")
var b = Board(sessions: [session("older", .unknown, ago: 9), session("newer", .unknown, ago: 1)], processes: [term])
check(b.processes[7]?.id == "newer", "the newest session goes to the process")
check(b.apps["com.anthropic.claudefordesktop"]?.map(\.id) == ["older"], "the rest go to the desktop app")
b = Board(sessions: [session("cli", .other, ago: 1)], processes: [])
check(b.apps.isEmpty && b.processes.isEmpty, "a command line session with no process has ended")
b = Board(sessions: [session("desk", .desktop, ago: 1)], processes: [term])
check(b.processes.isEmpty && b.apps.count == 1, "a desktop session is never given to a terminal")

let finished = Session(agent: .claude, id: "f", folderKey: "", status: .done, since: now, origin: .desktop)
check(finished.shown(lastSeen: now.addingTimeInterval(-5)) == .done, "finished and not looked at: done")
check(finished.shown(lastSeen: now.addingTimeInterval(5)) == .done, "finished in front of you: done for a moment")
check(finished.shown(lastSeen: now.addingTimeInterval(15)) == .idle, "finished and looked at: idle")

// Hooks: events
let store = HookStore(home: home)
func hook(_ agent: Agent, _ id: String, _ name: String, ago: TimeInterval) {
    let d: [String: Any] = ["session_id": id, "hook_event_name": name, "prompt": "\"session_id\": \"other\""]
    store.record(agent, input: try! JSONSerialization.data(withJSONObject: d), now: now.addingTimeInterval(-ago))
}
func status(_ id: String) -> Status? { scan()[id]?.status }
hook(.claude, "tool", "PermissionRequest", ago: 2)
check(status("tool") == .needsApproval, "a permission hook means it needs approval")
check(scan()["tool"]?.shown(lastSeen: now) == .needsApproval, "a prompt in front of you shows for a moment")
check(scan()["tool"]?.shown(lastSeen: now.addingTimeInterval(15)) == .maybeWaiting, "after you look, a prompt is only a maybe")
hook(.claude, "typing", "PermissionRequest", ago: 60)
check(status("typing") == .working, "a prompt followed by a newer line is over")
hook(.claude, "quiet", "UserPromptSubmit", ago: 201)
check(status("quiet") == .working, "with hooks on, a slow tool is not a maybe")
hook(.claude, "stopped", "UserPromptSubmit", ago: 1)
check(status("stopped") == .working, "a prompt not yet in the file")
hook(.claude, "stopped", "Stop", ago: 0)
hook(.claude, "stopped", "UserPromptSubmit", ago: 1)
check(status("stopped") == .done, "an older hook that finishes last is ignored")
hook(.claude, "stopped", "SessionEnd", ago: 0)
check(store.event(.claude, "stopped") == nil, "a session that ends is forgotten")
hook(.claude, "../escape", "Stop", ago: 0)
check(!FileManager.default.fileExists(atPath: store.folder + "/../escape"), "a session ID can't name another folder")
let uuid = "0199aaaa-bbbb-7ccc-8ddd-eeeeeeeeeeee"
write(x + "rollout-2026-12-27T10-00-00-\(uuid).jsonl", [meta("/a", "Codex Desktop"), event("task_started"), event("function_call", ["name": "shell", "call_id": "1"])])
hook(.codex, uuid, "PermissionRequest", ago: 1)
check(status(uuid) == .needsApproval, "a Codex hook finds its session")
store.forget(.claude, now: now.addingTimeInterval(9))
check(store.event(.claude, "tool") == nil && store.event(.codex, uuid) != nil, "one agent's events are dropped")

// Hooks: settings
let settings = home + "/.claude/settings.json"
let original = """
{
  "zeta": 0.10,
  "text": "a, \\"b\\" {[ 中 \\\\",
  "hooks": {
    "Stop": [
      {"hooks": [{"type": "command", "command": "say done"}]}
    ],
    "PreToolUse": []
  },
  "alpha": {"deep": [1, 2]}
}

"""
func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
func value(_ s: String) -> NSDictionary? { Transcript.object(Data(s.utf8)) as NSDictionary? }
func installer(_ agent: Agent, _ program: String = "/Apps/It's/mochi") -> HookInstaller { HookInstaller(agent: agent, home: home, program: program) }
try! original.write(toFile: settings, atomically: true, encoding: .utf8)
try! installer(.claude).turnOn()
check(installer(.claude).isOn && installer(.claude).isCurrent, "hooks are on")
check(text(installer(.claude).backup) == original, "the file is saved first")
check(text(settings).contains("\"zeta\": 0.10") && text(settings).contains("say done"), "other settings keep their text")
let once = text(settings)
try! installer(.claude).turnOn()
check(text(settings) == once, "turning on twice changes nothing")
check(!installer(.claude, "/New/mochi").isCurrent, "a moved app is noticed")
try! installer(.claude, "/New/mochi").turnOn()
check(installer(.claude, "/New/mochi").isCurrent && !text(settings).contains("It's"), "a moved app replaces its hooks")
try! installer(.claude).turnOff()
check(!installer(.claude).isOn && value(text(settings)) == value(original), "turning off leaves the settings as they were")

// Our command added by hand beside someone else's, in one group
let mine = "[ ! -x '/A/mochi' ] || '/A/mochi' --hook claude"
let shared: [String: Any] = ["hooks": ["Stop": [["matcher": "", "hooks": [["type": "command", "command": mine], ["type": "command", "command": "say hi"]]]]]]
try! JSONSerialization.data(withJSONObject: shared).write(to: URL(fileURLWithPath: settings))
try! installer(.claude).turnOff()
check(!text(settings).contains("mochi") && text(settings).contains("say hi"), "a shared group keeps the other command")

for bad in ["{\"a\": 1,", "[]", "{\"hooks\": []}", "{\"hooks\": {\"Stop\": 3}}"] {
    try! bad.write(toFile: settings, atomically: true, encoding: .utf8)
    var refused = false
    do { try installer(.claude).turnOn() } catch { refused = true }
    check(refused && text(settings) == bad, "left alone: \(bad)")
}
try! installer(.codex).turnOn()
check(installer(.codex).isCurrent, "a missing file is created")
try! installer(.codex).turnOff()
check(value(text(home + "/.codex/hooks.json"))?.count == 0, "and left empty when turned off")

// The other agents
for agent in Agent.allCases where !agent.hasFiles {
    let i = installer(agent)
    check(!i.isOn, "\(agent) starts off")
    try! i.turnOn()
    check(i.isOn && i.isCurrent && i.isPresent, "\(agent) turns on")
    check(!installer(agent, "/New/mochi").isCurrent, "\(agent) notices a moved app")
    try! i.turnOff()
    check(!i.isOn, "\(agent) turns off")
}
let muse = home + "/.config/muse/settings.json"
try! "{\"schema_version\": 1, \"model\": \"x\"}".write(toFile: muse, atomically: true, encoding: .utf8)
try! installer(.muse).turnOn()
check(text(muse).components(separatedBy: "schema_version").count == 2 && !text(muse).contains("async"), "Muse keeps one version and gets no unknown keys")
let gemini = home + "/.gemini/config/hooks.json"
try! "{\"mine\": {\"Stop\": [{\"type\": \"command\", \"command\": \"x\"}]}}".write(toFile: gemini, atomically: true, encoding: .utf8)
try! installer(.antigravity).turnOn()
try! installer(.antigravity).turnOff()
check(text(gemini).contains("\"mine\"") && !text(gemini).contains("\"mochi\""), "Antigravity keeps other hooks")

let patch = home + "/.dsh/cordis.patch.yml"
let yaml = "# mine\n- id: web\n  config:\n    port: 1\n"
try! yaml.write(toFile: patch, atomically: true, encoding: .utf8)
try! installer(.deepseek).turnOn()
try! installer(.deepseek).turnOn()
check(text(patch).hasPrefix(yaml) && text(patch).components(separatedBy: "id: mochi").count == 2, "DeepSeek lines are added once, at the end")
try! installer(.deepseek).turnOff()
check(text(patch) == yaml, "and taken out exactly")
for bad in ["[]", "a: 1\n", "---\n- id: x\n"] {
    try! bad.write(toFile: patch, atomically: true, encoding: .utf8)
    check((try? installer(.deepseek).turnOn()) == nil && text(patch) == bad, "left alone: \(bad.debugDescription)")
}
let own = home + "/.pi/agent/extensions/mochi.js"
try! "export default 1".write(toFile: own, atomically: true, encoding: .utf8)
check((try? installer(.pi).turnOn()) == nil && text(own) == "export default 1", "a plugin of yours with our name is left alone")

// Session files of the desktop apps
func step(_ type: String, _ extra: String = "") -> Data { Data("{\"type\": \"\(type)\", \"status\": \"DONE\", \"created_at\": \"2020-01-01T00:00:00Z\"\(extra)}".utf8) }
let call = step("PLANNER_RESPONSE", ", \"tool_calls\": [{\"name\": \"run\"}]")
func anti(_ lines: [Data], quiet: TimeInterval = 1) -> Status { Transcript.antigravity(lines, modified: now.addingTimeInterval(-quiet), now: now).status }
check(anti([step("USER_INPUT")]) == .working, "Antigravity got a prompt")
check(anti([step("USER_INPUT"), call]) == .working, "Antigravity runs a tool")
check(anti([call], quiet: 100) == .maybeWaiting, "a quiet tool may be a permission prompt")
let wide = step("PLANNER_RESPONSE", ", \"tool_calls\": [{\"name\": \"update_focus\"}, {\"name\": \"run_command\", \"args\": {\"BypassSandbox\": \"true\", \"WaitMsBeforeAsync\": \"10000\"}}]")
check(anti([wide, step("GENERIC")], quiet: 12) == .working, "a command may take as long as it said")
check(anti([wide, step("GENERIC")], quiet: 15) == .needsApproval, "after that it waits for approval")
check(anti([wide, step("GENERIC"), step("SYSTEM_MESSAGE")], quiet: 15) == .needsApproval, "also after a message")
check(anti([wide, step("GENERIC"), step("GENERIC")], quiet: 100) == .working, "approved and answered")
let narrow = step("PLANNER_RESPONSE", ", \"tool_calls\": [{\"name\": \"run_command\", \"args\": {\"WaitMsBeforeAsync\": \"5000\"}}]")
check(anti([narrow], quiet: 60) == .working, "a command in the sandbox needs no approval")
check(anti([step("PLANNER_RESPONSE", ", \"tool_calls\": [{\"name\": \"ask_question\"}]")]) == .needsYou, "Antigravity asks a question")
func cod(_ arguments: String, quiet: TimeInterval) -> Status {
    let lines = [event("task_started"), event("function_call", ["name": "exec_command", "call_id": "1", "arguments": arguments])]
    return Transcript.codex(lines.map { try! JSONSerialization.data(withJSONObject: $0) }, truncated: false, modified: now.addingTimeInterval(-quiet), now: now).status
}
check(cod(#"{"cmd": "x", "sandbox_permissions": "require_escalated", "yield_time_ms": 1000}"#, quiet: 6) == .needsApproval, "Codex waits for approval")
check(cod(#"{"cmd": "x", "sandbox_permissions": "require_escalated"}"#, quiet: 6) == .working, "or may still be running")
check(cod(#"{"cmd": "x", "yield_time_ms": 1000}"#, quiet: 6) == .working, "Codex needs no approval in the sandbox")
hook(.claude, "asks", "PermissionRequest", ago: 0)
check(status("asks") == .needsApproval, "a permission prompt")
store.record(.claude, input: Data(#"{"session_id": "asks", "hook_event_name": "PermissionRequest", "tool_name": "AskUserQuestion"}"#.utf8), now: now)
check(status("asks") == .needsYou, "a question isn't an approval")
check(anti([call, step("GENERIC")]) == .working, "Antigravity goes on after a tool")
check(anti([call, step("GENERIC"), step("PLANNER_RESPONSE"), step("CHECKPOINT")]) == .done, "Antigravity answered")
check(anti([step("USER_INPUT"), step("ERROR_MESSAGE")]) == .done, "Antigravity failed")
check(anti([step("USER_INPUT")], quiet: 3600) == .idle, "Antigravity was cut off")
func put(_ path: String, _ data: Data, ago: TimeInterval) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try! data.write(to: URL(fileURLWithPath: path))
    try! FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ago)], ofItemAtPath: path)
}
put(home + "/.gemini/antigravity/brain/f1/.system_generated/logs/transcript.jsonl", step("USER_INPUT"), ago: 1)
put(home + "/.gemini/antigravity/brain/f1/.system_generated/logs/transcript_full.jsonl", step("USER_INPUT"), ago: 1)
put(home + "/.dsh/sessions/--w-a--/s1/session.v4.jsonl.zstd", Data([1]), ago: 60)
put(home + "/.dsh/sessions/--w-a--/s2/session.v4.jsonl.zstd", Data([1]), ago: 5)
put(home + "/.dsh/sessions/--w-b--/s3/session.v4.jsonl.zstd", Data([1]), ago: 60)
let live = SessionReader(home: home)
func look(after: TimeInterval) -> [String: Session] { Dictionary(uniqueKeysWithValues: live.scan(now: now.addingTimeInterval(after)).map { ($0.id, $0) }) }
let files = look(after: 0)
check(files["f1"]?.status == .working && files["f1"]?.agent == .antigravity, "Antigravity needs no hook")
check(files["s1"] == nil && files["s2"]?.status == .idle, "a DeepSeek session that was only opened isn't working")
check(!live.changed(), "nothing has changed yet")
let zstd = home + "/.dsh/sessions/--w-a--/s2/session.v4.jsonl.zstd", other = home + "/.dsh/sessions/--w-b--/s3/session.v4.jsonl.zstd"
put(other, Data([1, 2]), ago: -1)
check(live.changed(), "a change is noticed")
check(look(after: 1)["s3"]?.status == .idle, "one write after a rest is only the session being opened")
put(zstd, Data([1, 2]), ago: -1)
check(look(after: 1)["s2"]?.status == .working, "DeepSeek is working while it keeps writing")
check(look(after: 40)["s2"]?.status == .done, "and done when it stops")
store.record(.deepseek, input: Data(#"{"session_id": "s1", "hook_event_name": "PermissionRequest", "cwd": "/w/a"}"#.utf8), now: now)
check(scan()["s2"] == nil && scan()["s1"]?.status == .needsApproval, "a hook knows better than the file")
store.record(.antigravity, input: Data(#"{"conversationId": "f1", "hookEventName": "Stop", "fullyIdle": true}"#.utf8), now: now)
check(scan()["f1"]?.status == .done && store.latest(.antigravity)?.kind == .done, "Antigravity's file and hook are one session")

// Hooks left by the old name
let past = home + "/past"
try! FileManager.default.createDirectory(atPath: past + "/.claude", withIntermediateDirectories: true)
let before = "{\n  \"model\": \"x\"\n}\n"
try! before.write(toFile: past + "/.claude/settings.json", atomically: true, encoding: .utf8)
let oldBrand = HookInstaller.Brand(name: "AgentShelf", key: "agentshelf")
for agent in Agent.allCases where agent != .codex { try! HookInstaller(agent: agent, home: past, program: "/A/AgentShelf", brand: oldBrand).turnOn() }
OldName.moveHooks(home: past, program: "/A/mochi")
check(Agent.allCases.allSatisfy { agent in
    let new = HookInstaller(agent: agent, home: past, program: "/A/mochi")
    return new.isOn == (agent != .codex) && (agent == .codex || new.isCurrent) && !HookInstaller(agent: agent, home: past, program: "", brand: oldBrand).isOn
}, "hooks move to the new name, and only those that were on")
let leftovers = FileManager.default.enumerator(atPath: past)!.compactMap { $0 as? String }.filter { !$0.hasSuffix("-backup") }
    .filter { (FileManager.default.contents(atPath: past + "/" + $0).map { String(decoding: $0, as: UTF8.self) } ?? "").lowercased().contains("agentshelf") || $0.contains("agentshelf") }
check(leftovers.isEmpty, "nothing of the old name is left \(leftovers)")
try! HookInstaller(agent: .claude, home: past, program: "/A/mochi").turnOff()
check(text(past + "/.claude/settings.json") == before, "and the settings are as they were")

// Codex in VS Code: one server for all folders
let server = AgentProcess(agent: .codex, pid: 90, cwd: "/", host: "code")
let inEditor = Session(agent: .codex, id: "e", folderKey: "-w-a", status: .working, since: now, origin: .editor, cwd: "/w/a")
check(Board(sessions: [inEditor], processes: [server]).processes[90]?.cwd == "/w/a", "an editor's session goes to its server")
check(Board(sessions: [inEditor], processes: []).homeless.count == 1, "and nowhere without one")

func report(_ agent: Agent, _ d: [String: Any], pid: Int32? = nil, host: String? = nil) {
    store.record(agent, input: try! JSONSerialization.data(withJSONObject: d), now: now, place: { (pid, host) })
}
report(.antigravity, ["conversationId": "c1", "hookEventName": "PreInvocation", "workspacePaths": ["/w"]], host: "com.google.antigravity")
check(scan()["c1"]?.status == .working && scan()["c1"]?.cwd == "/w", "Antigravity is working")
report(.antigravity, ["conversationId": "c1", "hookEventName": "Stop", "fullyIdle": false], host: "com.google.antigravity")
check(scan()["c1"]?.status == .working, "Antigravity stopped with work left")
report(.antigravity, ["conversationId": "c1", "hookEventName": "Stop", "fullyIdle": true], host: "com.google.antigravity")
check(scan()["c1"]?.status == .done, "Antigravity is done")
report(.workbuddy, ["session_id": "w1", "hook_event_name": "PermissionRequest"], host: "wb")
check(scan()["w1"]?.shown(lastSeen: now.addingTimeInterval(99)) == .maybeWaiting, "WorkBuddy softens an approval after a visit")
report(.workbuddy, ["session_id": "w1", "hook_event_name": "PostToolUse", "at": now.timeIntervalSince1970 + 1], host: "wb")
check(scan()["w1"]?.status == .working, "a finished tool means it goes on")
report(.opencode, ["session_id": "o1", "hook_event_name": "Stop", "cwd": "/p", "at": now.timeIntervalSince1970 - 9], pid: 50)
report(.opencode, ["session_id": "o2", "hook_event_name": "UserPromptSubmit", "cwd": "/p"], pid: 50)
report(.pi, ["session_id": "p1", "hook_event_name": "Stop", "cwd": "/q"], pid: 60, host: "term")
report(.muse, ["session_id": "m1", "hook_event_name": "Stop", "cwd": "/z"])
let placed = Board(sessions: scan().values.filter { !$0.agent.hasFiles }, processes: [
    AgentProcess(agent: .opencode, pid: 50, cwd: "/p", host: "term"), AgentProcess(agent: .pi, pid: 61, cwd: "/q", host: "term"),
])
check(placed.processes[50]?.id == "o2" && placed.processes[61]?.id == "p1", "sessions go to their process, the newest first")
check(placed.apps["com.google.antigravity"]?.count == 1 && placed.apps["term"] == nil, "app sessions go to their app")
check(placed.unplaced.contains { $0.id == "m1" } && !placed.unplaced.contains { ["o1", "o2", "p1", "c1"].contains($0.id) }, "one with no app is kept aside")

// The overview
func win(_ id: UInt32, _ pid: Int32, on: Bool = true, layer: Int = 0, _ w: CGFloat = 1000, _ h: CGFloat = 700, title: String = "") -> WindowInfo {
    WindowInfo(id: id, pid: pid, layer: layer, frame: CGRect(x: 0, y: 0, width: w, height: h), onScreen: on, title: title)
}
let list = [win(1, 7), win(2, 5), win(3, 7), win(4, 7, layer: 3), win(5, 7, 60, 40), win(6, 9), win(7, 7, on: false),
            win(8, 8, on: false, 3000, 900), win(9, 8, on: false, title: "Chat")]
check(Windows.pick(list, pids: [5, 7, 8]).map(\.id) == [2, 1, 3, 9], "only agent windows, and one for an app with none in sight")
let area = CGRect(x: 48, y: 48, width: 1600, height: 900)
for n in 1...14 {
    let sizes = (0..<n).map { [CGSize(width: 1400, height: 900), CGSize(width: 700, height: 1000), CGSize(width: 2400, height: 800), CGSize(width: 300, height: 200)][$0 % 4] }
    let f = Windows.layout(sizes, in: area, gap: 32, label: 34)
    let inside = f.allSatisfy { $0.minX >= 47 && $0.maxX <= 1649 && $0.minY >= 47 && $0.maxY + 34 <= 949 }
    let apart = f.indices.allSatisfy { i in f.indices.allSatisfy { i == $0 || !f[i].insetBy(dx: -10, dy: -10).intersects(f[$0]) } }
    let shaped = zip(f, sizes).allSatisfy { abs($0.width / $0.height - $1.width / $1.height) < 0.01 && $0.height <= $1.height + 0.01 }
    check(f.count == n && inside && apart && shaped, "\(n) windows fit without overlapping")
}
let grid = Windows.layout(Array(repeating: CGSize(width: 1000, height: 700), count: 6), in: area, gap: 32, label: 34)
check(Set(grid.map(\.minY)).count == 2, "six windows make two rows")
check(Windows.next(from: 0, dx: 1, dy: 0, grid) == 1 && Windows.next(from: 1, dx: 0, dy: 1, grid) == 4 && Windows.next(from: 0, dx: -1, dy: 0, grid) == 0, "arrow keys")
check(Windows.layout([], in: area, gap: 32, label: 34).isEmpty, "no windows")

try checkPresentation()
try checkWatcher()
try checkWindows()
try checkHooks()
try checkStatuses()

try? FileManager.default.removeItem(atPath: home)
print(failures == 0 ? "All passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
