import Foundation

enum ProcessScanner {
    static func scan() -> [RunningAgentProcess] {
        let rows = psRows()
        let byPID = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })

        return rows.compactMap { row in
            guard let kind = agentKind(for: row) else { return nil }
            let cwd = readWorkingDirectory(pid: row.pid)
            let terminal = terminalApp(for: row, byPID: byPID)
            return RunningAgentProcess(
                pid: row.pid,
                parentPid: row.parentPid,
                kind: kind,
                command: row.command,
                arguments: row.arguments,
                workingDirectory: cwd,
                terminalApp: terminal
            )
        }
    }

    fileprivate struct PSRow {
        let pid: Int32
        let parentPid: Int32
        let command: String
        let arguments: String
    }

    private static func psRows() -> [PSRow] {
        let output = run("/bin/ps", ["-axo", "pid=,ppid=,comm=,command="])
        return output.split(separator: "\n").compactMap { raw in
            let parts = raw.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1])
            else { return nil }

            return PSRow(
                pid: pid,
                parentPid: ppid,
                command: String(parts[2]),
                arguments: String(parts[3])
            )
        }
    }

    private static func agentKind(for row: PSRow) -> AgentKind? {
        let args = row.arguments.lowercased()

        // A plain `claude` started by hand has no --session-id argument.
        // Read the first argument: ps cuts the comm column short.
        let program = row.arguments.split(separator: " ").first.map(String.init) ?? ""
        if URL(fileURLWithPath: program).lastPathComponent == "claude",
           !args.contains(".app/contents/") {
            return .claude
        }

        if args.contains("--session-id"),
           containsExecutableToken(named: "claude", in: row.arguments) {
            return .claude
        }

        if !args.contains(".app/contents/"),
           containsExecutableToken(named: "codex", in: row.arguments) {
            return .codex
        }

        return nil
    }

    private static func containsExecutableToken(named name: String, in text: String) -> Bool {
        text.split { character in
            character.isWhitespace || character == "\"" || character == "'"
        }
        .contains { rawToken in
            let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: ",;()[]{}"))
            let lastComponent = URL(fileURLWithPath: String(token)).lastPathComponent.lowercased()
            return lastComponent == name
        }
    }

    private static func readWorkingDirectory(pid: Int32) -> String {
        let output = run("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"])
        for line in output.split(separator: "\n") {
            guard line.first == "n" else { continue }
            return String(line.dropFirst())
        }
        return ""
    }

    private static func terminalApp(for row: PSRow, byPID: [Int32: PSRow]) -> String {
        var seen = Set<Int32>()
        var current: PSRow? = row

        while let item = current, !seen.contains(item.pid) {
            seen.insert(item.pid)

            if let app = applicationName(in: item.arguments), isLikelyTerminalOrHost(app) {
                return app
            }

            let command = URL(fileURLWithPath: item.command).lastPathComponent
            if isKnownTerminalProcess(command) {
                return friendlyTerminalName(command)
            }

            current = byPID[item.parentPid]
        }

        if row.kindHint == .codex { return "Codex" }
        return "Unknown"
    }

    private static func applicationName(in text: String) -> String? {
        guard let range = text.range(of: #"/Applications/[^/]+\.app"#, options: .regularExpression) else {
            return nil
        }

        let appPath = String(text[range])
        return URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
    }

    private static func isLikelyTerminalOrHost(_ app: String) -> Bool {
        let known = [
            "Terminal", "iTerm", "iTerm2", "Warp", "Ghostty", "kitty", "WezTerm",
            "Alacritty", "Hyper", "Visual Studio Code", "Cursor", "Codex"
        ]
        return known.contains(app)
    }

    private static func isKnownTerminalProcess(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["terminal", "iterm2", "warp", "ghostty", "kitty", "wezterm-gui", "alacritty", "codex"].contains(lower)
    }

    private static func friendlyTerminalName(_ processName: String) -> String {
        switch processName.lowercased() {
        case "iterm2": return "iTerm2"
        case "wezterm-gui": return "WezTerm"
        case "terminal": return "Terminal"
        default: return processName
        }
    }

    private static func run(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }
}

private extension ProcessScanner.PSRow {
    var kindHint: AgentKind? {
        let lower = arguments.lowercased()
        if lower.contains("claude") { return .claude }
        if lower.contains("codex") { return .codex }
        return nil
    }
}
