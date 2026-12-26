import Foundation

struct ClaudeStatusLineStatus: Equatable {
    var isInstalled: Bool
    var needsRepair: Bool
    var settingsPath: String
    var backupPath: String
    var helperPath: String
    var capturePath: String
    var message: String
}

enum ClaudeStatusLineInstaller {
    private static var fileManager: FileManager { .default }
    private static let changeLock = NSLock()
    private static let configVersion = 2

    static var settingsURL: URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    static var backupURL: URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json.notchpeek-backup")
    }

    static var installedHelperURL: URL {
        UsageTracker.appSupportDirectory.appendingPathComponent("notchpeek-statusline.sh")
    }

    static var originalConfigURL: URL {
        UsageTracker.appSupportDirectory.appendingPathComponent("claude-statusline-original.json")
    }

    static func status() -> ClaudeStatusLineStatus {
        do {
            return status(for: try readSettings().values)
        } catch {
            return makeStatus(message: "Cannot read Claude settings: \(error.localizedDescription)")
        }
    }

    private static func status(for settings: [String: Any]) -> ClaudeStatusLineStatus {
        let currentCommand = command(from: settings["statusLine"])
        let installed = isInstalledCommand(currentCommand)
        let needsRepair = needsShellQuotingRepair(currentCommand)
        return makeStatus(
            isInstalled: installed,
            needsRepair: needsRepair,
            message: needsRepair
                ? "Claude usage helper needs path quoting repair"
                : installed
                ? "Claude usage helper is enabled"
                : "Claude usage helper is not enabled"
        )
    }

    @discardableResult
    static func enable() throws -> ClaudeStatusLineStatus {
        try changeLock.withLock {
            let snapshot = try readSettings()
            var settings = snapshot.values
            let original = settings["statusLine"]
            if isInstalledCommand(command(from: original)) {
                return try refreshInstalledHelper(settings: settings, previousData: snapshot.data)
            }

            try fileManager.createDirectory(
                at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            if !fileManager.fileExists(atPath: backupURL.path) {
                try writeFile(snapshot.data ?? Data("{}\n".utf8), to: backupURL, permissions: 0o600, replace: false)
            }
            try installHelper()
            try storeOriginalConfig(original ?? NSNull())
            settings["statusLine"] = wrappedStatusLine(original)
            try writeSettings(settings, previousData: snapshot.data)
            return status(for: settings)
        }
    }

    @discardableResult
    static func refreshInstalledHelper() throws -> ClaudeStatusLineStatus {
        try changeLock.withLock {
            let snapshot = try readSettings()
            guard isInstalledCommand(command(from: snapshot.values["statusLine"])) else {
                return status(for: snapshot.values)
            }
            return try refreshInstalledHelper(settings: snapshot.values, previousData: snapshot.data)
        }
    }

    private static func refreshInstalledHelper(
        settings: [String: Any], previousData: Data?
    ) throws -> ClaudeStatusLineStatus {
        let (config, original) = try readOriginalConfig()
        try installHelper()
        var updated = settings
        let current = settings["statusLine"] as? [String: Any] ?? [:]
        let isLegacy = config["version"] == nil
        var line = current
        if isLegacy {
            // The old installer forced a five-second timer and discarded the other options.
            var overrides = current
            if overrides["refreshInterval"] as? Int == 5 {
                overrides.removeValue(forKey: "refreshInterval")
            }
            line = wrappedStatusLine(original).merging(overrides) { _, override in override }
        }
        line["command"] = installedCommand
        if line as NSDictionary != current as NSDictionary {
            updated["statusLine"] = line
            try writeSettings(updated, previousData: previousData)
        }
        if isLegacy {
            try storeOriginalConfig(original)
        }
        return status(for: updated)
    }

    @discardableResult
    static func disable() throws -> ClaudeStatusLineStatus {
        try changeLock.withLock {
            let snapshot = try readSettings()
            var settings = snapshot.values
            let wasInstalled = isInstalledCommand(command(from: settings["statusLine"]))

            if wasInstalled {
                let (_, original) = try readOriginalConfig()
                if original is NSNull {
                    settings.removeValue(forKey: "statusLine")
                } else {
                    settings["statusLine"] = original
                }
                try writeSettings(settings, previousData: snapshot.data)
            }

            for url in [installedHelperURL, originalConfigURL] where fileManager.fileExists(atPath: url.path) {
                guard snapshot.data != nil else { throw InstallerError.missingSettings }
                try fileManager.removeItem(at: url)
            }
            return makeStatus(message: wasInstalled
                ? "Restored previous Claude status line"
                : "Removed the helper and kept the current Claude settings")
        }
    }

    private static func installHelper() throws {
        guard let bundledHelper = bundledHelperURL() else {
            throw InstallerError.missingBundledHelper
        }

        try fileManager.createDirectory(at: UsageTracker.appSupportDirectory, withIntermediateDirectories: true)
        try writeFile(Data(contentsOf: bundledHelper), to: installedHelperURL, permissions: 0o755)
    }

    private static func bundledHelperURL() -> URL? {
        if let resource = Bundle.main.resourceURL?.appendingPathComponent("notchpeek-statusline.sh"),
           fileManager.fileExists(atPath: resource.path) {
            return resource
        }

#if DEBUG
        // Dev-only convenience: allow running from the source tree.
        // Never trusted in release builds — the helper is executed by Claude Code.
        let sourceTree = URL(fileURLWithPath: fileManager.currentDirectoryPath)
            .appendingPathComponent("Resources/notchpeek-statusline.sh")
        if fileManager.fileExists(atPath: sourceTree.path) {
            return sourceTree
        }
#endif

        return nil
    }

    private static func readSettings() throws -> (values: [String: Any], data: Data?) {
        let data: Data
        do {
            data = try Data(contentsOf: settingsURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A dangling symlink is an existing setting that could not be read.
            if (try? fileManager.destinationOfSymbolicLink(atPath: settingsURL.path)) != nil {
                throw error
            }
            return ([:], nil)
        }
        let object = try JSONSerialization.jsonObject(with: data)
        guard let dictionary = object as? [String: Any] else {
            throw InstallerError.invalidSettings
        }
        return (dictionary, data)
    }

    private static func readOriginalConfig() throws -> (config: [String: Any], statusLine: Any) {
        let data = try Data(contentsOf: originalConfigURL)
        guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let original = config["original_status_line"]
        else { throw InstallerError.invalidRecovery }
        return (config, original)
    }

    private static func storeOriginalConfig(_ original: Any) throws {
        let config: [String: Any] = [
            "version": configVersion,
            "original_status_line": original,
            "original_command": command(from: original) ?? ""
        ]
        try writeFile(jsonData(config), to: originalConfigURL, permissions: 0o600)
    }

    private static func wrappedStatusLine(_ original: Any?) -> [String: Any] {
        var line = original as? [String: Any] ?? [:]
        line["type"] = "command"
        line["command"] = installedCommand
        return line
    }

    private static func command(from value: Any?) -> String? {
        guard let statusLine = value as? [String: Any],
              let command = statusLine["command"] as? String,
              !command.isEmpty
        else { return nil }
        return command
    }

    private static var installedCommand: String {
        shellEscaped(installedHelperURL.path)
    }

    private static func isInstalledCommand(_ command: String?) -> Bool {
        command == installedHelperURL.path || command == installedCommand
    }

    private static func needsShellQuotingRepair(_ command: String?) -> Bool {
        command == installedHelperURL.path && installedHelperURL.path.contains(" ")
    }

    private static func shellEscaped(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func makeStatus(
        isInstalled: Bool = false, needsRepair: Bool = false, message: String
    ) -> ClaudeStatusLineStatus {
        ClaudeStatusLineStatus(
            isInstalled: isInstalled, needsRepair: needsRepair,
            settingsPath: settingsURL.path, backupPath: backupURL.path,
            helperPath: installedHelperURL.path, capturePath: UsageTracker.claudeUsageCaptureFile.path,
            message: message
        )
    }

    private static func jsonData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }

    private static func writeSettings(_ values: [String: Any], previousData: Data?) throws {
        guard try readSettings().data == previousData else { throw InstallerError.changedSettings }
        try jsonData(values).write(to: settingsURL, options: .atomic)
    }

    private static func writeFile(_ data: Data, to url: URL, permissions: Int, replace: Bool = true) throws {
        let directory = try fileManager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true
        )
        defer { try? fileManager.removeItem(at: directory) }
        let staged = directory.appendingPathComponent(url.lastPathComponent)
        try data.write(to: staged)
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: staged.path)
        // Both operations publish the file with the right permissions already in place.
        let result = replace ? rename(staged.path, url.path) : link(staged.path, url.path)
        let error = errno
        guard result == 0 || (!replace && error == EEXIST) else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }
}

private enum InstallerError: LocalizedError {
    case missingBundledHelper
    case invalidSettings
    case missingSettings
    case changedSettings
    case invalidRecovery

    var errorDescription: String? {
        switch self {
        case .missingBundledHelper:
            return "Bundled statusline helper was not found."
        case .invalidSettings:
            return "Claude settings.json is not a JSON object."
        case .missingSettings:
            return "Claude settings.json is missing. Check the backup before removing the helper."
        case .changedSettings:
            return "Claude settings.json changed during this operation. Try again."
        case .invalidRecovery:
            return "The saved Claude status line could not be restored. Check the settings backup."
        }
    }
}
