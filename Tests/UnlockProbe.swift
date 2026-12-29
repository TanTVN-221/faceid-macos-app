import AVFoundation
import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import Security

@MainActor private final class FixtureCamera: FrameCapture {
    var receive: ((CameraSample) -> Void)?
    var starts = 0
    func start(seconds: UInt64?, receive: @escaping (CameraSample) -> Void) {
        starts += 1
        self.receive = receive
    }
    func stop() { receive = nil }
}

private final class FixtureAuth: LAContext, @unchecked Sendable {
    var answer: ((Bool, Error?) -> Void)?
    var reason = ""
    var count = 0
    var evaluatedWithVisibleIcon = false
    var touchAvailable = true
    var touchAnswer: ((Bool, Error?) -> Void)?
    override var biometryType: LABiometryType { touchAvailable ? .touchID : .none }
    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
        policy != .deviceOwnerAuthenticationWithBiometrics || touchAvailable
    }
    override func invalidate() { touchAnswer = nil }
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String,
                                 reply: @escaping (Bool, Error?) -> Void) {
        if policy == .deviceOwnerAuthenticationWithBiometrics {
            evaluatedWithVisibleIcon = MainActor.assumeIsolated {
                func containsIcon(_ view: NSView) -> Bool {
                    if let icon = view as? LAAuthenticationView {
                        let size = icon.convert(icon.bounds, to: nil).size
                        return icon.context === self && icon.controlSize == .mini
                            && icon.window?.isKeyWindow == true && size == icon.fittingSize
                            && size.width <= 26 && size.height <= 26
                            && !icon.isHiddenOrHasHiddenAncestor && !icon.visibleRect.isEmpty
                    }
                    return view.subviews.contains(where: containsIcon)
                }
                return NSApp.windows.filter { $0.delegate is FaceUnlockPrompt && $0.isVisible }
                    .compactMap(\.contentView).contains(where: containsIcon)
            }
            touchAnswer = reply
            return
        }
        count += 1
        reason = localizedReason
        answer = reply
    }
}

private struct ProbeFailure: Error { let step: String }

/// Exercises the actual guard with a dedicated windowed fixture process and deterministic camera/auth inputs.
@main enum UnlockProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await verify(); print("PASS · wake recovery, camera startup, full scan deadline, Touch ID during face and PIN, PIN cooldown, Mac password, cancellation, stale frames and empty library"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    @MainActor static func wait(_ step: String, until predicate: () -> Bool) async throws {
        for _ in 0..<150 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ProbeFailure(step: step)
    }

    @MainActor static func verify() async throws {
        let suite = "local.javis.unlock-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let library = FaceLibrary(service: suite)
        defer {
            for face in (try? library.list()) ?? [] { try? library.delete(face.id) }
            defaults.removePersistentDomain(forName: suite)
        }
        let target = "local.javis.GuardBrowserFixture"
        defaults.set([target], forKey: "protectedApplications")
        defaults.set(true, forKey: "faceUnlockEnabled")
        let side = FacePrint.side
        let texture = FacePrint(pixels: (0..<side*side).map { UInt8(($0 % side) % 8 < 4 ? 40 : 180) })!
        // Same texture, different identities. Neither the camera nor a stored
        // texture-only sample in a 0.6.12 profile may bypass SFace.
        var a = texture, b = texture
        a.enrollmentEmbedding = [1] + [Float](repeating: 0, count: 127)
        b.enrollmentEmbedding = [0, 1] + [Float](repeating: 0, count: 126)
        let saved = try library.save(FaceProfile(samples: [a,texture,texture])!, name: "Fixture", pin: FacePIN("0123")!)
        let second = try library.save(FaceProfile(samples: [a,texture,texture])!, name: "Other", pin: FacePIN("8542")!)
        guard try library.read(saved.id).allowedApps == [] else { throw ProbeFailure(step: "default access") }
        try library.setAccess([target], for: saved.id)
        try library.setAccess([target], for: second.id)
        let camera = FixtureCamera()
        let system = FixtureAuth()
        var pid: pid_t = -1
        let guardApp = GuardApp(defaults: defaults, faceLibrary: library, makeUnlockCapture: { camera },
                                makeAuthContext: { system }, tracksProcess: { $0.processIdentifier == pid })
        guardApp.applicationDidFinishLaunching(Notification(name: .init("probe")))
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("BrowserFixture.app/Contents/MacOS/BrowserFixture")
        let child = Process()
        child.executableURL = exe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        pid = child.processIdentifier
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        try await wait("cold launch starts camera") { camera.receive != nil }
        guard let brave = NSRunningApplication(processIdentifier: pid) else { throw ProbeFailure(step: "process vanished") }
        try await wait("locked window hidden") { brave.isHidden }
        func frames(_ sample: FacePrint) {
            for _ in 0..<12 { camera.receive?(.frame(sample, "test")) }
        }
        func prompt() throws -> FaceUnlockPrompt {
            guard let prompt = NSApp.windows.first(where: { $0.delegate is FaceUnlockPrompt && $0.isVisible })?.delegate as? FaceUnlockPrompt
            else { throw ProbeFailure(step: "missing unlock prompt") }
            return prompt
        }
        // A prompt holds a snapshot of its eligible profiles. Changing a PIN
        // must invalidate that snapshot, including callbacks already in flight.
        let editing = ScanModel(library: library, onCredentialChange: guardApp.credentialChanged)
        camera.receive?(.failed("fixture"))
        let oldPrompt = try prompt()
        try editing.setPIN(FacePIN("1024")!, for: saved)
        await oldPrompt.verifyPIN("0123", for: saved.id)
        guard !guardApp.hasGrant(for: brave), brave.isHidden, (try? prompt()) == nil else {
            throw ProbeFailure(step: "PIN change left the previous unlock prompt usable")
        }
        try editing.setPIN(FacePIN("0123")!, for: saved)
        guardApp.openApplication(target)
        camera.receive?(.failed("fixture"))
        let countdown = try prompt()
        try await wait("Touch ID before PIN delay") { system.touchAnswer != nil }
        await countdown.verifyPIN("9999", for: saved.id)
        guard countdown.pinInputDisabled, countdown.pinError.contains("2") else { throw ProbeFailure(step: "initial PIN delay") }
        countdown.showPINDelay(for: second.id)
        guard !countdown.pinInputDisabled else { throw ProbeFailure(step: "delay followed profile switch") }
        countdown.showPINDelay(for: saved.id)
        try await Task.sleep(for: .milliseconds(1250))
        guard countdown.pinError.contains("1"), system.touchAnswer != nil else {
            throw ProbeFailure(step: "PIN delay did not tick with Touch ID available")
        }
        try await wait("countdown expired and PIN refocused") {
            let panel = NSApp.windows.first { $0.delegate === countdown }
            return !countdown.pinInputDisabled && (panel?.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        countdown.cancel()
        try editing.setPIN(FacePIN("0123")!, for: saved)
        guardApp.openApplication(target)
        print("PASS · PIN edit cancels stale prompt, live delay and focus recovery")
        let preview = AVCaptureVideoPreviewLayer()
        camera.receive?(.preview(preview))
        try await wait("native preview mounted in scan dial") {
            preview.superlayer != nil && preview.bounds.width == 190 && preview.bounds.height == 190
        }
        try await wait("Touch ID begins") { system.touchAnswer != nil }
        guard system.evaluatedWithVisibleIcon else { throw ProbeFailure(step: "Touch ID evaluated without visible embedded icon") }
        guard let lateTouch = system.touchAnswer else { throw ProbeFailure(step: "Touch ID not offered during camera scan") }
        let livePrompt = try prompt()
        await livePrompt.verifyPIN("0123", for: saved.id)
        guard !guardApp.hasGrant(for: brave), !livePrompt.canUseSystem else { throw ProbeFailure(step: "early PIN grant") }
        for _ in 0..<11 { camera.receive?(.frame(a, "test")) }
        camera.receive?(.frame(a, "test", restarted: true))
        guard !guardApp.hasGrant(for: brave), brave.isHidden, try prompt().progress == 1.0 / 12 else {
            throw ProbeFailure(step: "dropped analysis must restart the consecutive match")
        }
        let matchingPrompt = try prompt()
        for _ in 0..<11 { camera.receive?(.frame(a, "test")) }
        guard matchingPrompt.outcome == true, camera.receive == nil else {
            throw ProbeFailure(step: "successful scan shows confirmation and stops capture")
        }
        try await wait("match reveals Brave") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guard system.count == 0, system.touchAnswer == nil else { throw ProbeFailure(step: "face did not cancel parallel Touch ID") }
        guardApp.lockNow()
        try await wait("relock hides") { brave.isHidden }
        // A hidden fixture can still be the active process. Launch Services
        // can coalesce a reopen at that point without sending any event.
        if brave.isActive { NSApp.activate(ignoringOtherApps: true) }
        try await wait("relock finished before Dock reopen") {
            brave.isHidden && !brave.isActive && !guardApp.hasGrant(for: brave) && camera.receive == nil
        }
        // Direct activation from a background process can be refused, leaving
        // only an inactive unhide. Reopen the fixture as the Dock would.
        let reopen = NSWorkspace.OpenConfiguration()
        reopen.activates = true
        reopen.createsNewApplicationInstance = false
        let fixtureURL = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let reopened = try await NSWorkspace.shared.openApplication(at: fixtureURL, configuration: reopen)
        guard reopened.isEqual(brave) else { throw ProbeFailure(step: "unexpected new fixture process") }
        try await wait("reopen starts camera") { camera.receive != nil }
        let staleFace = camera.receive
        lateTouch(true, nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard brave.isHidden, !guardApp.hasGrant(for: brave), let touch = system.touchAnswer else {
            throw ProbeFailure(step: "stale Touch ID reply or missing concurrent authentication")
        }
        // Consume the fixture's one-shot reply before the next window opens.
        // Otherwise its readiness check can pick up this completed attempt.
        system.touchAnswer = nil
        touch(true, nil)
        try await wait("Touch ID alone reveals Brave") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guard camera.receive == nil else { throw ProbeFailure(step: "Touch ID left camera on") }
        guardApp.lockNow()
        guardApp.openApplication(target)
        try await wait("embedded Touch ID ready on reopen") { system.touchAnswer != nil }
        for _ in 0..<12 { staleFace?(.frame(a, "late")) }
        guard !guardApp.hasGrant(for: brave), let cancelTouch = system.touchAnswer else {
            throw ProbeFailure(step: "old camera granted the next request")
        }
        system.touchAnswer = nil
        cancelTouch(false, nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard camera.receive != nil, !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "cancelling Touch ID interrupted camera") }
        let retry = try prompt()
        guard retry.canRetryTouchID else { throw ProbeFailure(step: "no Touch ID retry while camera is running") }
        retry.retryTouchID()
        try await wait("retry attaches embedded Touch ID") { system.touchAnswer != nil }
        cancelTouch(true, nil)
        try await Task.sleep(for: .milliseconds(100))
        guard !retry.canRetryTouchID, camera.receive != nil, system.evaluatedWithVisibleIcon,
              !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "old Touch ID reply after retry") }
        for _ in 0..<5 { camera.receive?(.frame(a, "test")) }
        camera.receive?(.frame(b, "transient mismatch"))
        frames(a)
        guard try prompt().outcome == true else { throw ProbeFailure(step: "missing success animation") }
        guardApp.lockNow()
        try await Task.sleep(nanoseconds: 400_000_000)
        guard brave.isHidden, !guardApp.hasGrant(for: brave) else {
            throw ProbeFailure(step: "relocking during confirmation must cancel the grant")
        }
        // Simulate overlapping sleep/display events locally, without putting the Mac to sleep.
        let center = NSWorkspace.shared.notificationCenter
        guardApp.openApplication(target)
        let beforeSleep = camera.receive
        let startsBeforeSleep = camera.starts
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        guard camera.receive == nil, brave.isHidden else { throw ProbeFailure(step: "camera resumed before display") }
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .seconds(1))
        let resumed = camera.receive != nil && camera.starts == startsBeforeSleep + 1
        for _ in 0..<12 { beforeSleep?(.frame(a, "stale")) }
        try await Task.sleep(for: .milliseconds(350))
        guard !guardApp.hasGrant(for: brave), brave.isHidden else { throw ProbeFailure(step: "pre-sleep grant") }
        print("Resume once after overlapping wake events: \(resumed)")
        guardApp.lockNow()
        guardApp.openApplication(target)
        let cold = try prompt()
        camera.receive?(.preview(AVCaptureVideoPreviewLayer()))
        try await Task.sleep(for: .seconds(2))
        let firstFrame = SuspendingClock.now
        frames(b)
        try await wait("cold camera timeout") { cold.canUseSystem }
        let elapsed = SuspendingClock.now - firstFrame
        print("Actual scan time after two-second startup: \(elapsed), PIN: \(cold.enteringPIN), Touch ID: \(system.touchAnswer != nil)")
        guard let pinWindow = NSApp.windows.first(where: { $0.delegate === cold }) else {
            throw ProbeFailure(step: "missing PIN window")
        }
        // The desktop can switch apps during the ten-second scan. Simulate
        // returning to the window before typing or pressing the retry button.
        if !pinWindow.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            pinWindow.makeKeyAndOrderFront(nil)
        }
        try await wait("PIN focus after SwiftUI layout") {
            pinWindow.isKeyWindow && (pinWindow.firstResponder as? NSTextView)?.isFieldEditor == true
        }
        guard let touchOnPIN = system.touchAnswer, cold.enteringPIN,
              let editor = pinWindow.firstResponder as? NSTextView, editor.isFieldEditor
        else { throw ProbeFailure(step: "PIN autofocus and embedded Touch ID after timeout") }
        editor.insertText("01", replacementRange: NSRange(location: NSNotFound, length: 0))
        system.touchAnswer = nil
        touchOnPIN(false, nil)
        try await wait("Touch ID retry on PIN form") { cold.canRetryTouchID }
        cold.retryTouchID()
        try await wait("Touch ID resumes while typing") { system.touchAnswer != nil }
        guard editor.string.count == 2, system.evaluatedWithVisibleIcon, let resumedTouch = system.touchAnswer else {
            throw ProbeFailure(step: "retry interrupted PIN entry")
        }
        system.touchAnswer = nil
        resumedTouch(true, nil)
        try await wait("Touch ID while typing PIN reveals Brave") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.lockNow()
        guardApp.openApplication(target)
        frames(b)
        let keptScanning = camera.receive != nil
        print("Still scanning after 12 initial mismatches: \(keptScanning)")
        guard resumed, elapsed >= .seconds(10), elapsed < .seconds(11), cold.enteringPIN,
              keptScanning else { throw ProbeFailure(step: "wake, warm-up or early rejection") }
        frames(a)
        try await wait("recover after initial misses") { guardApp.hasGrant(for: brave) }
        guardApp.lockNow()
        guardApp.openApplication(target)
        let stalled = try prompt()
        let stalledAt = SuspendingClock.now
        camera.receive?(.preview(AVCaptureVideoPreviewLayer()))
        try await Task.sleep(for: .seconds(11))
        guard stalled.scanning, !stalled.enteringPIN else { throw ProbeFailure(step: "preview started the scan deadline") }
        try await wait("bounded camera startup") { stalled.enteringPIN }
        guard SuspendingClock.now - stalledAt >= .seconds(15), !stalled.message.contains("10 giây"),
              camera.receive == nil, system.touchAnswer != nil, brave.isHidden
        else { throw ProbeFailure(step: "camera stall must offer PIN and Touch ID without claiming a face timeout") }
        guardApp.lockNow()
        center.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        guardApp.openApplication(target)
        center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        guardApp.lockNow()
        try await Task.sleep(for: .milliseconds(550))
        guard camera.receive == nil, !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "cancel pending wake") }
        guardApp.openApplication(target)
        let stale = camera.receive
        camera.receive?(.failed("Camera không khả dụng."))
        let pinPrompt = try prompt()
        try await wait("touch on camera failure") { system.touchAnswer != nil }
        guard pinPrompt.enteringPIN, pinPrompt.pinFaces.count == 2, camera.receive == nil,
              system.count == 0, brave.isHidden else { throw ProbeFailure(step: "mismatch must offer both fallbacks") }
        await pinPrompt.verifyPIN("8542", for: saved.id)
        guard !guardApp.hasGrant(for: brave), pinPrompt.pinError.contains(uiText("chưa đúng", "Incorrect")) else { throw ProbeFailure(step: "wrong profile PIN") }
        await pinPrompt.verifyPIN("0123", for: saved.id)
        guard !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "PIN cooldown ignored") }
        try await Task.sleep(nanoseconds: 2_100_000_000)
        await pinPrompt.verifyPIN("0123", for: saved.id)
        try await wait("profile PIN reveals Brave") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guard system.count == 0, system.touchAnswer == nil else { throw ProbeFailure(step: "PIN did not finish both methods") }
        guardApp.lockNow()
        guardApp.openApplication(target)
        let timed = try prompt()
        let clock = ContinuousClock.now
        camera.receive?(.preview(AVCaptureVideoPreviewLayer()))
        for _ in 0..<19 {
            camera.receive?(.frame(nil, "no face"))
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        try await wait("ten-second fallback") { timed.canUseSystem }
        guard ContinuousClock.now - clock >= .seconds(10), ContinuousClock.now - clock < .seconds(12),
              camera.receive == nil, timed.message.contains("10 giây"), brave.isHidden, system.count == 0
        else { throw ProbeFailure(step: "missing or inaccurate no-face deadline") }
        guard timed.enteringPIN, let latePINtouch = system.touchAnswer else { throw ProbeFailure(step: "missing concurrent PIN and Touch ID") }
        timed.useSystemAuthentication()
        try await wait("explicit system fallback") { system.answer != nil && brave.isHidden }
        latePINtouch(true, nil)
        try await Task.sleep(for: .milliseconds(100))
        guard system.touchAnswer == nil, brave.isHidden, !guardApp.hasGrant(for: brave),
              system.localizedFallbackTitle == "Dùng mật khẩu Mac" else { throw ProbeFailure(step: "password handoff or stale Touch ID") }
        system.answer?(true, nil)
        system.answer = nil
        try await wait("Mac reveals Brave") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.lockNow()
        guardApp.openApplication(target)
        camera.receive?(.failed("Camera không khả dụng."))
        guard try prompt().canUseSystem, camera.receive == nil else { throw ProbeFailure(step: "camera failure") }
        try prompt().useSystemAuthentication()
        system.answer?(false, nil)
        system.answer = nil
        try await Task.sleep(nanoseconds: 200_000_000)
        guardApp.openApplication(target)
        let interrupted = camera.receive
        guardApp.lockNow()
        for _ in 0..<12 {
            stale?(.frame(a, "late"))
            interrupted?(.frame(a, "late"))
        }
        guard !guardApp.hasGrant(for: brave), brave.isHidden else { throw ProbeFailure(step: "stale grant") }
        guardApp.openApplication(target)
        guard let cancelWindow = NSApp.windows.first(where: { $0.delegate is FaceUnlockPrompt && $0.isVisible }) else {
            throw ProbeFailure(step: "cancel window absent")
        }
        cancelWindow.performClose(nil)
        guard camera.receive == nil, system.answer == nil, !guardApp.hasGrant(for: brave) else {
            throw ProbeFailure(step: "closing scan must cancel both methods")
        }
        let adminStarts = camera.starts
        var changedFaces = false
        guardApp.manageFaces { changedFaces = true }
        guard !changedFaces, camera.starts == adminStarts, let denyAdmin = system.answer else {
            throw ProbeFailure(step: "face management needs owner verification")
        }
        system.answer = nil
        denyAdmin(false, nil)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard !changedFaces else { throw ProbeFailure(step: "unverified enrollment") }
        system.touchAvailable = false
        let scan = ScanModel(library: library, onCredentialChange: guardApp.credentialChanged)
        guardApp.openApplication(target)
        camera.receive?(.failed("fixture"))
        let mixedPIN = try prompt()
        await mixedPIN.verifyPIN("9999", for: saved.id)
        let firstAttempts = PINAttempts(defaults: defaults, id: saved.id)
        guard firstAttempts.remaining() > 0 else { throw ProbeFailure(step:"missing profile cooldown") }
        await mixedPIN.verifyPIN("8542", for: second.id)
        try await wait("second PIN during first cooldown") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guard firstAttempts.remaining() > 0 else { throw ProbeFailure(step:"another PIN cleared cooldown") }
        try scan.setPIN(FacePIN("3210")!, for: second)
        try await wait("PIN change revokes grant") { !guardApp.hasGrant(for: brave) && brave.isHidden }
        guard firstAttempts.remaining() > 0 else { throw ProbeFailure(step:"PIN edit cleared wrong cooldown") }
        var savedAccess = false
        guardApp.saveAccess([], for: second) { savedAccess = $0 }
        guard let approve = system.answer, !savedAccess else { throw ProbeFailure(step: "access owner gate") }
        system.answer = nil
        guardApp.openApplication(target)
        guardApp.openApplication(target)
        approve(true, nil)
        try await wait("queued open after saving permissions") { savedAccess && camera.receive != nil }
        guard try prompt().pinFaces == [saved] else { throw ProbeFailure(step:"queued request used stale rights") }
        guardApp.lockNow()
        try library.setPIN(FacePIN("8542")!, for: second.id)
        _ = try library.update(second.id, profile: FaceProfile(samples:[b,b,b])!)
        guardApp.openApplication(target)
        guard try prompt().pinFaces == [saved] else { throw ProbeFailure(step:"restricted PIN visible") }
        frames(b)
        guard try prompt().outcome != true else { throw ProbeFailure(step:"restricted face accepted") }
        guardApp.lockNow()
        try library.setAccess(["other.app"], for: saved.id)
        let priorStarts = camera.starts
        guardApp.openApplication(target)
        guard system.answer != nil, camera.starts == priorStarts else { throw ProbeFailure(step:"Mac-only fallback") }
        guardApp.lockNow()
        system.answer = nil
        print("PASS · owner gate, restricted face and PIN, angle and PIN updates, Mac-only fallback")
        try library.setAccess([target], for: second.id)
        guardApp.openApplication(target)
        frames(b)
        try await wait("face before deletion") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.manageFaces { scan.erase(second) }
        let confirmDeletion = system.answer
        system.answer = nil
        confirmDeletion?(true, nil)
        try await wait("deletion revokes grant") {
            !scan.faces.contains(second) && !guardApp.hasGrant(for: brave) && brave.isHidden
        }
        print("PASS · isolated PIN delays, PIN change and deletion relock, queued app uses new permissions")
        try library.delete(saved.id)
        let starts = camera.starts
        guardApp.openApplication(target)
        guard system.answer == nil, camera.starts == starts, try prompt().pinFaces.isEmpty else { throw ProbeFailure(step: "empty library") }
        guardApp.lockNow()

        let legacy: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: suite, kSecAttrAccount as String: "no-pin",
            kSecValueData as String: try JSONEncoder().encode(FaceProfile(samples: [a,a,a])!)]
        guard SecItemAdd(legacy as CFDictionary, nil) == errSecSuccess else { throw ProbeFailure(step: "PIN-less profile seed") }
        guardApp.openApplication(target)
        let pendingPIN = try prompt()
        guard camera.starts == starts, pendingPIN.canUseSystem, pendingPIN.message.contains("Đặt PIN"),
              !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "PIN-less face was eligible") }
        guardApp.lockNow()
        try library.delete("no-pin")

        // Deliberately require confirmation to decrypt this disposable item. Opening
        // the browser must return an error instead of displaying the Keychain dialog.
        var acl: SecAccess?
        guard SecAccessCreate("Guard probe" as CFString, [] as CFArray, &acl) == errSecSuccess,
              let acl else { throw ProbeFailure(step: "test ACL") }
        let restricted: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: suite, kSecAttrAccount as String: "blocked", kSecAttrAccess as String: acl,
            kSecValueData as String: try JSONEncoder().encode(FaceProfile(samples: [a,a,a])!)]
        guard SecItemAdd(restricted as CFDictionary, nil) == errSecSuccess else { throw ProbeFailure(step: "restricted fixture") }
        let healthy = try library.save(FaceProfile(samples: [a,a,a])!, name: "Readable", pin: FacePIN("0147")!)
        try library.setAccess([target], for: healthy.id)
        var corrupt = restricted
        corrupt.removeValue(forKey: kSecAttrAccess as String)
        corrupt[kSecAttrAccount as String] = "damaged"
        corrupt[kSecValueData as String] = Data("invalid profile".utf8)
        guard SecItemAdd(corrupt as CFDictionary, nil) == errSecSuccess else { throw ProbeFailure(step: "damaged fixture") }
        let mixed = try library.unlockProfiles()
        guard mixed.profiles.map(\.face) == [healthy], Set(mixed.unreadable.map(\.id)) == ["blocked", "damaged"] else {
            throw ProbeFailure(step: "isolate unreadable Keychain item")
        }
        guardApp.openApplication(target)
        guard try prompt().pinFaces == [healthy] else { throw ProbeFailure(step: "mixed library PIN options") }
        frames(a)
        try await wait("healthy face with unreadable neighbors") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.lockNow()
        guardApp.openApplication(target)
        camera.receive?(.failed("Camera không khả dụng."))
        try await prompt().verifyPIN("0147", for: healthy.id)
        try await wait("healthy PIN with unreadable neighbors") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.lockNow()
        try library.delete(healthy.id)
        let startsAfterMixed = camera.starts
        let before = system.count
        guardApp.openApplication(target)
        guard try prompt().message.contains("Kiểm tra quyền đọc mẫu"), camera.starts == startsAfterMixed,
              before == system.count, !guardApp.hasGrant(for: brave) else { throw ProbeFailure(step: "unexpected Keychain/system prompt") }
        try prompt().useSystemAuthentication()
        guard let fallback = system.answer else { throw ProbeFailure(step: "missing fallback for unreadable library") }
        system.answer = nil
        fallback(true, nil)
        try await wait("Mac unlock with unreadable profiles") { guardApp.hasGrant(for: brave) && !brave.isHidden }
        guardApp.setFaceUnlock(false)
        guard let approveChange = system.answer else { throw ProbeFailure(step: "missing owner gate on toggle") }
        system.answer = nil
        approveChange(true, nil)
        try await wait("changing the scan setting revokes the browser grant") {
            !guardApp.faceUnlockEnabled && !guardApp.hasGrant(for: brave) && brave.isHidden
        }
        guardApp.lockNow()
    }
}
