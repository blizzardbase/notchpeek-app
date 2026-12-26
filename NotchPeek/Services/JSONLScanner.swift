import Foundation

struct SessionScanResult {
    var sessions: [AgentSession]
    var watchedRoots: [URL]
    var claudeSessionFileCount: Int
}

enum JSONLScanner {
    private static let activeTranscriptWindow: TimeInterval = 20 * 60

    static func scan(processes: [RunningAgentProcess]) -> SessionScanResult {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claudeSessionsRoot = home.appendingPathComponent(".claude/sessions")
        let claudeRoot = home.appendingPathComponent(".claude/projects")
        let codexSessionsRoot = home.appendingPathComponent(".codex/sessions")

        var watchedRoots: [URL] = []
        var sessions: [AgentSession] = []
        var claudeSessionFileCount = 0

        if FileManager.default.fileExists(atPath: claudeSessionsRoot.path) {
            watchedRoots.append(claudeSessionsRoot)
            let claudeMetadataSessions = parseClaudeSessionMetadataFiles(
                root: claudeSessionsRoot,
                projectRoot: claudeRoot,
                processes: processes
            )
            claudeSessionFileCount = claudeMetadataSessions.count
            sessions.append(contentsOf: claudeMetadataSessions)
        }

        if FileManager.default.fileExists(atPath: claudeRoot.path) {
            watchedRoots.append(claudeRoot)
        }

        if FileManager.default.fileExists(atPath: codexSessionsRoot.path) {
            watchedRoots.append(codexSessionsRoot)
            let files = recentJSONLFiles(under: codexSessionsRoot, modifiedWithin: activeTranscriptWindow, limit: 20)
            let codexSessions = deduplicate(files.compactMap {
                parseSessionFile($0, kind: .codex, processes: processes)
            })
            sessions.append(contentsOf: matchCodexSessionsByDirectory(codexSessions, processes: processes))
        }

        sessions.append(contentsOf: processOnlySessions(processes: processes, existing: sessions))
        sessions = deduplicate(sessions)
        sessions.sort { lhs, rhs in
            if lhs.waitingForInput != rhs.waitingForInput { return lhs.waitingForInput }
            if lhs.isLive != rhs.isLive { return lhs.isLive }
            return lhs.lastActivity > rhs.lastActivity
        }

        return SessionScanResult(
            sessions: sessions,
            watchedRoots: watchedRoots,
            claudeSessionFileCount: claudeSessionFileCount
        )
    }

    private struct TranscriptSummary {
        var latestDate: Date
        var preview: String
        var tailText: String
    }

    private struct CodexFileMetadata {
        var sessionID: String?
        var projectPath: String?
        var isSubagent: Bool
    }

    private static func parseClaudeSessionMetadataFiles(
        root: URL,
        projectRoot: URL,
        processes: [RunningAgentProcess]
    ) -> [AgentSession] {
        let transcriptIndex = FileManager.default.fileExists(atPath: projectRoot.path)
            ? claudeTranscriptIndex(under: projectRoot)
            : [:]
        let files = recentJSONFiles(under: root, modifiedWithin: 60 * 60 * 24 * 7, limit: 240)

        return files.compactMap { file in
            guard let object = jsonObject(fromFile: file) as? [String: Any] else { return nil }

            let sessionID = stringValue(object["sessionId"]) ?? file.deletingPathExtension().lastPathComponent
            let pid = int32Value(object["pid"])
            let cwd = stringValue(object["cwd"]) ?? ""
            let rawStatus = (stringValue(object["status"]) ?? "").lowercased()
            let updatedAt = dateValue(object["updatedAt"]) ?? modificationDate(file) ?? .distantPast
            let startedAt = dateValue(object["startedAt"])
            let transcript = transcriptIndex[sessionID].flatMap { transcriptSummary(from: $0) }
            let transcriptPath = transcriptIndex[sessionID]?.path
            let latestActivity = max(updatedAt, transcript?.latestDate ?? .distantPast)
            let match = matchingProcess(
                for: .claude,
                sessionID: sessionID,
                projectPath: cwd,
                processes: processes
            )
            let waiting = waitingFlag(object["waitingFor"]) || containsWaitingMarker(transcript?.tailText ?? "")
            let status: SessionStatus
            if waiting {
                status = .waiting
            } else if ["busy", "running", "active"].contains(rawStatus) || match != nil {
                status = .running
            } else {
                status = .idle
            }

            guard status != .idle || latestActivity.timeIntervalSinceNow > -(60 * 60 * 24) else {
                return nil
            }

            let preview = transcript?.preview.isEmpty == false
                ? transcript!.preview
                : "Claude session \(rawStatus.isEmpty ? "active" : rawStatus)"

            return AgentSession(
                id: "claude:\(sessionID)",
                kind: .claude,
                pid: pid ?? match?.pid,
                parentPid: match?.parentPid,
                projectPath: cwd,
                projectName: friendlyProjectName(cwd, fallback: "Claude"),
                terminalApp: match?.terminalApp ?? "Unknown",
                status: status,
                waitingForInput: waiting,
                startedAt: startedAt,
                lastActivity: latestActivity,
                transcriptPath: transcriptPath ?? file.path,
                lastMessagePreview: preview
            )
        }
    }

    private static func claudeTranscriptIndex(under root: URL) -> [String: URL] {
        var index: [String: URL] = [:]
        for file in recentJSONLFiles(under: root, modifiedWithin: 60 * 60 * 24 * 45, limit: 300) {
            index[file.deletingPathExtension().lastPathComponent] = file
        }
        return index
    }

    private static func parseSessionFile(_ file: URL, kind: AgentKind, processes: [RunningAgentProcess]) -> AgentSession? {
        let modified = modificationDate(file) ?? .distantPast
        let metadata = kind == .codex ? codexFileMetadata(from: file) : nil
        if metadata?.isSubagent == true {
            return nil
        }

        var projectPath = metadata?.projectPath
        let summary = transcriptSummary(from: file)
        guard let summary else { return nil }

        for line in tailLines(file, maxLines: 80, maxBytes: 96 * 1024) {
            guard let object = jsonObject(from: line) else { continue }
            if projectPath == nil {
                projectPath = firstString(in: object, keys: ["cwd", "project", "projectpath", "workspace", "workspacedir", "workingdirectory"])
            }
        }

        let derivedProject = projectPath ?? deriveProjectPath(from: file, kind: kind)
        guard kind != .codex || !derivedProject.isEmpty else {
            return nil
        }

        let sessionID = metadata?.sessionID ?? sessionIdentifier(from: file, kind: kind)
        let match = matchingProcess(for: kind, sessionID: sessionID, projectPath: derivedProject, processes: processes)
        let isRecent = summary.latestDate.timeIntervalSinceNow > -activeTranscriptWindow
            || modified.timeIntervalSinceNow > -activeTranscriptWindow
        let waiting = match != nil && isRecent && containsWaitingMarker(summary.tailText)
        let status: SessionStatus = waiting ? .waiting : (match != nil ? .running : .idle)

        let projectName = friendlyProjectName(derivedProject, fallback: file.deletingPathExtension().lastPathComponent)
        return AgentSession(
            id: "\(kind.rawValue.lowercased()):\(sessionID)",
            kind: kind,
            pid: match?.pid,
            parentPid: match?.parentPid,
            projectPath: derivedProject,
            projectName: projectName,
            terminalApp: match?.terminalApp ?? "Unknown",
            status: status,
            waitingForInput: waiting,
            startedAt: nil,
            lastActivity: max(summary.latestDate, modified),
            transcriptPath: file.path,
            lastMessagePreview: summary.preview
        )
    }

    private static func codexFileMetadata(from file: URL) -> CodexFileMetadata {
        var sessionID: String?
        var projectPath: String?
        var isSubagent = false
        let metadataLines = headLines(file, maxLines: 24, maxBytes: 96 * 1024)
            + tailLines(file, maxLines: 120, maxBytes: 192 * 1024)

        for line in metadataLines {
            guard let object = jsonObject(from: line) as? [String: Any],
                  let payload = object["payload"] as? [String: Any]
            else { continue }

            if object["type"] as? String == "session_meta" {
                sessionID = stringValue(payload["session_id"])
                    ?? stringValue(payload["id"])
                    ?? sessionID
                let threadSource = stringValue(payload["thread_source"])?.lowercased()
                let hasParentThread = stringValue(payload["parent_thread_id"]) != nil
                isSubagent = isSubagent || threadSource == "subagent" || hasParentThread
            }

            if object["type"] as? String == "session_meta" || object["type"] as? String == "turn_context" {
                projectPath = stringValue(payload["cwd"]) ?? projectPath
            }
        }

        return CodexFileMetadata(
            sessionID: sessionID,
            projectPath: projectPath,
            isSubagent: isSubagent
        )
    }

    private static func matchCodexSessionsByDirectory(
        _ sessions: [AgentSession], processes: [RunningAgentProcess]
    ) -> [AgentSession] {
        let matchedPIDs = Set(sessions.compactMap(\.pid))
        let available = processes.filter { $0.kind == .codex && !matchedPIDs.contains($0.pid) }
        let processesByDirectory = Dictionary(grouping: available, by: \.workingDirectory)
        let sessionsByDirectory = Dictionary(grouping: sessions, by: \.projectPath)

        return sessions.map { session in
            guard session.pid == nil, sessionsByDirectory[session.projectPath]?.count == 1,
                  let candidates = processesByDirectory[session.projectPath], candidates.count == 1,
                  let process = candidates.first
            else { return session }

            var matched = session
            let summary = session.transcriptPath.flatMap { transcriptSummary(from: URL(fileURLWithPath: $0)) }
            matched.waitingForInput = containsWaitingMarker(summary?.tailText ?? "")
            matched.status = matched.waitingForInput ? .waiting : .running
            matched.pid = process.pid
            matched.parentPid = process.parentPid
            matched.terminalApp = process.terminalApp
            return matched
        }
    }

    private static func processOnlySessions(processes: [RunningAgentProcess], existing: [AgentSession]) -> [AgentSession] {
        processes.compactMap { process in
            let alreadyRepresented = existing.contains { session in
                guard session.kind == process.kind else { return false }
                if session.pid == process.pid { return true }
                return process.kind == .claude && !process.workingDirectory.isEmpty
                    && process.workingDirectory == session.projectPath
            }

            guard !alreadyRepresented else { return nil }

            let path = process.workingDirectory.isEmpty ? process.command : process.workingDirectory
            return AgentSession(
                id: "process:\(process.pid)",
                kind: process.kind,
                pid: process.pid,
                parentPid: process.parentPid,
                projectPath: path,
                projectName: friendlyProjectName(path, fallback: process.kind.rawValue),
                terminalApp: process.terminalApp,
                status: .running,
                waitingForInput: false,
                startedAt: nil,
                lastActivity: Date(),
                transcriptPath: nil,
                lastMessagePreview: "Running process"
            )
        }
    }

    private static func matchingProcess(
        for kind: AgentKind,
        sessionID: String,
        projectPath: String,
        processes: [RunningAgentProcess]
    ) -> RunningAgentProcess? {
        if let match = processes.first(where: { $0.kind == kind && $0.arguments.contains(sessionID) }) {
            return match
        }
        guard kind == .claude, !projectPath.isEmpty else { return nil }
        return processes.first { $0.kind == kind && $0.workingDirectory == projectPath }
    }

    private static func recentJSONLFiles(under root: URL, modifiedWithin seconds: TimeInterval, limit: Int) -> [URL] {
        recentFiles(under: root, extension: "jsonl", modifiedWithin: seconds, limit: limit)
    }

    private static func recentJSONFiles(under root: URL, modifiedWithin seconds: TimeInterval, limit: Int) -> [URL] {
        recentFiles(under: root, extension: "json", modifiedWithin: seconds, limit: limit)
    }

    private static func recentFiles(under root: URL, extension pathExtension: String, modifiedWithin seconds: TimeInterval, limit: Int) -> [URL] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-seconds)
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == pathExtension else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true,
                  let modified = values?.contentModificationDate,
                  modified >= cutoff
            else { continue }
            files.append((url, modified))
        }

        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    private static func transcriptSummary(from file: URL) -> TranscriptSummary? {
        let modified = modificationDate(file) ?? .distantPast
        let lines = tailLines(file, maxLines: 260, maxBytes: 256 * 1024)
        guard !lines.isEmpty else { return nil }

        var latestDate = modified
        var preview = ""
        var tailText = ""

        for line in lines {
            tailText += line
            tailText += "\n"

            guard let object = jsonObject(from: line) else { continue }
            if let date = firstDate(in: object) {
                latestDate = max(latestDate, date)
            }
            if let text = bestPreview(in: object), !text.isEmpty {
                preview = text
            }
        }

        return TranscriptSummary(latestDate: latestDate, preview: preview, tailText: tailText)
    }

    private static func deduplicate(_ sessions: [AgentSession]) -> [AgentSession] {
        var seen = Set<String>()
        return sessions.filter { seen.insert($0.id).inserted }
    }

    private static func headLines(_ url: URL, maxLines: Int, maxBytes: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        guard var text = String(data: data, encoding: .utf8), !text.isEmpty else { return [] }

        if let lastNewline = text.lastIndex(of: "\n"), lastNewline != text.index(before: text.endIndex) {
            text.removeSubrange(lastNewline..<text.endIndex)
        }

        return Array(text.split(separator: "\n").prefix(maxLines).map(String.init))
    }

    private static func tailLines(_ url: URL, maxLines: Int, maxBytes: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let offset = max(0, size - maxBytes)
        try? handle.seek(toOffset: UInt64(offset))
        let data = (try? handle.readToEnd()) ?? Data()
        guard var text = String(data: data, encoding: .utf8), !text.isEmpty else { return [] }

        if offset > 0, let firstNewline = text.firstIndex(of: "\n") {
            text.removeSubrange(text.startIndex...firstNewline)
        }

        return Array(text.split(separator: "\n").suffix(maxLines).map(String.init))
    }

    private static func jsonObject(from line: String) -> Any? {
        guard let data = line.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func jsonObject(fromFile file: URL) -> Any? {
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func stringValue(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func int32Value(_ value: Any?) -> Int32? {
        if let int = value as? Int { return Int32(int) }
        if let double = value as? Double { return Int32(double) }
        if let string = value as? String, let int = Int32(string) { return int }
        return nil
    }

    private static func dateValue(_ value: Any?) -> Date? {
        if let date = value as? Date {
            return date
        }
        if let int = value as? Int {
            return Date(timeIntervalSince1970: int > 10_000_000_000 ? Double(int) / 1_000 : Double(int))
        }
        if let double = value as? Double {
            return Date(timeIntervalSince1970: double > 10_000_000_000 ? double / 1_000 : double)
        }
        if let string = value as? String {
            if let double = Double(string) {
                return Date(timeIntervalSince1970: double > 10_000_000_000 ? double / 1_000 : double)
            }
            return parseDate(string)
        }
        return nil
    }

    private static func waitingFlag(_ value: Any?) -> Bool {
        if let bool = value as? Bool { return bool }
        if let string = value as? String {
            let normalized = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !normalized.isEmpty && normalized != "none" && normalized != "false"
        }
        if let array = value as? [Any] { return !array.isEmpty }
        if let dict = value as? [String: Any] { return !dict.isEmpty }
        return false
    }

    private static func sessionIdentifier(from file: URL, kind: AgentKind) -> String {
        let stem = file.deletingPathExtension().lastPathComponent
        guard kind == .codex else { return stem }

        let parts = stem.split(separator: "-")
        guard parts.count >= 5 else { return stem }
        let candidate = parts.suffix(5).joined(separator: "-")
        return isUUID(candidate) ? candidate : stem
    }

    private static func isUUID(_ value: String) -> Bool {
        let groups = value.split(separator: "-", omittingEmptySubsequences: false)
        let widths = [8, 4, 4, 4, 12]
        guard groups.count == widths.count else { return false }
        for (group, width) in zip(groups, widths) {
            guard group.count == width, group.allSatisfy({ $0.isHexDigit }) else { return false }
        }
        return true
    }

    private static func deriveProjectPath(from file: URL, kind: AgentKind) -> String {
        switch kind {
        case .claude:
            let encoded = file.deletingLastPathComponent().lastPathComponent
            if encoded.hasPrefix("-Users-") {
                return "/" + encoded.dropFirst().replacingOccurrences(of: "-", with: "/")
            }
            return file.deletingLastPathComponent().path
        case .codex:
            return ""
        }
    }

    private static func friendlyProjectName(_ path: String, fallback: String) -> String {
        guard !path.isEmpty else { return fallback }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? fallback : name
    }

    private static func containsWaitingMarker(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "permissionrequest",
            "permission request",
            "requires approval",
            "request_user_input",
            "waiting for input",
            "do you want to",
            "would you like",
            "allow this",
            "confirm"
        ]
        return markers.contains { lower.contains($0) }
    }

    private static func firstString(in value: Any, keys: Set<String>) -> String? {
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                let normalized = key.lowercased().replacingOccurrences(of: "_", with: "")
                if keys.contains(normalized), let string = nested as? String, !string.isEmpty {
                    return string
                }
            }
            for nested in dict.values {
                if let found = firstString(in: nested, keys: keys) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = firstString(in: nested, keys: keys) { return found }
            }
        }
        return nil
    }

    private static func firstDate(in value: Any) -> Date? {
        if let dict = value as? [String: Any] {
            for (key, nested) in dict {
                let normalized = key.lowercased()
                if ["timestamp", "created_at", "createdat", "time", "date"].contains(normalized),
                   let string = nested as? String,
                   let date = parseDate(string) {
                    return date
                }
            }
            for nested in dict.values {
                if let found = firstDate(in: nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = firstDate(in: nested) { return found }
            }
        }
        return nil
    }

    private static func parseDate(_ string: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: string) {
            return date
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return formatter.date(from: string)
    }

    private static func bestPreview(in value: Any) -> String? {
        let strings = collectStrings(in: value)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 && $0.count < 600 }

        guard let last = strings.last else { return nil }
        if last.count <= 150 { return last }
        return String(last.prefix(147)) + "..."
    }

    private static func collectStrings(in value: Any) -> [String] {
        if let dict = value as? [String: Any] {
            var result: [String] = []
            for (key, nested) in dict {
                let normalized = key.lowercased()
                if ["text", "content", "message", "summary", "result"].contains(normalized),
                   let string = nested as? String {
                    result.append(string)
                } else {
                    result.append(contentsOf: collectStrings(in: nested))
                }
            }
            return result
        }

        if let array = value as? [Any] {
            return array.flatMap { collectStrings(in: $0) }
        }

        return []
    }
}
