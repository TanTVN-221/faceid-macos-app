import AppKit

@main
enum GuardMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = GuardApp()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
