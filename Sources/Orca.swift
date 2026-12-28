import Foundation
import SQLite3

/// Native Orca tabs have their own turn lifecycle. Ask SQLite for status
/// columns only. No command, conversation text or network access is needed.
struct OrcaActivity: Equatable {
    static let bundleID = "com.stablyai.orca"
    let status: Status
    let updatedAt: Date
    let providerID: String?

    static func merged(_ native: [Self], reports: [Session], lastSeen: Date) -> [Status] {
        let latest = Dictionary(reports.map { ($0.id, $0) }, uniquingKeysWith: { $0.since >= $1.since ? $0 : $1 })
        return native.map { item in
            guard let id = item.providerID, let report = latest[id],
                  report.since >= item.updatedAt, report.status != .idle else {
                return item.shown(lastSeen: lastSeen)
            }
            // An explicit pending decision in Orca outranks a progress update.
            if item.status >= .needsYou && report.status == .working { return item.status }
            return report.shown(lastSeen: lastSeen)
        }
    }

    func shown(lastSeen: Date) -> Status {
        if status == .done, lastSeen.timeIntervalSince(updatedAt) > 10 { return .idle }
        return status
    }

    // Restrict to local tabs/background workers. The pending-item lookup uses
    // Orca's partial index and ignores questions from previous chat epochs.
    private static let sql = """
        WITH visible AS (
            SELECT session_id FROM agent_session_tabs
            UNION SELECT session_id FROM agent_session_background
        )
        SELECT json_extract(r.record_json, '$.lastTurn.state'),
               json_extract(r.record_json, '$.lastTurn.at'),
               (SELECT i.kind FROM journal_items i
                WHERE i.session_id = r.session_id AND i.epoch = c.epoch
                  AND i.hidden = 0 AND i.kind IN ('approval','question')
                  AND i.lifecycle_state = 'pending'
                ORDER BY i.sequence DESC, i.sequence_index DESC, i.ordinal DESC LIMIT 1),
               coalesce(json_extract(r.record_json,'$.providerHandleChain[#-1].handle.threadId'),
                        json_extract(r.record_json,'$.providerHandleChain[#-1].handle.sessionId'))
        FROM visible v JOIN agent_session_records r USING(session_id)
        LEFT JOIN journal_chat_state c USING(session_id)
        WHERE json_extract(r.record_json, '$.location.executionHostId') = 'local'
        ORDER BY r.session_id
        """

    static func read(_ path: String) -> [Self]? {
        // Do not create a database or its WAL sidecars when Orca is absent.
        guard FileManager.default.fileExists(atPath: path),
              FileManager.default.fileExists(atPath: path + "-shm") else { return nil }
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              sqlite3_db_readonly(db, "main") == 1,
              sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        var result: [Self] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                guard let raw = sqlite3_column_text(statement, 0) else { continue }
                let time = sqlite3_column_double(statement, 1) / 1000
                guard time > 0 else { continue }
                let status: Status
                switch String(cString: raw) {
                case "open":
                    let prompt = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                    status = prompt == "approval" ? .needsApproval : prompt == "question" ? .needsYou : .working
                case "waiting", "blocked": status = .needsYou
                case "settled": status = .done
                default: continue
                }
                let provider = sqlite3_column_text(statement, 3).map { String(cString: $0) }
                result.append(Self(status: status, updatedAt: Date(timeIntervalSince1970: time), providerID: provider))
            default: return nil  // busy, incompatible schema or interrupted read
            }
        }
    }
}

/// A WAL write wakes one bounded, read-only query. Coalesce token streams and
/// keep at most one read in flight. Rebind after a database or WAL rotation.
final class OrcaMonitor {
    private let path: String
    private let defaults: UserDefaults
    // A separate opt-in. Showing Orca, enabling all hooks and upgrading an
    // existing installation must never grant access to the Orca database.
    var nativeStatus: Bool {
        didSet {
            defaults.set(nativeStatus, forKey: "orcaNativeStatus")
            if !nativeStatus { update(visible: false) }
        }
    }
    private lazy var journal = WriteMonitor { [weak self] _ in self?.schedule() }
    private var enabled = false
    private var generation = 0
    private var scheduled = false
    private var reading = false
    private var pending = false
    private var last = Date.distantPast
    private var lastSuccess = Date.distantPast
    private(set) var activities: [OrcaActivity]?
    private let changed: () -> Void

    init(path: String = NSHomeDirectory() + "/Library/Application Support/orca/agent-session-domain.db",
         defaults: UserDefaults = .standard, changed: @escaping () -> Void) {
        self.path = path
        self.defaults = defaults
        self.nativeStatus = defaults.bool(forKey: "orcaNativeStatus")
        self.changed = changed
    }

    func update(visible: @autoclosure () -> Bool, now: Date = Date()) {
        let active = nativeStatus && visible()
        guard active || enabled else { return }
        if enabled != active {
            generation += 1
            enabled = active
            activities = nil
            pending = false
            last = .distantPast
            lastSuccess = .distantPast
        }
        journal.follow(active ? [path, path + "-wal"] : [])
        // Recovery for a missed notification or a locked file. Never run a
        // CLI or retry on every tick if a future Orca version changes format.
        let recovery: TimeInterval = activities?.contains { $0.status != .done } == true ? 5 : 60
        if active && now.timeIntervalSince(last) >= recovery { schedule() }
    }

    private func schedule() {
        guard enabled else { return }
        pending = true
        guard !scheduled, !reading else { return }
        scheduled = true
        let delay = max(0.015, 0.1 - Date().timeIntervalSince(last))
        DispatchQueue.main.asyncAfter(deadline: .now() + min(delay, 0.1)) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            if self.enabled && self.pending { self.read() }
        }
    }

    private func read() {
        pending = false
        reading = true
        last = Date()
        journal.follow([path, path + "-wal"])
        DispatchQueue.global(qos: .utility).async { [generation, path] in
            let result = OrcaActivity.read(path)
            DispatchQueue.main.async {
                self.reading = false
                defer { if self.pending { self.schedule() } }
                guard self.enabled, generation == self.generation else { return }
                if result != nil { self.lastSuccess = Date() }
                if result == nil && Date().timeIntervalSince(self.lastSuccess) < 5 { return }
                guard result != self.activities else { return }
                self.activities = result
                self.changed()
            }
        }
    }
}
