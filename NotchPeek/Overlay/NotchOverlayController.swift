import AppKit
import SwiftUI

@MainActor
final class NotchOverlayController: ObservableObject {
    @Published private(set) var isExpanded = false

    private var panel: NotchPanel?
    private var hostingView: NSHostingView<NotchRootView>?
    private weak var monitor: SessionMonitor?
    private var collapsedFrame = NSRect.zero
    private var expandedFrame = NSRect.zero
    private var screenObserver: NSObjectProtocol?
    private var pendingCollapse: DispatchWorkItem?

    func show(monitor: SessionMonitor) {
        guard panel == nil else { return }
        self.monitor = monitor
        recalculateFrames()

        let panel = NotchPanel(contentRect: collapsedFrame)
        let root = NotchRootView(monitor: monitor, overlay: self)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: collapsedFrame.size)
        host.autoresizingMask = [.width, .height]

        panel.contentView = host
        panel.setFrame(collapsedFrame, display: true)
        panel.orderFrontRegardless()

        self.panel = panel
        self.hostingView = host
        observeScreenChanges()
        monitor.refresh(reason: "panel shown")
    }

    func expand() {
        guard !isExpanded else { return }
        isExpanded = true
        animate(to: expandedFrame)
    }

    func collapse() {
        guard isExpanded else { return }
        isExpanded = false
        animate(to: collapsedFrame)
    }

    func setHovering(_ hovering: Bool) {
        if hovering {
            pendingCollapse?.cancel()
            pendingCollapse = nil
            expand()
        } else {
            scheduleCollapse()
        }
    }

    private func recalculateFrames() {
        guard let screen = NSScreen.main else { return }
        (collapsedFrame, expandedFrame) = Self.frames(
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame, safeAreaInsets: screen.safeAreaInsets
        )
    }

    nonisolated static func frames(
        screenFrame: NSRect, visibleFrame: NSRect, safeAreaInsets: NSEdgeInsets
    ) -> (collapsed: NSRect, expanded: NSRect) {
        let safeFrame = NSRect(
            x: screenFrame.minX + safeAreaInsets.left,
            y: screenFrame.minY + safeAreaInsets.bottom,
            width: screenFrame.width - safeAreaInsets.left - safeAreaInsets.right,
            height: screenFrame.height - safeAreaInsets.top - safeAreaInsets.bottom
        )
        let menuBarHeight = max(screenFrame.maxY - visibleFrame.maxY, 32)
        let collapsedWidth = min(CGFloat(318), safeFrame.width)
        let collapsedHeight = min(max(menuBarHeight, 38), 46)

        let collapsed = NSRect(
            x: safeFrame.midX - collapsedWidth / 2,
            y: safeFrame.maxY - collapsedHeight,
            width: collapsedWidth,
            height: collapsedHeight
        )

        let expandedWidth = min(CGFloat(640), safeFrame.width - 32)
        let expandedHeight = min(CGFloat(520), safeFrame.height - 80)
        let expanded = NSRect(
            x: safeFrame.midX - expandedWidth / 2,
            y: safeFrame.maxY - expandedHeight,
            width: expandedWidth,
            height: expandedHeight
        )
        return (collapsed, expanded)
    }

    private func animate(to frame: NSRect) {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func scheduleCollapse() {
        pendingCollapse?.cancel()

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, !self.isMouseInsideHoverZone() else { return }
                self.collapse()
            }
        }
        pendingCollapse = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func isMouseInsideHoverZone() -> Bool {
        let frame = (isExpanded ? expandedFrame : collapsedFrame).insetBy(dx: -14, dy: -10)
        return frame.contains(NSEvent.mouseLocation)
    }

    private func observeScreenChanges() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.recalculateFrames()
                self?.panel?.setFrame(self?.isExpanded == true ? self?.expandedFrame ?? .zero : self?.collapsedFrame ?? .zero, display: true)
            }
        }
    }
}
