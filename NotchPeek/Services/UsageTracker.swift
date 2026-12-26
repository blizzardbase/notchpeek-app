import Foundation

enum UsageTracker {
    static func summary(activeSessions: [AgentSession]) -> UsageSummary {
        let now = Date()
        let hasActiveClaudeSession = activeSessions.contains { $0.kind == .claude && $0.isLive }
        let newestClaudeSessionStart = activeSessions
            .filter { $0.kind == .claude }
            .compactMap(\.startedAt)
            .max()
        let harnesses = [
            ClaudeLimitReader.currentUsage(
                now: now,
                hasActiveSession: hasActiveClaudeSession,
                newestSessionStart: newestClaudeSessionStart
            ),
            CodexLimitReader.currentUsage(now: now)
        ]
        return UsageSummary(harnesses: harnesses, lastRefresh: now)
    }

    static func watchRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claudeUsageFile = claudeUsageCaptureFile
        return [
            FileManager.default.fileExists(atPath: claudeUsageFile.path) ? claudeUsageFile : nil,
            home.appendingPathComponent(".claude"),
            home.appendingPathComponent(".codex/sessions"),
            home.appendingPathComponent(".codex/archived_sessions")
        ].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var claudeUsageCaptureFile: URL {
        applicationSupportDirectory(create: true).appendingPathComponent("claude-usage.json")
    }

    static var appSupportDirectory: URL {
        applicationSupportDirectory(create: true)
    }

    private static func applicationSupportDirectory(create: Bool) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let directory = base.appendingPathComponent("NotchPeek", isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }
}

private enum ClaudeLimitReader {
    private static let restartMessage = "Restart Claude Code (or open a new session) to activate usage reporting."

    static func currentUsage(now: Date, hasActiveSession: Bool, newestSessionStart: Date?) -> HarnessUsage {
        let source = UsageTracker.claudeUsageCaptureFile
        let sourcePath = source.path
        let status = ClaudeStatusLineInstaller.status()

        guard FileManager.default.fileExists(atPath: source.path) else {
            let note = status.isInstalled
                ? restartMessage
                : "Enable Claude usage to install the statusline helper"
            return HarnessUsage(
                kind: .claude,
                primary: .unavailable(
                    title: "5h",
                    reason: note,
                    sourcePath: sourcePath
                ),
                weekly: .unavailable(
                    title: "7d",
                    reason: note,
                    sourcePath: sourcePath
                ),
                lastRefresh: now,
                sourcePath: sourcePath,
                note: note
            )
        }

        guard let data = try? Data(contentsOf: source),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rateLimits = object["rate_limits"] as? [String: Any]
        else {
            return unavailableFromCapture(now: now, sourcePath: sourcePath, reason: "Claude statusline capture has no rate limit fields")
        }

        let primary = usageWindow(
            title: "5h",
            dictionary: rateLimits["five_hour"] as? [String: Any],
            now: now,
            sourcePath: sourcePath,
            keyPath: "rate_limits.five_hour"
        ) ?? .unavailable(
            title: "5h",
            reason: "Waiting for a current Claude five-hour limit",
            sourcePath: sourcePath
        )
        let weekly = usageWindow(
            title: "7d",
            dictionary: rateLimits["seven_day"] as? [String: Any],
            now: now,
            sourcePath: sourcePath,
            keyPath: "rate_limits.seven_day"
        ) ?? .unavailable(
            title: "7d",
            reason: "Waiting for a current Claude seven-day limit",
            sourcePath: sourcePath
        )

        let capturedAt = dateValue(object["captured_at"]) ?? modificationDate(source) ?? .distantPast
        if let newestSessionStart, capturedAt < newestSessionStart {
            return HarnessUsage(
                kind: .claude,
                primary: .unavailable(title: "5h", reason: restartMessage, sourcePath: sourcePath),
                weekly: .unavailable(title: "7d", reason: restartMessage, sourcePath: sourcePath),
                lastRefresh: now,
                sourcePath: sourcePath,
                note: restartMessage
            )
        }

        let stale = !hasActiveSession && now.timeIntervalSince(capturedAt) > 5 * 60

        return HarnessUsage(
            kind: .claude,
            primary: primary,
            weekly: weekly,
            lastRefresh: now,
            sourcePath: sourcePath,
            note: stale ? "Stale statusline capture" : "Read from Claude Code statusline capture"
        )
    }

    private static func unavailableFromCapture(now: Date, sourcePath: String, reason: String) -> HarnessUsage {
        HarnessUsage(
            kind: .claude,
            primary: .unavailable(title: "5h", reason: reason, sourcePath: sourcePath),
            weekly: .unavailable(title: "7d", reason: reason, sourcePath: sourcePath),
            lastRefresh: now,
            sourcePath: sourcePath,
            note: reason
        )
    }

    private static func usageWindow(
        title: String, dictionary: [String: Any]?, now: Date, sourcePath: String, keyPath: String
    ) -> UsageWindow? {
        guard let dictionary else { return nil }
        let percent = doubleValue(dictionary["used_percentage"])
        let resetAt = dateValue(dictionary["resets_at"])

        if let resetAt, resetAt <= now { return nil }
        guard percent != nil || resetAt != nil else { return nil }

        return UsageWindow(
            title: title,
            percent: percent.map { min(100, max(0, $0)) },
            used: nil,
            limit: nil,
            resetAt: resetAt,
            windowMinutes: title == "5h" ? 300 : 10_080,
            sourcePath: sourcePath,
            keyPath: keyPath,
            status: .available
        )
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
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
            return ISO8601DateFormatter().date(from: string)
        }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let string = value as? String { return Double(string) }
        return nil
    }
}

private enum CodexLimitReader {
    private struct Candidate {
        var primary: UsageWindow?
        var secondary: UsageWindow?
        var sourcePath: String
        var observedAt: Date
    }

    static func currentUsage(now: Date) -> HarnessUsage {
        guard let candidate = latestCandidate() else {
            return HarnessUsage.unavailable(
                kind: .codex,
                reason: "No local Codex rate-limit record found",
                sourcePath: nil
            )
        }

        let primary = candidate.primary ?? .unavailable(
            title: "5h",
            reason: "Codex primary limit missing from latest local record",
            sourcePath: candidate.sourcePath
        )
        let weekly = candidate.secondary ?? .unavailable(
            title: "7d",
            reason: "Codex secondary limit missing from latest local record",
            sourcePath: candidate.sourcePath
        )

        return HarnessUsage(
            kind: .codex,
            primary: primary,
            weekly: weekly,
            lastRefresh: now,
            sourcePath: candidate.sourcePath,
            note: "Read from local Codex rate-limit records"
        )
    }

    private static func latestCandidate() -> Candidate? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent(".codex/sessions"),
            home.appendingPathComponent(".codex/archived_sessions")
        ].filter { FileManager.default.fileExists(atPath: $0.path) }

        let files = roots.flatMap {
            recentJSONLFiles(under: $0, modifiedWithin: 60 * 60 * 24 * 45, limit: 120)
        }
        .sorted { (modificationDate($0) ?? .distantPast) > (modificationDate($1) ?? .distantPast) }
        .prefix(160)

        for file in files {
            for line in tailLines(file, maxLines: 260, maxBytes: 256 * 1024).reversed() {
                guard let object = jsonObject(from: line),
                      let rateLimits = rateLimitDictionary(in: object),
                      let candidate = candidate(from: rateLimits, object: object, file: file)
                else { continue }

                return candidate
            }
        }

        return nil
    }

    private static func candidate(from rateLimits: [String: Any], object: Any, file: URL) -> Candidate? {
        let sourcePath = file.path
        let observedAt = firstDate(in: object) ?? modificationDate(file) ?? .distantPast
        let primary = usageWindow(
            title: "5h",
            dictionary: rateLimits["primary"] as? [String: Any],
            sourcePath: sourcePath,
            keyPath: "rate_limits.primary"
        )
        let secondary = usageWindow(
            title: "7d",
            dictionary: rateLimits["secondary"] as? [String: Any],
            sourcePath: sourcePath,
            keyPath: "rate_limits.secondary"
        )

        guard primary != nil || secondary != nil else { return nil }
        return Candidate(primary: primary, secondary: secondary, sourcePath: sourcePath, observedAt: observedAt)
    }

    private static func usageWindow(title: String, dictionary: [String: Any]?, sourcePath: String, keyPath: String) -> UsageWindow? {
        guard let dictionary else { return nil }
        let percent = doubleValue(dictionary["used_percent"])
        let resetAt = dateValue(dictionary["resets_at"])
        let windowMinutes = intValue(dictionary["window_minutes"])

        guard percent != nil || resetAt != nil || windowMinutes != nil else { return nil }

        return UsageWindow(
            title: title,
            percent: percent.map { min(100, max(0, $0)) },
            used: doubleValue(dictionary["used"]),
            limit: doubleValue(dictionary["limit"]),
            resetAt: resetAt,
            windowMinutes: windowMinutes,
            sourcePath: sourcePath,
            keyPath: keyPath,
            status: .available
        )
    }

    private static func rateLimitDictionary(in value: Any) -> [String: Any]? {
        if let dict = value as? [String: Any] {
            if let direct = dict["rate_limits"] as? [String: Any] {
                return direct
            }
            if let payload = dict["payload"] as? [String: Any],
               let nested = payload["rate_limits"] as? [String: Any] {
                return nested
            }
            for nested in dict.values {
                if let found = rateLimitDictionary(in: nested) { return found }
            }
        }

        if let array = value as? [Any] {
            for nested in array {
                if let found = rateLimitDictionary(in: nested) { return found }
            }
        }

        return nil
    }

    private static func recentJSONLFiles(under root: URL, modifiedWithin seconds: TimeInterval, limit: Int) -> [URL] {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-seconds)
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var files: [(URL, Date)] = []
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl" else { continue }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true,
                  let modified = values?.contentModificationDate,
                  modified >= cutoff
            else { continue }
            files.append((url, modified))
        }

        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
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

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func firstDate(in value: Any) -> Date? {
        if let dict = value as? [String: Any] {
            for key in ["timestamp", "created_at", "createdAt", "time", "date"] {
                if let date = dateValue(dict[key]) {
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
            if let date = ISO8601DateFormatter().date(from: string) {
                return date
            }

            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
            return formatter.date(from: string)
        }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let double = value as? Double { return Int(double) }
        if let string = value as? String { return Int(string) }
        return nil
    }
}
