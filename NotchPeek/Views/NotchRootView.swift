import AppKit
import SwiftUI

struct NotchRootView: View {
    @ObservedObject var monitor: SessionMonitor
    @ObservedObject var overlay: NotchOverlayController

    private var hasWaitingSession: Bool {
        monitor.sessions.contains { $0.waitingForInput }
    }

    var body: some View {
        ZStack {
            background
            if overlay.isExpanded {
                expandedPanel
                    .transition(.opacity)
            } else {
                compactBar
                    .transition(.opacity)
            }
        }
        .onHover { overlay.setHovering($0) }
        .animation(.easeInOut(duration: 0.16), value: overlay.isExpanded)
        .animation(.easeInOut(duration: 0.16), value: hasWaitingSession)
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: overlay.isExpanded ? 22 : 17, style: .continuous)
            .fill(Color.black.opacity(0.94))
            .overlay(
                RoundedRectangle(cornerRadius: overlay.isExpanded ? 22 : 17, style: .continuous)
                    .stroke(hasWaitingSession ? Color.orange.opacity(0.9) : Color.white.opacity(0.08), lineWidth: 1)
            )
            .shadow(color: hasWaitingSession ? Color.orange.opacity(0.55) : Color.clear, radius: 18, x: 0, y: 4)
    }

    private var compactBar: some View {
        HStack(spacing: 10) {
            Image(systemName: hasWaitingSession ? "exclamationmark.circle.fill" : "bolt.horizontal.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hasWaitingSession ? .orange : .green)

            Text("\(monitor.sessions.filter(\.isLive).count)")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(minWidth: 18)

            ActivityDot(active: monitor.sessions.contains(where: \.isLive), waiting: hasWaitingSession)

            Divider()
                .frame(height: 22)
                .overlay(Color.white.opacity(0.18))

            VStack(alignment: .leading, spacing: 2) {
                ForEach(monitor.usage.harnesses) { usage in
                    CompactUsageLine(usage: usage)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NotchPeek")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(statusLine)
                        .font(.system(size: 12, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.62))
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        monitor.refresh(reason: "manual button")
                    } label: {
                        Label("Refresh now", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SmallActionButtonStyle(tint: .cyan))
                    .disabled(monitor.isRefreshing)

                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Label("Quit", systemImage: "power")
                    }
                    .buttonStyle(SmallActionButtonStyle(tint: .red))

                    ActivityDot(active: monitor.sessions.contains(where: \.isLive), waiting: hasWaitingSession)
                        .scaleEffect(1.25)
                }
            }

            VStack(spacing: 6) {
                ForEach(monitor.usage.harnesses) { usage in
                    ExpandedUsageLine(usage: usage)
                }
            }
            .padding(.vertical, 2)

            ClaudeStatusLineControls(
                status: monitor.claudeStatusLineStatus,
                onEnable: { monitor.enableClaudeUsage() },
                onDisable: { monitor.disableClaudeUsage() }
            )

            Divider().overlay(Color.white.opacity(0.10))

            if monitor.sessions.isEmpty {
                Spacer()
                Text("No Claude Code or Codex sessions detected")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(monitor.sessions) { session in
                            SessionRowView(session: session)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Text("Last refresh \(relativeTime(monitor.usage.lastRefresh))")
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(1)
        }
        .padding(18)
    }

    private var statusLine: String {
        let live = monitor.sessions.filter(\.isLive).count
        let waiting = monitor.sessions.filter(\.waitingForInput).count
        if waiting > 0 { return "\(waiting) waiting, \(live) active" }
        if live > 0 { return "\(live) active sessions" }
        return "Watching local sessions"
    }

    private func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        return "\(hours)h ago"
    }
}

private struct ActivityDot: View {
    var active: Bool
    var waiting: Bool

    var body: some View {
        Circle()
            .fill(waiting ? Color.orange : (active ? Color.green : Color.gray))
            .frame(width: 8, height: 8)
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(0.22), lineWidth: 1)
            )
    }
}

private struct CompactUsageLine: View {
    var usage: HarnessUsage

    var body: some View {
        HStack(spacing: 5) {
            Text(usage.kind.shortCode)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(usage.kind == .claude ? .orange : .cyan)
                .frame(width: 18, alignment: .leading)

            Text("\(usage.primary.percentText) · \(usage.weekly.percentText)")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(usage.isAvailable ? .white.opacity(0.88) : .white.opacity(0.42))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

private struct ExpandedUsageLine: View {
    var usage: HarnessUsage

    var body: some View {
        HStack(spacing: 12) {
            Text(usage.kind.usageTitle)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 92, alignment: .leading)
                .lineLimit(1)

            UsageMetric(window: usage.primary)
            UsageMetric(window: usage.weekly)

            Spacer(minLength: 0)
        }
        .frame(height: 22)
    }
}

private struct UsageMetric: View {
    var window: UsageWindow

    var body: some View {
        HStack(spacing: 5) {
            Text(window.title)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.58))
                .frame(width: 20, alignment: .leading)

            Text(percentLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(window.isAvailable ? usageColor : .white.opacity(0.42))
                .frame(width: 74, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(width: 104, alignment: .leading)
    }

    private var usageColor: Color {
        guard let percent = window.percent else { return .white.opacity(0.42) }
        return percent >= 90 ? .orange : .green
    }

    private var percentLabel: String {
        window.percent == nil ? "--" : window.percentText
    }
}

private struct ClaudeStatusLineControls: View {
    var status: ClaudeStatusLineStatus
    var onEnable: () -> Void
    var onDisable: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Button {
                    onEnable()
                } label: {
                    Label("Enable Claude usage", systemImage: "checkmark.circle")
                }
                .buttonStyle(SmallActionButtonStyle(tint: .green))
                .disabled(status.isInstalled)

                Button {
                    onDisable()
                } label: {
                    Label("Disable", systemImage: "xmark.circle")
                }
                .buttonStyle(SmallActionButtonStyle(tint: .orange))
                .disabled(!status.isInstalled)
            }

            Text(status.message)
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(2)
        }
    }
}

private struct SmallActionButtonStyle: ButtonStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(tint.opacity(configuration.isPressed ? 0.75 : 1.0))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.09))
            )
    }
}
