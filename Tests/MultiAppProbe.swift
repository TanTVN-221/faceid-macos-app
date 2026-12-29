import AppKit
import LocalAuthentication

private final class TestAuth: LAContext, @unchecked Sendable {
    var reply: ((Bool, Error?) -> Void)?
    var reason = ""
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String, reply: @escaping (Bool, Error?) -> Void) {
        precondition(policy == .deviceOwnerAuthentication && self.reply == nil)
        reason = localizedReason
        self.reply = reply
    }
    override func invalidate() { reply = nil }
    func answer(_ value: Bool) {
        let callback = reply
        reply = nil
        callback?(value, nil)
    }
}

private struct Failure: Error { let step: String }

// Run only on the dedicated child apps. Do not change the user's settings or unlock real apps.
@main @MainActor enum MultiAppProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await verify(); print("PASS · migration, owner gate, three apps, queue, cancellation, relock, sleep and exclusions"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    static func wait(_ step: String, _ check: () -> Bool) async throws {
        for _ in 0..<100 {
            if check() { return }
            try await Task.sleep(for: .milliseconds(60))
        }
        throw Failure(step: step)
    }

    static func verify() async throws {
        let suite = "local.javis.multi." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let auth = TestAuth()
        let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let targets = try ["A","B","C"].map { suffix -> AppTarget in
            guard let t = AppTarget.inspect(root.appendingPathComponent("Fixture" + suffix + ".app")) else {
                throw Failure(step: "fixture " + suffix)
            }
            return t
        }
        let (a,b,c) = (targets[0],targets[1],targets[2])
        let catalog = [c,b,a]
        func results(_ filter: AppFilter, _ query: String = "") -> [String] {
            filter.results(in: catalog, protected: [a.id, b.id], unlocked: [b.id], query: query).map(\.id)
        }
        guard results(.all) == [a.id,b.id,c.id], results(.protected) == [a.id,b.id],
              results(.unlocked) == [b.id], results(.unlocked, a.name).isEmpty,
              results(.protected, " \(b.id.uppercased()) ") == [b.id],
              results(.all, c.name) == [c.id] else { throw Failure(step: "app filters and search") }
        print("PASS · protected and unlocked filters, name and bundle search")
        for id in ["com.apple.finder","com.apple.dock","com.apple.loginwindow","local.javis.BraveGuard","com.apple.systempreferences"] {
            guard !AppTarget.allowed(id) else { throw Failure(step: "excluded " + id) }
        }
        var children = [Process]()
        defer {
            for child in children where child.isRunning { child.terminate(); child.waitUntilExit() }
            prefs.removePersistentDomain(forName: suite)
        }
        prefs.set(["com.brave.Browser",a.id], forKey: "protectedApplications")
        var refuseDirectActivation = false
        var activationRefused = false
        var prematureActivation = false
        let guardApp = GuardApp(defaults: prefs, faceLibrary: FaceLibrary(service: suite), makeAuthContext: { auth }, activateApp: { app in
            if !app.isFinishedLaunching { prematureActivation = true }
            if refuseDirectActivation {
                activationRefused = true
                return false
            }
            return app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }, tracksProcess: { app in
            targets.contains { $0.id == app.bundleIdentifier && $0.url == app.bundleURL?.resolvingSymlinksInPath() }
        })
        guardApp.applicationDidFinishLaunching(Notification(name:.init("probe")))
        guard guardApp.isProtected("com.brave.Browser"), guardApp.isProtected(a.id), !guardApp.isProtected(b.id)
        else { throw Failure(step:"migration") }
        guardApp.changeProtection([b], enabled: true)
        guard auth.reply != nil, !guardApp.isProtected(b.id) else { throw Failure(step:"adding without auth") }
        auth.answer(false)
        try await Task.sleep(for:.milliseconds(150))
        guard !guardApp.isProtected(b.id) else { throw Failure(step:"denied change") }
        guardApp.changeProtection([b], enabled: true)
        auth.answer(true)
        try await wait("persist B") { guardApp.isProtected(b.id) && guardApp.isProtected(a.id) }
        func launch(_ target: AppTarget) async throws -> NSRunningApplication {
            let child = Process()
            child.executableURL = Bundle(url:target.url!)!.executableURL
            try child.run()
            children.append(child)
            try await wait("launch " + target.name) {
                NSRunningApplication(processIdentifier:child.processIdentifier)?.isFinishedLaunching == true
            }
            return NSRunningApplication(processIdentifier:child.processIdentifier)!
        }
        let first = try await launch(a)
        try await wait("prompt A") { auth.reply != nil && auth.reason.contains(a.name) && first.isHidden }
        let second = try await launch(b)
        let other = try await launch(c)
        func activateFixture(_ instance: NSRunningApplication) async throws {
            // Ask Launch Services to reopen the existing app as the Dock would.
            guard let url = instance.bundleURL, targets.contains(where: { $0.url == url.resolvingSymlinksInPath() })
            else { throw Failure(step:"missing fixture URL") }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            let result = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            guard result.isEqual(instance) else {
                if result.bundleURL == url { _ = result.terminate() }
                throw Failure(step:"unexpected second fixture instance")
            }
            try await wait("fixture foreground") { instance.isActive }
        }
        try await wait("hide only A and B") { first.isHidden && second.isHidden && !other.isHidden }
        guardApp.openApplication(b.id)
        guardApp.openApplication(b.id)
        guard auth.reason.contains(a.name) else { throw Failure(step:"overlapping prompts") }
        auth.answer(true)
        try await wait("independent grant A, next prompt B") {
            !first.isHidden && second.isHidden && guardApp.hasGrant(for:first) && !guardApp.hasGrant(for:second)
                && auth.reply != nil && auth.reason.contains(b.name)
        }
        auth.answer(true)
        try await wait("both open") { !first.isHidden && !second.isHidden && auth.reply == nil }
        guard guardApp.autoLock(for: a.id) == .off && guardApp.autoLock(for: b.id) == .off else {
            throw Failure(step:"existing installs must keep session behavior")
        }
        guardApp.setAutoLock(.immediately, for: a.id)
        guard auth.reply != nil, auth.reason.contains(a.name) else { throw Failure(step:"missing policy authorization") }
        auth.answer(false)
        try await Task.sleep(for:.milliseconds(200))
        guard guardApp.autoLock(for: a.id) == .off && guardApp.hasGrant(for:first) else {
            throw Failure(step:"denied rule changed state")
        }
        guardApp.setAutoLock(.immediately, for: a.id)
        auth.answer(true)
        try await wait("changing rule locks A only") {
            guardApp.autoLock(for: a.id) == .immediately && first.isHidden && guardApp.hasGrant(for:second)
        }
        guardApp.openApplication(a.id)
        auth.answer(true)
        try await wait("A active") { first.isActive && guardApp.hasGrant(for:first) }
        try await activateFixture(other)
        try await wait("switch to unprotected C locks A only") {
            other.isActive && first.isHidden && !guardApp.hasGrant(for:first) && guardApp.hasGrant(for:second)
        }
        refuseDirectActivation = true
        guardApp.openApplication(a.id)
        auth.answer(true)
        try await wait("A reauthorized") { guardApp.hasGrant(for:first) }
        try await wait("A visible after activation refusal") { !first.isHidden }
        try await wait("A foreground after activation refusal") { first.isActive }
        refuseDirectActivation = false
        guard activationRefused else { throw Failure(step:"activation refusal not exercised") }
        try await activateFixture(second)
        try await wait("switch to protected B locks A only") {
            second.isActive && first.isHidden && !guardApp.hasGrant(for:first) && guardApp.hasGrant(for:second)
        }
        guardApp.setAutoLock(.seconds30, for: b.id)
        auth.answer(true)
        try await wait("B policy saved") { guardApp.autoLock(for:b.id) == .seconds30 && second.isHidden }
        let restored = GuardApp(defaults:prefs, tracksProcess: { _ in false })
        guard restored.autoLock(for:a.id) == .immediately && restored.autoLock(for:b.id) == .seconds30
        else { throw Failure(step:"rules did not survive restart") }
        guardApp.openApplication(b.id)
        auth.answer(true)
        try await wait("B active") { second.isActive && guardApp.hasGrant(for:second) }
        try await activateFixture(other)
        try await Task.sleep(for:.milliseconds(500))
        guard guardApp.hasGrant(for:second) else { throw Failure(step:"B locked too soon") }
        guard let remaining = guardApp.secondsUntilLock(b.id), (1...30).contains(remaining) else {
            throw Failure(step:"no live countdown for B")
        }
        try await activateFixture(second)
        try await wait("return during grace") {
            second.isActive && auth.reply == nil && guardApp.hasGrant(for:second) && guardApp.secondsUntilLock(b.id) == nil
        }
        try await activateFixture(other)
        let left = ProcessInfo.processInfo.systemUptime
        try await Task.sleep(for:.seconds(28))
        guard guardApp.hasGrant(for:second) else { throw Failure(step:"30-second grace shortened") }
        try await wait("B expires in background") { second.isHidden && !guardApp.hasGrant(for:second) && auth.reply == nil }
        guard guardApp.secondsUntilLock(b.id) == nil else { throw Failure(step: "expired countdown left visible") }
        print("PASS · real app switch, immediate lock, early return, delayed lock after", ProcessInfo.processInfo.systemUptime - left, "seconds")
        guardApp.setAutoLock(.off, for:b.id)
        auth.answer(true)
        try await wait("B policy removed") { guardApp.autoLock(for:b.id) == .off }
        guardApp.openApplication(b.id)
        auth.answer(true)
        try await wait("B reopened") { second.isActive && guardApp.hasGrant(for:second) }
        guardApp.lockApplication(a.id)
        try await wait("lock A only") { first.isHidden && !second.isHidden && !other.isHidden && guardApp.hasGrant(for:second) }
        guardApp.openApplication(a.id)
        let old = auth.reply
        guard old != nil else { throw Failure(step:"missing request A") }
        guardApp.lockApplication(a.id)
        old?(true,nil)
        try await Task.sleep(for:.milliseconds(250))
        guard first.isHidden && !guardApp.hasGrant(for:first) else { throw Failure(step:"late approval") }
        children[0].terminate()
        try await wait("quit A") { first.isTerminated }
        guard guardApp.hasGrant(for:second) else { throw Failure(step:"A exit revoked B") }
        guardApp.lockNow()
        try await wait("lock all") { second.isHidden && !guardApp.hasGrant(for:second) && !other.isHidden }
        guardApp.openApplication(b.id)
        guardApp.openApplication(a.id)
        let stale = auth.reply
        let center = NSWorkspace.shared.notificationCenter
        center.post(name:NSWorkspace.willSleepNotification,object:nil)
        stale?(true,nil)
        center.post(name:NSWorkspace.didWakeNotification,object:nil)
        try await Task.sleep(for:.milliseconds(700))
        guard second.isHidden, !guardApp.hasGrant(for:second), auth.reply == nil else { throw Failure(step:"sleep left stale prompts") }
        guardApp.setAutoLock(.minutes5, for: b.id)
        auth.answer(true)
        try await wait("save B before removal") { guardApp.autoLock(for: b.id) == .minutes5 }
        guardApp.changeProtection([b],enabled:false)
        auth.answer(true)
        try await wait("disable B") { !guardApp.isProtected(b.id) }
        let stored = Set(prefs.stringArray(forKey:"protectedApplications") ?? [])
        guard stored == ["com.brave.Browser", a.id] else { throw Failure(step:"erased other settings") }
        // A is closed. Pin the approved fixture path and exercise the menu's
        // launch path through Launch Services, including the initial hidden phase.
        guardApp.changeProtection([a], enabled: true)
        auth.answer(true)
        try await wait("pinned A") { prefs.dictionary(forKey:"protectedAppPaths")?[a.id] != nil }
        func newA() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier:a.id).first {
                !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath() == a.url
            }
        }
        guard newA() == nil else { throw Failure(step: "unexpected existing A") }
        defer { _ = newA()?.terminate() }
        guardApp.openApplication(a.id)
        guard auth.reply != nil && newA() == nil else { throw Failure(step:"started before approval") }
        auth.answer(true)
        try await wait("approved launch A ready") {
            guard let instance = newA() else { return false }
            return instance.isFinishedLaunching && guardApp.hasGrant(for: instance) && auth.reply == nil
        }
        try await wait("cold launch A visible") { newA()?.isHidden == false }
        try await wait("cold launch A foreground") { newA()?.isActive == true }
        guard !prematureActivation else { throw Failure(step:"activated before launch finished") }
        print("PASS · activation retry and cold launch readiness")
        guardApp.lockNow()
        // Deliver the previous activation while AppKit is still processing hide().
        guard let closing = newA() else { throw Failure(step:"missing relaunched A") }
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                    userInfo: [NSWorkspace.applicationUserInfoKey: closing])
        guard auth.reply == nil else { throw Failure(step:"late activation reopened auth after lock") }
        try await wait("hide and revoke relaunched A") {
            guard let instance = newA() else { return false }
            return instance.isHidden && !guardApp.hasGrant(for:instance) && auth.reply == nil
        }
        // AppKit may keep a hidden app active until another window takes focus.
        // Establish a real background state before replaying stale notifications
        // outside the short relock interval.
        try await activateFixture(other)
        try await Task.sleep(for: .milliseconds(500))
        guard let inactive = newA(), inactive.isHidden, !inactive.isActive,
              !guardApp.hasGrant(for: inactive), auth.reply == nil else { throw Failure(step:"A did not stay locked") }
        center.post(name: NSWorkspace.didUnhideApplicationNotification, object: NSWorkspace.shared,
                    userInfo: [NSWorkspace.applicationUserInfoKey: inactive])
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                    userInfo: [NSWorkspace.applicationUserInfoKey: inactive])
        guard auth.reply == nil else { throw Failure(step:"background unhide reopened auth after lock") }
        guardApp.changeProtection([b], enabled: true)
        auth.answer(true)
        try await wait("B protected again") { guardApp.isProtected(b.id) }
        guard guardApp.autoLock(for:b.id) == .off && guardApp.autoLock(for:a.id) == .immediately
        else { throw Failure(step:"removing protection should reset only B's timer") }
        // Empty isolated face library. Verify that even fallback requests
        // remain bound to the correct app name without accessing the camera.
        prefs.set(true, forKey:"faceUnlockEnabled")
        guardApp.openApplication(a.id)
        guardApp.openApplication(b.id)
        func activePrompt() -> FaceUnlockPrompt? {
            NSApp.windows.first { $0.isVisible && $0.delegate is FaceUnlockPrompt }?.delegate as? FaceUnlockPrompt
        }
        try await wait("named prompt A") { activePrompt()?.appName == a.name }
        activePrompt()?.cancel()
        try await wait("named prompt B") { activePrompt()?.appName == b.name }
        guard !guardApp.hasGrant(for: second), newA()?.isHidden == true else { throw Failure(step:"cancel granted access") }
        center.post(name:NSWorkspace.willSleepNotification,object:nil)
        center.post(name:NSWorkspace.didWakeNotification,object:nil)
        guardApp.openApplication(a.id)
        try await wait("resume B before new request") { activePrompt()?.appName == b.name }
        activePrompt()?.cancel()
        try await wait("A queued while waking") { activePrompt()?.appName == a.name }
        guardApp.lockNow()
        print("PASS · cold menu launch, queue on cancellation and wake, target-specific authentication windows")
    }
}
