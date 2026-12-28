import Foundation

/// Exercise only throwaway installations, including callbacks from an already-loaded plugin.
func checkHooks() throws {
    try checkHookSignal()
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mochi-hooks-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    func installer(_ agent: Agent, _ program: String = "/A/mochi") -> HookInstaller {
        HookInstaller(agent: agent, home: root.path, program: program)
    }
    func write(_ path: String, _ text: String) throws {
        try fm.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

    // Exercise the regular bundle layout, including shell quoting and a custom
    // installation path that still refers to the same executable.
    let home = root.path + "/User's Home"
    let apps = home + "/Applications"
    let installed = apps + "/Mochi.app/Contents/MacOS/mochi"
    let custom = home + "/Tools/Mochi.app/Contents/MacOS/mochi"
    try write(installed, "#!/bin/sh\n")
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installed)
    try fm.createDirectory(atPath: home + "/Tools", withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: home + "/Tools/Mochi.app", withDestinationPath: "../Applications/Mochi.app")
    check(HookStore(home: home).folder == home + "/Library/Application Support/Mochi/events",
          "Mochi stores its events under its own Application Support directory")
    for agent in Agent.allCases {
        try HookInstaller(agent: agent, home: home, program: custom).turnOn()
    }
    let lowercase = apps + "/mochi.app/Contents/MacOS/mochi"
    let caseHome = root.path + "/case"
    let initial = HookInstaller(agent: .codex, home: caseHome, program: lowercase)
    try initial.turnOn()
    let previousText = read(initial.path)
    let updated = HookInstaller(agent: .codex, home: caseHome, program: installed)
    let sameFile = fm.fileExists(atPath: lowercase)
    check(updated.isCurrent == sameFile, "Mochi.app casing follows the actual installation volume")
    try updated.turnOn()
    check(updated.isCurrent && (sameFile ? read(updated.path) == previousText && !fm.fileExists(atPath: updated.backup)
                                        : read(updated.backup) == previousText && read(updated.path).contains("/Mochi.app/")),
          "case-only path differences preserve valid commands and repair missing ones")
    for agent in Agent.allCases {
        let hook = HookInstaller(agent: agent, home: home, program: installed)
        let source = agent == .deepseek ? home + "/Library/Application Support/Mochi/deepseek.mjs" : hook.path
        let before = read(source)
        if agent == .codex {
            let review = hook.codexReview
            check(review?.events == ["UserPromptSubmit", "PermissionRequest", "Stop"], "guide follows installed Codex event order")
            check(review?.commands.count == 1 && review?.commands.first?.contains("/Tools/Mochi.app/Contents/MacOS/mochi") == true,
                  "guide preserves a verified custom installation path and shows a shared command once")
            check(read(source) == before && !fm.fileExists(atPath: hook.backup), "opening the guide leaves hooks untouched")
        }
        check(hook.isOn && hook.isCurrent && before.contains("/Tools/Mochi.app/Contents/MacOS/mochi"),
              "\(agent) recognizes the installed app through a user-created link")
        try hook.turnOn()
        check(read(source) == before && !fm.fileExists(atPath: hook.backup),
              "\(agent) leaves the trusted command or plugin byte-for-byte unchanged")
        try hook.turnOff()
        check(!hook.isOn, "Mochi can disable a \(agent) hook")
        try hook.turnOn()
        check(hook.isCurrent && read(source).contains("/Applications/Mochi.app/Contents/MacOS/mochi"),
              "\(agent) new hooks use the current installation path")
        if agent == .codex {
            let review = hook.codexReview
            check(review?.commands.first?.hasSuffix("Mochi.app/Contents/MacOS/mochi' --hook codex") == true,
                  "fresh Codex setup shows the Mochi command")
        }
        let moved = HookInstaller(agent: agent, home: home, program: "/new/mochi")
        check(moved.isOn && !moved.isCurrent, "\(agent) still detects a moved mochi executable")
        try moved.turnOff()
        check(!hook.isOn, "an old mochi location can be removed for \(agent)")
    }
    let migratedHome = root.path + "/relocated"
    let stale = HookInstaller(agent: .codex, home: migratedHome, program: "/missing/mochi")
    try stale.turnOn()
    let fixed = HookInstaller(agent: .codex, home: migratedHome, program: installed)
    check(fixed.isOn && !fixed.isCurrent, "a missing executable is not accepted as the installed copy")
    check(fixed.codexReview == nil, "guide never recommends trusting a broken link")
    try fixed.turnOn()
    check(fixed.isCurrent && read(fixed.backup).contains("/missing/mochi") && !read(fixed.path).contains("/missing/mochi"),
          "a broken Codex command is backed up and updated to the current location")

    let reviewHook = installer(.codex, installed)
    check(reviewHook.codexReview == nil, "guide has no command for disabled hooks")
    let userHooks = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"my-custom-handler"}]}]}}"#
    try write(reviewHook.path, userHooks)
    try reviewHook.turnOn()
    check(reviewHook.codexReview?.commands.count == 1 && reviewHook.codexReview?.commands.first?.contains("my-custom-handler") == false,
          "guide omits unrelated user commands")
    let incomplete = read(reviewHook.path).replacingOccurrences(of: "PermissionRequest", with: "DifferentEvent")
    try write(reviewHook.path, incomplete)
    check(reviewHook.isOn && reviewHook.codexReview == nil && read(reviewHook.path) == incomplete,
          "partial configuration shows no trust recommendation and is not rewritten")
    check(HookInstaller(agent: .claude, home: home, program: installed).codexReview == nil,
          "Codex review is not offered for other agents")

    let named = installer(.antigravity)
    let conflict = #"{"mochi":{"Stop":[{"type":"command","command":"my-personal-script"}]}}"#
    try write(named.path, conflict)
    check(!named.isOn && (try? named.turnOn()) == nil && read(named.path) == conflict,
          "an unrelated Antigravity group named mochi is left untouched")
    let original = #"{"mine":{"Stop":[{"type":"command","command":"my-personal-script"}]}}"#
    try write(named.path, original)
    try named.turnOn()
    let shared = read(named.path).replacingOccurrences(of: #""PreInvocation": ["#, with: #""PreInvocation": [{"type":"command","command":"another-script"},"#)
    try write(named.path, shared)
    try named.turnOff()
    check(!named.isOn && read(named.path).contains("another-script") && read(named.path).contains("my-personal-script"),
          "a shared Antigravity group keeps the user's handlers")
    check(read(named.backup) == original && read(named.path + ".mochi-latest-backup") == shared,
          "the initial backup survives and the latest edit is backed up too")
    let mode = try fm.attributesOfItem(atPath: named.backup)[.posixPermissions] as? Int
    check(mode == 0o600, "hook backups are private")

    let claude = installer(.claude)
    let wrapper = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"wrapper '/A/mochi' --hook claude"}]}]}}"#
    try write(claude.path, wrapper)
    check(!claude.isOn, "a command mentioning Mochi is not automatically owned by Mochi")
    try claude.turnOn()
    try installer(.claude, "/new/mochi").turnOn()
    try claude.turnOff()
    check(read(claude.path).contains("wrapper") && read(claude.backup) == wrapper, "moves preserve wrappers and the initial backup")

    let store = HookStore(home: root.path)
    let input = Data(#"{"session_id":"test","hook_event_name":"UserPromptSubmit","cwd":"/work"}"#.utf8)
    for agent in [Agent.codebuddy, .qwen, .kimi] {
        let hook = installer(agent, "/A/mochi")
        let path = root.path + (agent == .kimi ? "/.kimi-code/config.toml" : "/.\(agent.rawValue)/settings.json")
        check(hook.path == path, "\(agent) uses the supplied home directory")
        try hook.turnOn()
        let installed = read(path)
        if agent == .kimi {
            check(agent.answer(input).isEmpty, "Kimi receives no additional context from the status hook")
            check(installed.components(separatedBy: "[[hooks]]").count == 8 &&
                  installed.components(separatedBy: "timeout = 5").count == 8 &&
                  ["PermissionResult", "Interrupt", "StopFailure"].allSatisfy { installed.contains("event = \"\($0)\"") } &&
                  !installed.contains("type =") && !installed.contains("async"), "Kimi Code uses seven native hook tables")
        } else {
            let entries = Transcript.object(Data(installed.utf8))?["hooks"] as? [String: Any]
            check(entries?.keys.sorted() == ["PermissionRequest", "PostToolUse", "Stop", "UserPromptSubmit"] &&
                  !installed.contains("async"), "\(agent) installs its four Claude-style hook groups")
        }
        func send(_ event: String, _ id: String = "main", tool: String = "Bash") {
            let payload = ["session_id": "agent-test", "hook_event_name": event, "agent_id": id, "tool_name": tool]
            hook.recordIfEnabled(input: try! JSONSerialization.data(withJSONObject: payload))
        }
        func state() -> HookEvent.Kind? { store.event(agent, "agent-test")?.kind }
        send("PermissionRequest")
        send("Stop", "child-1")
        check(state() == .permission, "\(agent) ignores a child event sharing the main session id")
        if agent == .qwen {
            send("PermissionRequest", tool: "ask_user_question")
            check(state() == .question, "Qwen's ask_user_question is a question")
        }
        send(agent == .kimi ? "PermissionResult" : "PostToolUse")
        check(state() == .working, "\(agent) returns to working after approval or tool completion")
        send(agent == .kimi ? "Interrupt" : "Stop")
        check(state() == .done, "\(agent) reports an interrupted or finished turn")
        try hook.turnOff()
        send("UserPromptSubmit")
        check(state() == nil, "\(agent) stops receiving hooks after removal")
    }
    let kimiHome = root.path + "/kimi custom"
    let kimi = HookInstaller(agent: .kimi, home: root.path, program: "/A/It's mochi/mochi", environment: ["KIMI_CODE_HOME": kimiHome])
    check(kimi.path == kimiHome + "/config.toml" &&
          HookInstaller(agent: .kimi, home: root.path, program: "/A/mochi", environment: ["KIMI_CODE_HOME": ""]).path ==
          installer(.kimi).path, "Kimi supports a custom or empty KIMI_CODE_HOME")
    let userTOML = "# keep\r\ndefault_model = \"mine\"\r\n[providers.local]\r\nmodels = [\"a\", \"b\"]\r\n[[hooks]]\r\nevent = 'Stop'\r\ncommand = 'my-command'"
    try write(kimi.path, userTOML)
    try kimi.turnOn()
    let active = read(kimi.path)
    check(kimi.isCurrent && active.hasPrefix(userTOML) && read(kimi.backup) == userTOML, "Kimi preserves existing hook tables and CRLF")
    try kimi.turnOff()
    check(read(kimi.path) == userTOML, "Kimi round-trips a file without a final newline")
    try kimi.turnOn()
    let editedTOML = active.replacingOccurrences(of: "timeout = 5", with: "timeout = 8")
    try write(kimi.path, editedTOML)
    check((try? kimi.turnOn()) == nil && (try? kimi.turnOff()) == nil && read(kimi.path) == editedTOML,
          "Kimi never replaces or removes a customized mochi block")
    for unsupported in ["hooks = []", "[ hooks ]\nevent = 'Stop'", "hooks.disabled = true", "model = '''abc\nxyz'''", "broken = ["] {
        try write(kimi.path, unsupported)
        check((try? kimi.turnOn()) == nil && read(kimi.path) == unsupported, "Kimi leaves unsupported TOML untouched")
    }
    for agent in [Agent.claude, .codex] {
        let hook = installer(agent)
        try hook.turnOn()
        hook.recordIfEnabled(input: input, place: { (9, "host.app") })
        let event = store.event(agent, "test")
        check(event?.host == "host.app" && event?.pid == 9, "\(agent) keeps caller information before a transcript exists")
        let child = agent == .claude ? #""agent_id":"a1""# : #""source":{"subagent":{"agent":"a1"}}"#
        hook.recordIfEnabled(input: Data(#"{"session_id":"test","hook_event_name":"Stop",\#(child)}"#.utf8))
        check(store.event(agent, "test") == event, "\(agent) child events cannot replace a main session")
        try hook.turnOff()
    }
    for agent in [Agent.pi, .opencode] {
        let plugin = installer(agent)
        try plugin.turnOn()
        let original = read(plugin.path)
        let custom = original + "\n// my custom code\n"
        try write(plugin.path, custom)
        check((try? plugin.turnOn()) == nil && (try? plugin.turnOff()) == nil && read(plugin.path) == custom,
              "\(agent) will not replace or remove a modified plugin")
        try write(plugin.path, original)
        let moved = installer(agent, "/new location/mochi")
        try moved.turnOn()
        check(moved.isCurrent && read(plugin.backup) == original, "\(agent) can safely update an unmodified plugin")
        moved.recordIfEnabled(input: input)
        check(store.event(agent, "test")?.kind == .working, "\(agent) accepts events when enabled")
        try moved.turnOff()
        moved.recordIfEnabled(input: input)
        check(!moved.isOn && store.event(agent, "test") == nil, "\(agent) ignores a delayed callback after uninstall")

        let changedBehavior: String
        if agent == .pi {
            changedBehavior = original.replacingOccurrences(of: #"tell("Question")"#, with: #"tell("PermissionRequest")"#)
        } else {
            changedBehavior = original.replacingOccurrences(of: "      report(id, \"PermissionRequest\", cwd)\n      break\n", with: "")
                .replacingOccurrences(of: #"report(id, "Question", cwd)"#, with: #"report(id, "PermissionRequest", cwd)"#)
        }
        try write(plugin.path, changedBehavior)
        check(plugin.isOn && !plugin.isCurrent, "\(agent) detects modified question handling")
        check((try? moved.turnOn()) == nil && (try? moved.turnOff()) == nil && read(plugin.path) == changedBehavior,
              "\(agent) protects a plugin with only an inline behavior change")
        let second = installer(agent, "/Other/Mochi.app/Contents/MacOS/mochi")
        try write(plugin.path, original)
        try second.turnOn()
        let secondScript = read(plugin.path)
        try moved.turnOn()
        check(moved.isCurrent && read(plugin.path + ".mochi-latest-backup") == secondScript && read(plugin.backup) == original,
              "\(agent) preserves the initial and most recent backup after repeated moves")
        try moved.turnOff()
    }

    let dsh = installer(.deepseek)
    let script = root.path + "/Library/Application Support/Mochi/deepseek.mjs"
    try write(dsh.path, "unsupported: true\n")
    check((try? dsh.turnOn()) == nil && !fm.fileExists(atPath: script), "invalid YAML leaves no orphaned script")
    let duplicate = "- insert:\n    - id: 'mochi' # mine\n      name: custom\n"
    try write(dsh.path, duplicate)
    check((try? dsh.turnOn()) == nil && read(dsh.path) == duplicate, "DeepSeek refuses a conflicting plugin id")
    let yaml = "- id: web\n  config:\n    port: 1\n"
    let blocked = HookInstaller(agent: .deepseek, home: root.path + "/blocked", program: "/A/mochi")
    try write(blocked.path, yaml)
    try write(blocked.backup, "first backup")
    try fm.createDirectory(atPath: blocked.path + ".mochi-latest-backup", withIntermediateDirectories: true)
    check((try? blocked.turnOn()) == nil && read(blocked.path) == yaml &&
          !fm.fileExists(atPath: root.path + "/blocked/Library/Application Support/Mochi/deepseek.mjs"),
          "DeepSeek rolls back script installation if writing the settings backup fails")
    try write(dsh.path, yaml)
    try dsh.turnOn()
    let crlf = read(dsh.path).replacingOccurrences(of: "\n", with: "\r\n")
    try write(dsh.path, crlf)
    check(dsh.isCurrent, "CRLF keeps the DeepSeek patch recognizable")
    try dsh.turnOff()
    check(!dsh.isOn && !fm.fileExists(atPath: script) && read(dsh.path) == yaml.replacingOccurrences(of: "\n", with: "\r\n"),
          "DeepSeek removes the reference and script without reformatting the user's YAML")
    try dsh.turnOn()
    let edited = read(dsh.path).replacingOccurrences(of: "id: mochi", with: "id: custom")
    try write(dsh.path, edited)
    check((try? dsh.turnOff()) == nil && read(dsh.path) == edited && fm.fileExists(atPath: script),
          "an edited patch cannot be silently detached from its script")

    let legacy = HookInstaller(agent: .pi, home: root.path, program: "/A/AgentShelf", brand: .init(name: "AgentShelf", key: "agentshelf"))
    try legacy.turnOn()
    let changed = read(legacy.path) + "\n// custom\n"
    try write(legacy.path, changed)
    OldName.moveHooks(home: root.path, program: "/A/mochi")
    check(!installer(.pi).isOn && read(legacy.path) == changed, "migration skips a customized legacy plugin")

    func report(_ event: String, _ at: Int) {
        store.record(.pi, input: Data(#"{"session_id":"test","hook_event_name":"\#(event)","at":\#(at)}"#.utf8))
    }
    report("Question", 100)
    report("SessionEnd", 99)
    check(store.event(.pi, "test")?.kind == .question, "an old SessionEnd cannot delete a newer question")
    report("SessionEnd", 101)
    report("Question", 100)
    check(store.event(.pi, "test") == nil && store.latest(.pi) == nil, "a delayed question cannot reopen a closed session")
    report("UserPromptSubmit", 102)
    check(store.event(.pi, "test")?.kind == .working, "a new turn can reopen a closed session")

    let now = Date()
    for agent in [Agent.muse, .workbuddy, .opencode] {
        let session = HookEvent(kind: .permission, at: now).session(agent: agent, id: "1")
        check(session.shown(lastSeen: now) == .needsApproval &&
              session.shown(lastSeen: now.addingTimeInterval(11)) == (agent == .opencode ? .needsApproval : .maybeWaiting),
              "\(agent) follows its own approval acknowledgement behavior")
    }
}

/// Keep the fixture short enough for Darwin's sockaddr_un even when TMPDIR is long.
func checkHookSignal() throws {
    let fm = FileManager.default
    let home = "/private/tmp/mochi-\(UUID().uuidString.prefix(18))"
    try fm.createDirectory(atPath: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(atPath: home) }
    let store = HookStore(home: home)
    let folder = store.folder
    let socket = folder + "/.mochi-signal"
    let start = Data(#"{"session_id":"live_1","hook_event_name":"UserPromptSubmit"}"#.utf8)
    let hook = HookInstaller(agent: .pi, home: home, program: "/A/mochi")
    check(HookSignal(folder: folder) { _ in } == nil && !fm.fileExists(atPath: folder),
          "listening does not create a directory before the first hook")
    hook.recordIfEnabled(input: start)
    check(store.event(.pi, "live_1") == nil && store.latest(.pi) == nil &&
          store.sessions(now: Date(), recent: 60).isEmpty && !fm.fileExists(atPath: folder),
          "reading events and receiving a disabled callback leave the directory absent")
    let legacy = HookInstaller(agent: .pi, home: home, program: "/A/AgentShelf",
                               brand: .init(name: "AgentShelf", key: "agentshelf"))
    try legacy.turnOn()
    check(!fm.fileExists(atPath: folder), "installing a legacy hook leaves Mochi's event directory absent")
    try "keep".write(toFile: hook.path, atomically: true, encoding: .utf8)
    check((try? hook.turnOn()) == nil && !fm.fileExists(atPath: folder),
          "a failed installation leaves the event directory absent")
    try fm.removeItem(atPath: hook.path)

    let standalone = HookStore(home: home + "/standalone")
    standalone.record(.pi, input: start)
    check(standalone.event(.pi, "live_1")?.kind == .working &&
          !fm.fileExists(atPath: standalone.folder + "/.mochi-signal"),
          "a hook saves its file with no listener and creates no socket")

    try hook.turnOn()
    let created = try fm.attributesOfItem(atPath: folder)
    let contents = try fm.contentsOfDirectory(atPath: folder)
    check(created[.posixPermissions] as? Int == 0o700 && contents.isEmpty,
          "the first enabled hook prepares a private, empty directory before any callback")
    try "keep".write(toFile: socket, atomically: true, encoding: .utf8)
    store.prepareForListening()
    let existing = try fm.attributesOfItem(atPath: folder)
    check(created[.systemFileNumber] as? UInt64 == existing[.systemFileNumber] as? UInt64,
          "preparing an existing event directory keeps it in place")
    check(HookSignal(folder: folder) { _ in } == nil && (try? String(contentsOfFile: socket, encoding: .utf8)) == "keep",
          "an unrelated file at the signal path survives")
    try fm.removeItem(atPath: socket)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
    store.prepareForListening()
    check(HookSignal(folder: folder) { _ in } == nil, "the listener requires a private directory")
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
    var paths: [String] = []
    var sawCommittedFile = false
    guard let listener = HookSignal(folder: folder, receive: { path in
        paths.append(path)
        sawCommittedFile = Thread.isMainThread && store.event(.pi, "live_1")?.kind == .done
    }) else {
        if errno == EPERM || errno == EACCES {
            print("SKIP local hook delivery: this environment prohibits Unix socket binding")
        } else {
            check(false, "the local hook listener can bind")
        }
        return
    }
    withExtendedLifetime(listener) {
        check(HookSignal(folder: folder) { _ in } == nil, "a second listener cannot displace the first")
        HookSignal.post("pi-../outside", folder: folder)
        HookSignal.post("other-live_1", folder: folder)
        hook.recordIfEnabled(input: Data(#"{"session_id":"live_1","hook_event_name":"Stop"}"#.utf8))
        let deadline = Date().addingTimeInterval(1)
        while paths.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(sawCommittedFile && paths == [folder + "/pi-live_1"], "only the first committed hook path reaches the main queue")
    }
}
