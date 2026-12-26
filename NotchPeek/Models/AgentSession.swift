import Foundation

enum AgentKind: String, CaseIterable, Identifiable {
    case claude = "Claude"
    case codex = "Codex"

    var id: String { rawValue }

    var usageTitle: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    var shortCode: String {
        switch self {
        case .claude: return "CC"
        case .codex: return "CX"
        }
    }
}

enum SessionStatus: String {
    case waiting = "Waiting"
    case running = "Running"
    case idle = "Idle"
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    var kind: AgentKind
    var pid: Int32?
    var parentPid: Int32?
    var projectPath: String
    var projectName: String
    var terminalApp: String
    var status: SessionStatus
    var waitingForInput: Bool
    var startedAt: Date?
    var lastActivity: Date
    var transcriptPath: String?
    var lastMessagePreview: String

    var isLive: Bool {
        status == .waiting || status == .running
    }
}

struct RunningAgentProcess: Equatable {
    var pid: Int32
    var parentPid: Int32
    var kind: AgentKind
    var command: String
    var arguments: String
    var workingDirectory: String
    var terminalApp: String
}

struct UsageWindow: Equatable {
    enum Status: Equatable {
        case available
        case unavailable(String)
    }

    var title: String
    var percent: Double?
    var used: Double?
    var limit: Double?
    var resetAt: Date?
    var windowMinutes: Int?
    var sourcePath: String?
    var keyPath: String?
    var status: Status

    var percentText: String {
        guard let percent else { return "unavailable" }
        return "\(Int(percent.rounded()))%"
    }

    var usedLimitText: String {
        guard let used, let limit else { return "used/limit unavailable" }
        return "\(Self.formatNumber(used)) / \(Self.formatNumber(limit))"
    }

    var resetText: String {
        guard let resetAt else { return "reset unavailable" }
        let seconds = Int(resetAt.timeIntervalSinceNow)
        if seconds <= 0 { return "reset due" }

        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(max(1, minutes))m"
    }

    var isAvailable: Bool {
        if case .available = status { return percent != nil }
        return false
    }

    static func unavailable(title: String, reason: String, sourcePath: String? = nil) -> UsageWindow {
        UsageWindow(
            title: title,
            percent: nil,
            used: nil,
            limit: nil,
            resetAt: nil,
            windowMinutes: nil,
            sourcePath: sourcePath,
            keyPath: nil,
            status: .unavailable(reason)
        )
    }

    private static func formatNumber(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 2
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

struct UsageSummary: Equatable {
    var harnesses: [HarnessUsage]
    var lastRefresh: Date

    static let empty = UsageSummary(
        harnesses: AgentKind.allCases.map {
            HarnessUsage.unavailable(kind: $0, reason: "No local limit record found")
        },
        lastRefresh: Date()
    )

    func usage(for kind: AgentKind) -> HarnessUsage {
        harnesses.first { $0.kind == kind } ?? HarnessUsage.unavailable(kind: kind, reason: "No local limit record found")
    }
}

struct HarnessUsage: Identifiable, Equatable {
    var kind: AgentKind
    var primary: UsageWindow
    var weekly: UsageWindow
    var lastRefresh: Date
    var sourcePath: String?
    var note: String

    var id: String { kind.id }

    var isAvailable: Bool {
        primary.isAvailable || weekly.isAvailable
    }

    var compactText: String {
        "\(kind.shortCode) \(primary.percentText) · \(weekly.percentText)"
    }

    static func unavailable(kind: AgentKind, reason: String, sourcePath: String? = nil) -> HarnessUsage {
        HarnessUsage(
            kind: kind,
            primary: .unavailable(title: "5h", reason: reason, sourcePath: sourcePath),
            weekly: .unavailable(title: "7d", reason: reason, sourcePath: sourcePath),
            lastRefresh: Date(),
            sourcePath: sourcePath,
            note: reason
        )
    }
}
