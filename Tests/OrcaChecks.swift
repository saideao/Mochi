import Foundation
import SQLite3

func checkOrca() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("mochi-orca-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let path = dir.appendingPathComponent("sessions.db").path
    check(OrcaActivity.read(path) == nil && !fm.fileExists(atPath: path), "missing Orca files are never created")
    var db: OpaquePointer?
    guard sqlite3_open(path, &db) == SQLITE_OK else { check(false, "create Orca fixture"); return }
    defer { sqlite3_close(db) }
    func write(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }
    try write("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE agent_session_tabs(session_id TEXT);
        CREATE TABLE agent_session_background(session_id TEXT);
        CREATE TABLE journal_chat_state(session_id TEXT, epoch INTEGER);
        CREATE TABLE journal_items(session_id TEXT, epoch INTEGER, hidden INTEGER, kind TEXT,
            lifecycle_state TEXT, sequence INTEGER, sequence_index INTEGER, ordinal INTEGER);
        CREATE TABLE agent_session_records(session_id TEXT, record_json TEXT);
        INSERT INTO agent_session_tabs VALUES ('a'), ('b'), ('c'), ('d');
        INSERT INTO agent_session_background VALUES ('b'), ('e');
        INSERT INTO journal_chat_state VALUES ('a',2), ('b',2), ('e',1);
        INSERT INTO journal_items VALUES ('a',1,0,'approval','pending',1,1,1),
            ('b',2,0,'question','pending',2,1,1), ('e',1,0,'approval','pending',1,0,1);
        INSERT INTO agent_session_records VALUES
          ('a','{"location":{"executionHostId":"local"},"lastTurn":{"state":"open","at":10000},"providerHandleChain":[{"handle":{"threadId":"c1"}}]}'),
          ('b','{"location":{"executionHostId":"local"},"lastTurn":{"state":"open","at":10000},"providerHandleChain":[{"handle":{"sessionId":"c2"}}]}'),
          ('c','{"location":{"executionHostId":"remote"},"lastTurn":{"state":"open","at":10000}}'),
          ('d','{"location":{"executionHostId":"local"},"lastTurn":{"state":"settled","at":10000}}'),
          ('e','{"location":{"executionHostId":"local"},"lastTurn":{"state":"open","at":10000}}'),
          ('archived','{"location":{"executionHostId":"local"},"lastTurn":{"state":"open","at":10000}}');
        """)
    let rows = OrcaActivity.read(path) ?? []
    check(rows.map(\.status) == [.working, .needsYou, .done, .needsApproval], "Orca uses visible local sessions and the current prompt epoch")
    let seen = Date(timeIntervalSince1970: 21)
    check(rows.first(where: { $0.status == .done })?.shown(lastSeen: seen) == .idle, "old Orca completions are quiet")
    let hook = Session(agent: .codex, id: "c1", folderKey: "", status: .needsApproval, since: seen, origin: .other)
    check(OrcaActivity.merged(rows, reports: [hook], lastSeen: seen) == [.needsApproval, .needsYou, .idle, .needsApproval],
          "a native Orca turn and a more recent hook count once, preserving approval")
    var hosted = hook
    hosted.host = OrcaActivity.bundleID
    hosted.origin = .desktop
    hosted.pid = 27
    let direct = Board(sessions: [hosted], processes: [])
    check(direct.apps[OrcaActivity.bundleID] == [hosted] && direct.all.count == 1,
          "an embedded desktop agent uses its reported Orca host even with native status off")
    let process = AgentProcess(agent: .codex, pid: 27, cwd: "/tmp", host: OrcaActivity.bundleID)
    let terminal = Board(sessions: [hosted], processes: [process])
    check(terminal.sessions(for: 27) == [hosted] && terminal.all.count == 1,
          "a hook in an Orca terminal is shown exactly once")

    let suite = "mochi-orca-test-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([OrcaActivity.bundleID: true], forKey: "apps")
    var seenChange = false
    var monitor: OrcaMonitor!
    monitor = OrcaMonitor(path: path, defaults: defaults) { seenChange = monitor.activities?.first?.status == .done }
    var inspected = false
    func visible() -> Bool { inspected = true; return true }
    monitor.update(visible: visible())
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
    check(!monitor.nativeStatus && !inspected && monitor.activities == nil,
          "an existing visible Orca preference does not opt in or even probe for a native source")
    monitor.nativeStatus = true
    check(OrcaMonitor(path: path, defaults: defaults) {}.nativeStatus, "opting into native status survives relaunch")
    monitor.update(visible: false)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
    check(monitor.activities == nil, "an opted-in monitor stays dormant while Orca is absent or excluded")
    monitor.update(visible: true)
    let until = Date(timeIntervalSinceNow: 2)
    while monitor.activities == nil, Date() < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(monitor.activities == rows, "an active Orca monitor takes a snapshot")
    try write("UPDATE agent_session_records SET record_json = replace(record_json,'open','settled') WHERE session_id='a'")
    let end = Date(timeIntervalSinceNow: 1)
    while !seenChange, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    check(seenChange, "Orca reports a write without polling or launching a CLI")
    monitor.update(visible: false)
    check(monitor.activities == nil && monitor.nativeStatus, "hiding Orca clears native reports without losing the preference")
    monitor.update(visible: true)
    monitor.nativeStatus = false
    try write("UPDATE agent_session_records SET record_json = replace(record_json,'settled','open') WHERE session_id='a'")
    monitor.update(visible: true, now: Date(timeIntervalSinceNow: 90))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
    check(monitor.activities == nil && !OrcaMonitor(path: path, defaults: defaults) {}.nativeStatus,
          "turning off suppresses a queued read, subsequent writes and recovery ticks, including after relaunch")
    check(defaults.dictionary(forKey: "apps")?[OrcaActivity.bundleID] as? Bool == true,
          "native preference leaves generic Orca visibility unchanged")
    try write("DROP TABLE journal_items")
    check(OrcaActivity.read(path) == nil, "unknown Orca schema leaves hooks available")
}
