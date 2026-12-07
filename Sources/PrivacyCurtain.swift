import AppKit

/// Covers displays while an observed Brave window is being hidden.
@MainActor
final class PrivacyCurtain {
    private var panels: [NSPanel] = []
    private var showing = false

    init() { prepare() }

    func displaysChanged() {
        dismiss()
        panels.removeAll()
        prepare()
    }

    private func prepare() {
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame,
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.backgroundColor = .black
            panel.isOpaque = true
            panel.hasShadow = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panels.append(panel)
        }
    }

    func show() {
        guard !showing else { return }
        panels.forEach { $0.orderFrontRegardless() }
        showing = true
    }

    func dismiss() {
        guard showing else { return }
        panels.forEach { $0.orderOut(nil) }
        showing = false
    }
}
