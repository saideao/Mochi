import Foundation

/// Upgrade AgentShelf (through 0.5) to mochi. Pal already uses the same storage
/// keys and hook markers as mochi, so its trusted commands need no mass migration.
enum OldName {
    static func move(environment: [String: String]) {
        if let old = UserDefaults(suiteName: "io.github.agentshelf") {
            for key in ["apps", "expanded", "clickForOverview"] where UserDefaults.standard.object(forKey: key) == nil {
                if let value = old.object(forKey: key) { UserDefaults.standard.set(value, forKey: key) }
            }
        }
        guard let program = Bundle.main.executablePath else { return }
        moveHooks(home: NSHomeDirectory(), program: program, environment: environment)
    }

    static func moveHooks(home: String, program: String, environment: [String: String] = [:]) {
        for agent in Agent.allCases {
            let old = HookInstaller(agent: agent, home: home, program: "", environment: environment, brand: .init(name: "AgentShelf", key: "agentshelf"))
            guard old.canMigrate else { continue }
            do {
                try HookInstaller(agent: agent, home: home, program: program, environment: environment).turnOn()
                try old.turnOff()
            } catch {}      // The old hooks do nothing without the old app.
        }
    }
}
