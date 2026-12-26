import Combine
import Foundation

@MainActor
final class SessionMonitor: ObservableObject {
    @Published var sessions: [AgentSession] = []
    @Published var usage: UsageSummary = .empty
    @Published var lastRefresh: Date?
    @Published var isRefreshing = false
    @Published var claudeStatusLineStatus: ClaudeStatusLineStatus = ClaudeStatusLineInstaller.status()
    @Published private(set) var isChangingClaudeUsage = false

    private var timer: Timer?
    private var watcher: DirectoryWatcher?
    private var watchedPathKeys = Set<String>()
    private var pendingWatcherRefresh = false
    private var activeRefreshID: UUID?
    private let refreshTimeout: TimeInterval = 4

    func start() {
        claudeStatusLineStatus = ClaudeStatusLineInstaller.status()
        if claudeStatusLineStatus.needsRepair {
            enableClaudeUsage()
        } else if claudeStatusLineStatus.isInstalled {
            refreshClaudeUsageHelper()
        }
        refresh(reason: "start")

        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(reason: "timer") }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotchLogger.log("refresh timer scheduled interval=5 mode=common")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        watcher?.stop()
        watcher = nil
    }

    func refresh(reason: String = "manual") {
        guard !isRefreshing else {
            if reason != "file watcher" {
                NotchLogger.log("scan skipped reason=\(reason) already_refreshing=true")
            }
            return
        }

        let refreshID = UUID()
        activeRefreshID = refreshID
        isRefreshing = true
        let started = Date()
        NotchLogger.log("scan start id=\(refreshID.uuidString) reason=\(reason)")

        DispatchQueue.main.asyncAfter(deadline: .now() + refreshTimeout) { [weak self] in
            guard let self,
                  self.activeRefreshID == refreshID,
                  self.isRefreshing
            else { return }

            self.isRefreshing = false
            self.activeRefreshID = nil
            NotchLogger.log("scan timeout id=\(refreshID.uuidString) after=\(self.refreshTimeout)s")
        }

        DispatchQueue.global(qos: .utility).async {
            let outcome = Result<ScanPayload, Error> {
                let processes = ProcessScanner.scan()
                let scan = JSONLScanner.scan(processes: processes)
                let usage = UsageTracker.summary(activeSessions: scan.sessions)
                return ScanPayload(processCount: processes.count, scan: scan, usage: usage)
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.activeRefreshID == refreshID else {
                    NotchLogger.log("scan ignored id=\(refreshID.uuidString) stale_result=true")
                    return
                }

                self.activeRefreshID = nil
                self.lastRefresh = Date()
                self.isRefreshing = false

                switch outcome {
                case .success(let payload):
                    self.sessions = payload.scan.sessions
                    self.usage = payload.usage
                    self.updateWatcher(paths: payload.scan.watchedRoots + UsageTracker.watchRoots())

                    let claudeCount = payload.scan.sessions.filter { $0.kind == .claude }.count
                    let codexCount = payload.scan.sessions.filter { $0.kind == .codex }.count
                    let usageText = payload.usage.harnesses
                        .map { "\($0.kind.shortCode)=\($0.primary.percentText)/\($0.weekly.percentText)" }
                        .joined(separator: ",")
                    let elapsed = Date().timeIntervalSince(started)
                    NotchLogger.log(
                        "scan end id=\(refreshID.uuidString) elapsed=\(String(format: "%.3f", elapsed))s processes=\(payload.processCount) sessions=\(payload.scan.sessions.count) claude=\(claudeCount) codex=\(codexCount) claudeSessionFiles=\(payload.scan.claudeSessionFileCount) usage=\(usageText)"
                    )
                case .failure(let error):
                    NotchLogger.log("scan error id=\(refreshID.uuidString) error=\(error.localizedDescription)")
                }
            }
        }
    }

    func enableClaudeUsage() {
        guard !isChangingClaudeUsage else { return }
        isChangingClaudeUsage = true
        DispatchQueue.global(qos: .utility).async {
            let status: ClaudeStatusLineStatus
            do {
                status = try ClaudeStatusLineInstaller.enable()
            } catch {
                let current = ClaudeStatusLineInstaller.status()
                status = ClaudeStatusLineStatus(
                    isInstalled: current.isInstalled,
                    needsRepair: current.needsRepair,
                    settingsPath: current.settingsPath,
                    backupPath: current.backupPath,
                    helperPath: current.helperPath,
                    capturePath: current.capturePath,
                    message: "Enable failed: \(error.localizedDescription)"
                )
            }

            DispatchQueue.main.async { [weak self] in
                self?.claudeStatusLineStatus = status
                self?.isChangingClaudeUsage = false
                self?.refresh(reason: "enable claude usage")
            }
        }
    }

    private func refreshClaudeUsageHelper() {
        DispatchQueue.global(qos: .utility).async {
            do {
                let status = try ClaudeStatusLineInstaller.refreshInstalledHelper()
                DispatchQueue.main.async { [weak self] in
                    self?.claudeStatusLineStatus = status
                }
            } catch {
                NotchLogger.log("claude helper refresh failed error=\(error.localizedDescription)")
            }
        }
    }

    func disableClaudeUsage() {
        guard !isChangingClaudeUsage else { return }
        isChangingClaudeUsage = true
        DispatchQueue.global(qos: .utility).async {
            let status: ClaudeStatusLineStatus
            do {
                status = try ClaudeStatusLineInstaller.disable()
            } catch {
                let current = ClaudeStatusLineInstaller.status()
                status = ClaudeStatusLineStatus(
                    isInstalled: current.isInstalled,
                    needsRepair: current.needsRepair,
                    settingsPath: current.settingsPath,
                    backupPath: current.backupPath,
                    helperPath: current.helperPath,
                    capturePath: current.capturePath,
                    message: "Disable failed: \(error.localizedDescription)"
                )
            }

            DispatchQueue.main.async { [weak self] in
                self?.claudeStatusLineStatus = status
                self?.isChangingClaudeUsage = false
                self?.refresh(reason: "disable claude usage")
            }
        }
    }

    private func updateWatcher(paths: [URL]) {
        let keys = Set(paths.map(\.path))
        guard keys != watchedPathKeys else { return }

        watcher?.stop()
        watcher = DirectoryWatcher(paths: paths) { [weak self] in
            DispatchQueue.main.async {
                self?.scheduleWatcherRefresh()
            }
        }
        watchedPathKeys = keys
        watcher?.start()
    }

    private func scheduleWatcherRefresh() {
        guard !pendingWatcherRefresh else { return }
        pendingWatcherRefresh = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.pendingWatcherRefresh = false
            self?.refresh(reason: "file watcher")
        }
    }
}

private struct ScanPayload {
    var processCount: Int
    var scan: SessionScanResult
    var usage: UsageSummary
}
