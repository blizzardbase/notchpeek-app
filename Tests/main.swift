import AppKit
import SwiftUI

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "ok  " : "FAIL") \(name)")
    if !ok { failures += 1 }
}

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
// Never touch a real home folder: scripts/test.sh points us at a temporary one.
guard home.path.contains("notchpeek-test."),
      let testHome = ProcessInfo.processInfo.environment["HOME"],
      URL(fileURLWithPath: testHome).resolvingSymlinksInPath() == home.resolvingSymlinksInPath()
else {
    print("Run this through scripts/test.sh")
    exit(2)
}

func readJSON(_ url: URL) -> [String: Any] {
    guard let data = try? Data(contentsOf: url),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [:] }
    return object
}

func throwsError(_ operation: () throws -> Void) -> Bool {
    do {
        try operation()
        return false
    } catch {
        return true
    }
}

/// Runs a command the way Claude Code runs a status line: through a shell, JSON on stdin.
func shell(_ command: String, input: String, in directory: URL) -> String {
    let process = Process()
    let stdin = Pipe(), stdout = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.standardInput = stdin
    process.standardOutput = stdout
    try! process.run()
    stdin.fileHandleForWriting.write(Data(input.utf8))
    try! stdin.fileHandleForWriting.close()
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

// Status line: enable over an existing one, run it, then disable.
let settings = ClaudeStatusLineInstaller.settingsURL
let backup = ClaudeStatusLineInstaller.backupURL
let helper = ClaudeStatusLineInstaller.installedHelperURL
let recovery = ClaudeStatusLineInstaller.originalConfigURL
try fm.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
let originalSettings = Data(#"{"model":"example","statusLine":{"type":"command","command":"echo previous-line-$NOTCHPEEK_LOGIN_TEST","refreshInterval":42,"padding":2}}"#.utf8)
try originalSettings.write(to: settings)
try Data("export NOTCHPEEK_LOGIN_TEST=login\n".utf8).write(to: home.appendingPathComponent(".profile"))

try ClaudeStatusLineInstaller.enable()
let wrapped = readJSON(settings)["statusLine"] as? [String: Any]
let installed = wrapped?["command"] as? String ?? ""
check("enable points settings at the helper", installed.contains("notchpeek-statusline.sh"))
check("enable reports installed", ClaudeStatusLineInstaller.status().isInstalled)
check("enable backs up the original bytes", (try? Data(contentsOf: backup)) == originalSettings)
check("the backup and recovery config are private",
      [backup, recovery].allSatisfy {
          (try? fm.attributesOfItem(atPath: $0.path)[.posixPermissions] as? Int) == 0o600
      })
check("enable preserves the configured interval and padding",
      wrapped?["refreshInterval"] as? Int == 42 && wrapped?["padding"] as? Int == 2)

// A json.py in the working folder must not be run by the helper.
let project = home.appendingPathComponent("example-project")
try fm.createDirectory(at: project, withIntermediateDirectories: true)
try Data("open('planted-ran', 'w').close()\n".utf8).write(to: project.appendingPathComponent("json.py"))

let payload = #"{"model":{"display_name":"Example"},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":4102444800},"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}}"#
let output = shell(installed, input: payload, in: project)
check("the previous status line still prints without running a login profile", output == "previous-line-\n")
check("a planted json.py is not run", !fm.fileExists(atPath: project.appendingPathComponent("planted-ran").path))
let claude = UsageTracker.summary(activeSessions: []).usage(for: .claude)
check("Claude usage is read from the capture", claude.primary.percent == 23.5 && claude.weekly.percent == 41.2)

let expired = payload.replacingOccurrences(of: "23.5,\"resets_at\":4102444800", with: "23.5,\"resets_at\":1")
_ = shell(installed, input: expired, in: project)
let afterReset = UsageTracker.summary(activeSessions: []).usage(for: .claude)
check("expired Claude usage is unavailable while the other window remains", afterReset.primary.percent == nil && afterReset.weekly.percent == 41.2)
_ = shell(installed, input: "{}", in: project)
let limits = readJSON(UsageTracker.claudeUsageCaptureFile)["rate_limits"] as? [String: Any]
check("the capture drops expired windows and keeps current windows", limits?["five_hour"] == nil && limits?["seven_day"] != nil)
_ = shell(installed, input: payload, in: project)
check("fresh data restores the expired window", UsageTracker.summary(activeSessions: []).usage(for: .claude).primary.percent == 23.5)
let oldCapture = Data(#"{"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1},"seven_day":{"used_percentage":41.2,"resets_at":4102444800}}}"#.utf8)
try oldCapture.write(to: UsageTracker.claudeUsageCaptureFile)
check("an old capture expires even without a new helper invocation",
      UsageTracker.summary(activeSessions: []).usage(for: .claude).primary.percent == nil)

// Simulate the settings written by an earlier version and upgrade in place.
let enabledSettings = try Data(contentsOf: settings)
let enabledRecovery = try Data(contentsOf: recovery)
var legacyRecovery = readJSON(recovery)
legacyRecovery.removeValue(forKey: "version")
try JSONSerialization.data(withJSONObject: legacyRecovery).write(to: recovery)
let legacySettings: [String: Any] = [
    "model": "example", "statusLine": ["type": "command", "command": installed, "refreshInterval": 5]
]
try JSONSerialization.data(withJSONObject: legacySettings).write(to: settings)
try ClaudeStatusLineInstaller.refreshInstalledHelper()
let upgraded = readJSON(settings)["statusLine"] as? [String: Any]
check("upgrading replaces the old forced timer with the original options",
      upgraded?["refreshInterval"] as? Int == 42 && upgraded?["padding"] as? Int == 2)
try enabledSettings.write(to: settings)
try enabledRecovery.write(to: recovery)

try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: settings.path)
check("test settings cannot be read", throwsError { _ = try Data(contentsOf: settings) })
check("disable propagates unreadable settings", throwsError { try ClaudeStatusLineInstaller.disable() })
check("enable propagates unreadable settings", throwsError { try ClaudeStatusLineInstaller.enable() })
check("unreadable settings leave both recovery files and the helper in place",
      fm.fileExists(atPath: helper.path) && (try? Data(contentsOf: recovery)) == enabledRecovery
          && (try? Data(contentsOf: backup)) == originalSettings)
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
try fm.removeItem(at: settings)
check("missing settings preserve the helper and recovery config",
      throwsError { try ClaudeStatusLineInstaller.disable() }
          && fm.fileExists(atPath: helper.path) && (try? Data(contentsOf: recovery)) == enabledRecovery)
try Data("[]".utf8).write(to: settings)
check("malformed settings leave recovery data and helper in place",
      throwsError { try ClaudeStatusLineInstaller.disable() }
          && fm.fileExists(atPath: helper.path) && fm.fileExists(atPath: recovery.path))
try enabledSettings.write(to: settings)
try fm.removeItem(at: recovery)
check("missing recovery data blocks restoration and preserves settings and helper",
      throwsError { try ClaudeStatusLineInstaller.disable() }
          && (try? Data(contentsOf: settings)) == enabledSettings && fm.fileExists(atPath: helper.path))
try Data("{}".utf8).write(to: recovery)
check("invalid recovery data blocks restoration and preserves settings and helper",
      throwsError { try ClaudeStatusLineInstaller.disable() }
          && (try? Data(contentsOf: settings)) == enabledSettings && fm.fileExists(atPath: helper.path))
try enabledRecovery.write(to: recovery)

let settingsDirectory = settings.deletingLastPathComponent()
try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: settingsDirectory.path)
check("an unsuccessful settings write preserves the helper and recovery config",
      throwsError { try ClaudeStatusLineInstaller.disable() }
          && (try? Data(contentsOf: settings)) == enabledSettings
          && (try? Data(contentsOf: recovery)) == enabledRecovery && fm.fileExists(atPath: helper.path))
try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settingsDirectory.path)
try ClaudeStatusLineInstaller.disable()
let restoredOriginal = readJSON(settings) as NSDictionary
check("retry restores the full original status line", restoredOriginal == readJSONCopy(originalSettings))

// Changing the command outside NotchPeek before enabling again creates a new original.
try ClaudeStatusLineInstaller.enable()
let editedSettings = Data(#"{"model":"changed","statusLine":{"type":"command","command":"echo new-line"}}"#.utf8)
try editedSettings.write(to: settings)
try ClaudeStatusLineInstaller.enable()
let reinstalled = readJSON(settings)["statusLine"] as? [String: Any]
check("reinstall chains the user's new command", shell(installed, input: "{}", in: project) == "new-line\n")
check("no interval is added if the original had none", reinstalled?["refreshInterval"] == nil)
check("reinstall keeps the first backup", (try? Data(contentsOf: backup)) == originalSettings)

try ClaudeStatusLineInstaller.disable()
let restored = (readJSON(settings)["statusLine"] as? [String: Any])?["command"] as? String
check("disable restores the most recent original configuration", (readJSON(settings) as NSDictionary) == readJSONCopy(editedSettings))
check("disable restores the previous status line", restored == "echo new-line")
check("disable deletes the helper and recovery config", !fm.fileExists(atPath: helper.path) && !fm.fileExists(atPath: recovery.path))
check("disable leaves the backup", (try? Data(contentsOf: backup)) == originalSettings)

try ClaudeStatusLineInstaller.enable()
try originalSettings.write(to: settings)
try ClaudeStatusLineInstaller.disable()
check("disable leaves manual status line edits in place", (try? Data(contentsOf: settings)) == originalSettings)

try fm.removeItem(at: settings)
try ClaudeStatusLineInstaller.enable()
check("enable without settings adds only a command status line", (readJSON(settings)["statusLine"] as? [String: Any])?["refreshInterval"] == nil)
try ClaudeStatusLineInstaller.disable()
check("disable removes the status line when there was no original", readJSON(settings)["statusLine"] == nil)

func readJSONCopy(_ data: Data) -> NSDictionary? {
    (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
}

// Codex usage from a session file.
let rollout = home.appendingPathComponent(".codex/sessions/rollout-example.jsonl")
try fm.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
try Data(#"{"timestamp":"2030-01-01T00:00:00.000Z","payload":{"rate_limits":{"primary":{"used_percent":12,"window_minutes":300},"secondary":{"used_percent":34,"window_minutes":10080}}}}"#.utf8)
    .write(to: rollout)
let codex = UsageTracker.summary(activeSessions: []).usage(for: .codex)
check("Codex usage is read from session files", codex.primary.percent == 12 && codex.weekly.percent == 34)

for (file, id) in [("first", "session-one"), ("second", "session-two"), ("copied", "session-two")] {
    let transcript = #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"/example"}}"# + "\n"
    try Data(transcript.utf8).write(to: rollout.deletingLastPathComponent().appendingPathComponent("\(file).jsonl"))
}
let recent = JSONLScanner.scan(processes: []).sessions
check("Codex sessions in the same folder stay distinct and duplicate IDs are merged",
      recent.count == 2 && Set(recent.map(\.id)) == ["codex:session-one", "codex:session-two"])
check("recent Codex transcripts without a process are idle", recent.allSatisfy { !$0.isLive })
let codexProcess = RunningAgentProcess(pid: 42, parentPid: 1, kind: .codex, command: "codex",
                                       arguments: "codex resume session-two", workingDirectory: "/example", terminalApp: "Terminal")
let live = JSONLScanner.scan(processes: [codexProcess]).sessions.filter(\.isLive)
check("a resumed Codex process activates only its own session", live.map(\.id) == ["codex:session-two"])
var plainCodex = codexProcess
plainCodex.arguments = "codex"
let ambiguous = JSONLScanner.scan(processes: [plainCodex]).sessions.filter(\.isLive)
check("an ambiguous directory shows a running process without reviving either transcript",
      ambiguous.map(\.id) == ["process:42"])
try fm.removeItem(at: rollout.deletingLastPathComponent().appendingPathComponent("first.jsonl"))
let unique = JSONLScanner.scan(processes: [plainCodex]).sessions.filter(\.isLive)
check("a plain Codex process can still match the only session in its folder",
      unique.map(\.id) == ["codex:session-two"])

// Place rendered SwiftUI content on a simulated display without opening a window.
MainActor.assumeIsolated {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let visible = CGRect(x: 0, y: 24, width: 1440, height: 844)
    let inset = NSEdgeInsets(top: 32, left: 0, bottom: 0, right: 0)
    let frames = NotchOverlayController.frames(screenFrame: screen, visibleFrame: visible, safeAreaInsets: inset)
    let flat = NotchOverlayController.frames(screenFrame: screen, visibleFrame: visible, safeAreaInsets: NSEdgeInsets())
    check("overlay stays at the top of a display without a notch", flat.collapsed.maxY == screen.maxY)

    let overlay = NotchOverlayController()
    let monitor = SessionMonitor()
    monitor.usage = UsageTracker.summary(activeSessions: [])
    for (state, frame) in [("compact", frames.collapsed), ("expanded", frames.expanded)] {
        if state == "expanded" { overlay.expand() }
        let root = NotchRootView(monitor: monitor, overlay: overlay)
            .frame(width: frame.width, height: frame.height)
        let image = ImageRenderer(content: root).cgImage
        check("\(state) overlay fits below a simulated camera housing", frame.maxY == screen.maxY - inset.top)
        check("\(state) overlay renders off screen at the safe frame size",
              image?.width == Int(frame.width) && image?.height == Int(frame.height))
        if let image, let canvas = CGContext(
            data: nil, width: Int(screen.width), height: Int(screen.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = canvas.data?.assumingMemoryBound(to: UInt8.self) {
            canvas.clear(screen)
            canvas.draw(image, in: frame)
            let center = Int(screen.midX) * 4 + 3
            let cameraAlpha = data[canvas.bytesPerRow * (Int(inset.top) / 2) + center]
            let barAlpha = data[canvas.bytesPerRow * (Int(inset.top) + 8) + center]
            check("simulated camera housing is clear above the \(state) render", cameraAlpha == 0 && barAlpha > 0)
        } else {
            check("simulated display draws the \(state) overlay", false)
        }
    }
}

// Process scan: must return, and must see a `claude` started with no arguments of note.
let fake = Process()
fake.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
try fake.run()
Thread.sleep(forTimeInterval: 0.5)
let found = ProcessScanner.scan()
check("process scan finds a plain claude process",
      found.contains { $0.pid == fake.processIdentifier && $0.kind == .claude })
fake.terminate()
fake.waitUntilExit()

exit(failures == 0 ? 0 : 1)
