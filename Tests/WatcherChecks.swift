import Foundation

func checkWatcher() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("mochi-writes-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let path = dir.appendingPathComponent("new.jsonl")
    var signals = Set<String>()
    let monitor = WriteMonitor { signals.insert($0) }
    func received(_ expected: String) -> Bool {
        let end = Date(timeIntervalSinceNow: 2)
        while !signals.contains(expected), Date() < end {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return signals.contains(expected)
    }
    monitor.follow([dir.path])
    try Data().write(to: path)
    check(received(dir.path), "a new file wakes the directory monitor")
    monitor.follow([path.path])
    let handle = try FileHandle(forWritingTo: path)
    defer { try? handle.close() }
    try handle.write(contentsOf: Data("first\n".utf8))
    check(received(path.path), "an open writer can trigger an immediate update")
    signals.removeAll()
    try Data("second\n".utf8).write(to: path, options: .atomic)
    check(received(path.path), "rotating a file invalidates the old watch")
    monitor.follow([path.path])
    signals.removeAll()
    let newHandle = try FileHandle(forWritingTo: path)
    defer { try? newHandle.close() }
    try newHandle.write(contentsOf: Data("third\n".utf8))
    check(received(path.path), "a watch can follow the replacement")
    monitor.follow([])

    let reader = SessionReader(home: dir.path)
    let recent = reader.claudeProjects + "/-recent"
    let old = reader.claudeProjects + "/-old"
    for folder in [recent, old] { try fm.createDirectory(atPath: folder, withIntermediateDirectories: true) }
    for path in [recent + "/active.jsonl", old + "/resumed.jsonl", old + "/past.jsonl"] {
        try Data("{}".utf8).write(to: URL(fileURLWithPath: path))
    }
    for path in [old + "/past.jsonl", old] {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400)], ofItemAtPath: path)
    }
    var reports: [[String]] = []
    SessionReader.findClaudeFiles(in: reader.claudeProjects) { reports.append($0) }
    check(reports == [[recent + "/active.jsonl"], [old + "/resumed.jsonl"]],
          "recent Claude projects arrive first, then resumed conversations from older directories")

    let now = Date()
    let codex = dir.path + "/.codex/sessions"
    let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
    let today = codex + String(format: "/%04d/%02d/%02d", day.year!, day.month!, day.day!)
    let archived = codex + "/2019/01/01"
    let deepseek = dir.path + "/.dsh/sessions/workspace"
    let anti = dir.path + "/.gemini/antigravity-cli/brain/session/.system_generated/logs"
    check(reader.folders.allSatisfy { reader.needsDiscovery($0) == ($0 != reader.hookFolder) } &&
          reader.needsDiscovery(codex + "/2019/") && reader.needsDiscovery(codex + "/2019/01"),
          "large history roots and Codex year/month events request background discovery")
    check([today, today + "/now.jsonl", recent, deepseek, anti, reader.hookFolder + "/codex-live",
           codex + "-other", dir.path].allSatisfy { !reader.needsDiscovery($0) },
          "day, project and individual file events stay on the incremental path")

    func put(_ path: String, _ text: String = "{}") throws {
        let url = URL(fileURLWithPath: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    let metadata = #"{"type":"session_meta","payload":{"cwd":"/work","originator":"Codex Desktop"}}"#
    try put(today + "/now.jsonl", metadata)
    try put(archived + "/reopened.jsonl", metadata)
    try put(anti + "/transcript.jsonl")
    try put(anti + "/transcript_full.jsonl")
    try put(deepseek + "/live/session.v4.jsonl.zstd")
    try put(deepseek + "/old~deleting-1/session.v4.jsonl.zstd")
    try put(reader.hookFolder + "/codex-live", #"{"kind":"permission","at":1}"#)
    for folder in [archived, deepseek] {
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-86400)], ofItemAtPath: folder)
    }
    let many = (0..<545).map { recent + "/worker-\($0).jsonl" }
    for file in many { try put(file) }
    let expected = Set(many + [today + "/now.jsonl", archived + "/reopened.jsonl", anti + "/transcript.jsonl",
                               deepseek + "/live/session.v4.jsonl.zstd", recent + "/active.jsonl", old + "/resumed.jsonl"])
    reports = []
    reader.findHistory(now: now) { reports.append($0) }
    let paths = reports.flatMap { $0 }
    check(reports.first == [today + "/now.jsonl"] && reports.allSatisfy { (1...32).contains($0.count) },
          "history delivers today's Codex file first, in batches of at most 32 paths")
    check(paths.count == expected.count && Set(paths) == expected,
          "more than 512 recent files include resumed logs exactly once and omit hooks, stale logs and temporary sessions")
    check(reader.scan(now: now, changedPaths: []).isEmpty, "history discovery leaves the live index untouched")
    var backlog = HistoryBatches()
    for group in reports { backlog.append(group) }
    var delivered = [String]()
    while !backlog.isEmpty {
        let part = backlog.next()
        delivered += part
        _ = reader.scan(now: now, changedPaths: part)
    }
    check(delivered == paths && backlog.next().isEmpty, "the history queue drains without loss or full rescans")
    backlog.append(["new"])
    check(backlog.next() == ["new"] && backlog.isEmpty, "the discovery queue can be reused")
    check(reader.scan(now: now, changedPaths: []).count == expected.count,
          "consuming all discovery batches preserves every session across the old 512-path limit")
}
