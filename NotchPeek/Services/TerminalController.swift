import AppKit

enum TerminalController {
    static func focus(_ session: AgentSession) {
        guard session.terminalApp != "Unknown" else { return }
        _ = activateRunningApplication(named: session.terminalApp)
    }

    private static func activateRunningApplication(named name: String) -> Bool {
        let normalized = name.lowercased()
        let app = NSWorkspace.shared.runningApplications.first { runningApp in
            runningApp.localizedName?.lowercased() == normalized
        }
        app?.activate()
        return app != nil
    }
}
