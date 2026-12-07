import AppKit

// Dedicated window for the unlock probe so a resident Brave Guard won't scan a real user.
@main enum BrowserFixture {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: NSRect(x: 50, y: 50, width: 320, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Brave Guard · kiểm thử"
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(window) { app.run() }
    }
}
