import SwiftUI

struct SessionRowView: View {
    let session: AgentSession

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(session.kind.rawValue)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.black.opacity(0.82))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(agentColor.opacity(0.95), in: Capsule())

                    Spacer(minLength: 0)

                    Text(session.status.rawValue)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(statusColor)
                }

                HStack(spacing: 8) {
                    Label(session.terminalApp, systemImage: "terminal")
                    if let pid = session.pid {
                        Text("PID \(pid)")
                    }
                    Text(relativeTime(session.lastActivity))
                }
                .font(.system(size: 10, weight: .regular, design: .rounded))
                .foregroundStyle(.white.opacity(0.48))
                .lineLimit(1)

                if !session.lastMessagePreview.isEmpty {
                    Text(session.lastMessagePreview)
                        .font(.system(size: 11, weight: .regular, design: .rounded))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }
            }

            Button {
                TerminalController.focus(session)
            } label: {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(IconButtonStyle())
            .help("Focus terminal")
            .accessibilityLabel("Focus terminal")
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(session.waitingForInput ? Color.orange.opacity(0.16) : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(session.waitingForInput ? Color.orange.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            TerminalController.focus(session)
        }
    }

    private var agentColor: Color {
        switch session.kind {
        case .claude: return .orange
        case .codex: return .cyan
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .waiting: return .orange
        case .running: return .green
        case .idle: return .white.opacity(0.48)
        }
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

private struct IconButtonStyle: ButtonStyle {
    var tint: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(tint)
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0.10))
            )
    }
}
