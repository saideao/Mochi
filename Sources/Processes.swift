import Darwin
import Foundation

/// Finds agents running as commands. Reads the process table only.
enum Processes {
    /// `apps` maps the pid of each ordinary app to its bundle ID.
    static func agents(apps: [Int32: String]) -> [AgentProcess] {
        var found: [Int32: Agent] = [:]
        for pid in all() { if let a = agent(pid) { found[pid] = a } }
        return found.compactMap { pid, agent in
            var host: String?
            var p = parent(pid)
            for _ in 0..<32 {
                guard let q = p, q > 1 else { break }
                if found[q] == agent { return nil }      // a helper of an agent already counted
                if let app = apps[q] ?? terminalServer(q) { host = app; break }
                p = parent(q)
            }
            guard let host, let folder = cwd(pid) else { return nil }
            return AgentProcess(agent: agent, pid: pid, cwd: folder, host: host)
        }.sorted { $0.pid < $1.pid }
    }

    private static func agent(_ pid: Int32) -> Agent? {
        let own = name(pid)
        if let known = [Agent.claude, .codex, .opencode, .pi, .muse, .kimi, .qwen, .codebuddy].first(where: { $0.rawValue == own }) { return known }
        // What npm installs is called claude.exe, also on a Mac.
        if own == "claude.exe" { return .claude }
        if own == "opencode.exe" { return .opencode }
        if own == "agy" { return .antigravity }
        if own == "dsh" { return .deepseek }
        // Claude Code's own installer names the program after its version.
        guard own.first?.isNumber == true else { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, 4096) > 0 else { return nil }
        return String(cString: path).contains("/claude/versions/") ? .claude : nil
    }

    /// iTerm2 keeps its sessions under a server that outlives it, not under the app.
    private static func terminalServer(_ pid: Int32) -> String? {
        name(pid).hasPrefix("iTermServer") ? "com.googlecode.iterm2" : nil
    }

    /// For a hook: the agent that ran it, and the app that the agent is in.
    static func caller(startingAt pid: Int32 = getppid()) -> (pid: Int32?, host: String?) {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env"]
        var agent: Int32?
        var p: Int32? = pid
        for _ in 0..<32 {
            guard let q = p, q > 1 else { break }
            if agent == nil, !shells.contains(name(q)) { agent = q }
            if let host = terminalServer(q) ?? app(q), host != Agent.claudeRuntime {
                return (agent, host)
            }
            p = parent(q)
        }
        return (agent, nil)
    }

    /// The bundle ID of the app a process belongs to. A helper inside an app counts as that app.
    private static func app(_ pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, 4096) > 0 else { return nil }
        let full = String(cString: path)
        guard let end = full.range(of: ".app/Contents/") else { return nil }
        return Bundle(path: String(full[..<end.lowerBound]) + ".app")?.bundleIdentifier
    }

    private static func name(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buf, 256) > 0 ? String(cString: buf) : ""
    }

    static func isRunning(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    private static func all() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return Array(pids.prefix(Int(max(0, n))))
    }

    private static func parent(_ pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(info.pbi_ppid)
    }

    private static func cwd(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }
}
