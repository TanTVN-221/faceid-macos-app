import LocalAuthentication
import AppKit
import SwiftUI
import Security

@MainActor private final class EnrollmentCamera: FrameCapture {
    var receive: ((CameraSample) -> Void)?
    func start(seconds: UInt64?, receive: @escaping (CameraSample) -> Void) { self.receive = receive }
    func stop() { receive = nil }
}

private final class SettingsAuth: LAContext, @unchecked Sendable {
    var reply: ((Bool, Error?) -> Void)?
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String,
                                 reply: @escaping (Bool, Error?) -> Void) {
        precondition(policy == .deviceOwnerAuthentication)
        self.reply = reply
    }
    func answer(_ success: Bool) {
        let callback = reply
        reply = nil
        callback?(success, nil)
    }
}

private struct Failed: Error { let check: String }

/// Uses a unique Keychain service and preference suite, with no camera or real Brave process.
@main enum SettingsProbe {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        let suite = "local.javis.setup-probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let library = FaceLibrary(service: suite)
        defaults.set([], forKey: "protectedApplications")
        let auth = SettingsAuth()
        let guardApp = GuardApp(defaults: defaults, faceLibrary: library, makeAuthContext: { auth }, tracksProcess: { _ in false })
        app.delegate = guardApp
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                try await verify(app, library: library, auth: auth, owner: guardApp)
                defaults.removePersistentDomain(forName: suite)
                print("PASS · keyboard-only PIN entry, filtered paste, automatic confirmation focus, owner gate at launch, Dock reopen and faces menu, legacy profile, five and nine angles, resume after timeout, frontal-only save and independent deletion")
                exit(0)
            } catch {
                defaults.removePersistentDomain(forName: suite)
                print("FAIL", error)
                exit(1)
            }
        }
        withExtendedLifetime(guardApp) { app.run() }
    }

    @MainActor private static func verifyPINFocus(in window: NSWindow, paste: Bool) async throws {
        var saved: FacePIN?
        let controller = NSHostingController(rootView: FacePINEditor(name: "Test") { saved = $0 })
        let sheet = NSWindow(contentViewController: controller)
        window.beginSheet(sheet, completionHandler: nil)
        defer { if sheet.sheetParent != nil { window.endSheet(sheet) } }
        func editor(with value: String, stage: String) async throws -> NSTextView {
            for _ in 0..<40 {
                // AppKit can create the editor before the sheet receives keyboard events.
                if sheet.isKeyWindow, let editor = sheet.firstResponder as? NSTextView,
                   editor.isFieldEditor, editor.string == value {
                    return editor
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw Failed(check: "PIN focus at \(stage), key=\(sheet.isKeyWindow), responder=\(String(describing: sheet.firstResponder.map { type(of: $0) }))")
        }
        let range = NSRange(location: NSNotFound, length: 0)
        let first = try await editor(with: "", stage: "opening")
        if paste {
            first.insertText("0x1234", replacementRange: range)
        } else {
            first.insertText("012", replacementRange: range)
            let partial = try await editor(with: "012", stage: "partial entry")
            partial.insertText("3", replacementRange: range)
        }
        let confirmation = try await editor(with: "", stage: "automatic advance")
        confirmation.insertText("0123", replacementRange: range)
        _ = try await editor(with: "0123", stage: "confirmation")
        guard saved == nil else { throw Failed(check: "confirmation submitted automatically") }
        guard let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: sheet.windowNumber, context: nil, characters: "\r",
                                           charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        else { throw Failed(check: "Return key event") }
        NSApp.sendEvent(enter)
        for _ in 0..<20 where saved == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        guard saved?.matches("0123") == true else { throw Failed(check: "keyboard-only PIN setup") }
    }

    @MainActor private static func verify(_ app: NSApplication, library: FaceLibrary, auth: SettingsAuth, owner: GuardApp) async throws {
        defer { for face in (try? library.list()) ?? [] { try? library.delete(face.id) } }
        try await Task.sleep(nanoseconds: 400_000_000)
        try verifyProfiles(library: library, owner: owner)
        print("PASS · permission summaries, reversible edits and isolated enrollment sessions")
        func showsSettings() -> Bool { app.windows.contains { $0.isVisible && $0.title == "Brave Guard" } }
        guard auth.reply != nil, !showsSettings() else { throw Failed(check: "unguarded startup") }
        auth.answer(false)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard !showsSettings() else { throw Failed(check: "denial showed settings") }
        _ = owner.applicationShouldHandleReopen(app, hasVisibleWindows: false)
        guard auth.reply != nil, !showsSettings() else { throw Failed(check: "reopen not gated") }
        auth.answer(true)
        for _ in 0..<60 {
            if showsSettings() { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard let window = app.windows.first(where: { $0.isVisible && $0.title == "Brave Guard" }),
              let content = window.contentView else { throw Failed(check: "main window missing") }
        if CommandLine.arguments.count == 2, let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        // The mock owner prompt never brings the application to the foreground.
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<60 where !window.isKeyWindow { try await Task.sleep(nanoseconds: 50_000_000) }
        guard window.isKeyWindow else { throw Failed(check: "settings test window not active") }
        try await verifyPINFocus(in: window, paste: false)
        try await verifyPINFocus(in: window, paste: true)
        owner.setFaceUnlock(true)
        auth.answer(false)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard !owner.faceUnlockEnabled, window.isVisible else { throw Failed(check: "denied toggle changed settings") }
        owner.setFaceUnlock(true)
        auth.answer(true)
        try await Task.sleep(nanoseconds: 100_000_000)
        guard owner.faceUnlockEnabled, window.isVisible else { throw Failed(check: "settings closed after enabling face unlock") }
        // Standard preferences are scoped to the SettingsProbe bundle.
        let settings = UserDefaults.standard
        defer {
            settings.removeObject(forKey: InterfaceLanguage.key)
            settings.removeObject(forKey: InterfaceAppearance.key)
        }
        settings.set("en", forKey: InterfaceLanguage.key)
        settings.set("dark", forKey: InterfaceAppearance.key)
        try await Task.sleep(nanoseconds: 250_000_000)
        guard app.mainMenu?.items.contains(where: { $0.submenu?.title == "Edit" }) == true,
              app.appearance?.name == .darkAqua else { throw Failed(check: "live English and dark mode") }
        settings.set("vi", forKey: InterfaceLanguage.key)
        settings.set("light", forKey: InterfaceAppearance.key)
        try await Task.sleep(nanoseconds: 250_000_000)
        guard app.mainMenu?.items.contains(where: { $0.submenu?.title == "Sửa" }) == true,
              app.appearance?.name == .aqua else { throw Failed(check: "live Vietnamese and light mode") }
        settings.set("system", forKey: InterfaceAppearance.key)
        try await Task.sleep(nanoseconds: 200_000_000)
        guard app.appearance == nil else { throw Failed(check: "system appearance") }
        window.performClose(nil)
        guard !window.isVisible else { throw Failed(check: "close") }

        let config = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
        for _ in 0..<30 {
            if auth.reply != nil {
                guard !window.isVisible else { throw Failed(check: "reopen exposed settings") }
                auth.answer(true)
                try await Task.sleep(nanoseconds: 150_000_000)
                guard showsSettings(), window.contentView == nil else { throw Failed(check: "approved reopen") }
                guard let menu = app.delegate as? GuardApp else { throw Failed(check: "missing app delegate") }
                _ = menu.perform(NSSelectorFromString("showFaceScan"))
                guard auth.reply != nil, !showsSettings() else { throw Failed(check: "menu shortcut bypassed gate") }
                auth.answer(false)
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw Failed(check: "reopen through Launch Services")
    }

    @MainActor private static func verifyProfiles(library: FaceLibrary, owner: GuardApp) throws {
        let side = FacePrint.side
        let pixels = (0..<side*side).map { UInt8(($0 % side) % 8 < 4 ? 40 : 180) }
        let sample = FacePrint(pixels: pixels)!
        let profile = FaceProfile(samples: [sample, sample, sample])!
        let old: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: library.service,
                                   kSecAttrAccount as String: "local-reference",
                                   kSecAttrLabel as String: "Brave Guard · Mẫu khuôn mặt 2D",
                                   kSecValueData as String: try JSONEncoder().encode(profile)]
        guard SecItemAdd(old as CFDictionary, nil) == errSecSuccess else { throw Failed(check: "legacy seed") }
        let first = try library.save(profile, name: "An", pin: FacePIN("0031")!)
        let second = try library.save(profile, name: "Bình", pin: FacePIN("8542")!)
        guard try library.read(first.id).allowedApps == [] else { throw Failed(check: "new profile starts with no apps") }
        var damaged = old
        damaged[kSecAttrAccount as String] = "damaged"
        damaged[kSecAttrLabel as String] = "Damaged fixture"
        damaged[kSecValueData as String] = Data("invalid profile".utf8)
        guard SecItemAdd(damaged as CFDictionary, nil) == errSecSuccess else { throw Failed(check: "damaged seed") }
        owner.checkFaceAccess()
        guard owner.statusMessage.contains("Damaged fixture"), !owner.statusMessage.contains(second.name)
        else { throw Failed(check: "settings should identify only the unreadable profile") }
        let list = ScanModel(library: library)
        guard list.accessStatus["damaged"] == .unreadable,
              list.accessStatus[first.id] == .limited([]),
              list.accessStatus["local-reference"] == .needsPIN else { throw Failed(check: "initial permission summaries") }
        try library.setAccess(["mail", "notes"], for: first.id)
        list.refresh()
        guard list.accessStatus[first.id] == .limited(["mail", "notes"]) else { throw Failed(check: "access summary refresh") }
        var draft = ProfileAccessDraft(saved: ["mail", "notes"], protected: ["mail", "brave"])
        guard !draft.changed else { throw Failed(check: "unchanged selection allows save") }
        draft.allowed.remove("notes")
        guard draft.changed, draft.appIDs.contains("notes"), draft.value == ["mail"] else { throw Failed(check: "disabled app disappeared when unchecked") }
        draft.allowed.insert("notes")
        guard !draft.changed else { throw Failed(check: "undo should disable save") }
        draft.all = true
        guard draft.changed, draft.value == nil else { throw Failed(check: "unrestricted selection") }
        draft.clear()
        guard draft.value == [], draft.appIDs.count == 3 else { throw Failed(check: "clear altered available apps") }
        let unlimited = ProfileAccessDraft(saved: nil, protected: ["mail"])
        guard !unlimited.changed, unlimited.all, unlimited.allowed == ["mail"] else { throw Failed(check: "legacy permissions") }
        try library.delete("damaged")
        let camera = EnrollmentCamera()
        let model = ScanModel(library: library, makeCapture: { purpose in
            precondition(purpose == .enrollment || purpose == .unlock)
            return camera
        })
        guard model.faces.map(\.name) == ["An", "Bình", "Mẫu khuôn mặt ban đầu"] else { throw Failed(check: "profile list") }
        guard let legacy = model.faces.first(where: { $0.id == "local-reference" }),
              model.accessStatus[legacy.id] == .needsPIN, try library.unlockProfiles().needsPIN == [legacy] else { throw Failed(check: "legacy PIN required") }
        try model.setPIN(FacePIN("0012")!, for: legacy)
        guard model.accessStatus[legacy.id] == .all else { throw Failed(check: "legacy access after PIN") }
        guard try library.read(legacy.id).allowedApps == nil, try library.unlockProfiles().profiles.contains(where: { $0.face == legacy }) else { throw Failed(check: "legacy PIN migration") }
        model.prepare(second)
        guard model.canStart && model.profile?.matches([sample,sample,sample]) == true else { throw Failed(check: "select") }
        model.erase(first)
        model.prepare(nil)
        guard !model.canStart, model.faces.count == 2 else { throw Failed(check: "delete and new scan") }
        model.name = "Người dùng"
        guard model.canStart, try library.read("local-reference").matches([sample,sample,sample]) else { throw Failed(check: "legacy read") }

        let sidePrint = FacePrint(pixels: (0..<side*side).map { UInt8(($0 / side) % 8 < 4 ? 40 : 180) })!
        model.prepare(second)
        model.start()
        for index in 0..<12 {
            camera.receive?(.frame(index.isMultiple(of: 3) ? sidePrint : sample, ""))
        }
        guard model.active, model.outcome == nil else { throw Failed(check: "intermittent Compare match") }
        camera.receive?(.frame(nil, ""))
        for _ in 1..<FaceMatchRun.requiredFrames { camera.receive?(.frame(sample, "")) }
        guard model.active else { throw Failed(check: "Compare accepted an interrupted streak") }
        camera.receive?(.frame(sample, ""))
        guard model.outcome == true else { throw Failed(check: "Compare rejected a full streak") }
        let angles = [(0,0), (20,0), (-20,0), (8,6), (-7,-6)]
        func feed(_ pose: (Int, Int), _ print: FacePrint) {
            for _ in 0..<4 {
                camera.receive?(.frame(print, "", angles: FaceAngles(yaw: Double(pose.0), pitch: Double(pose.1))))
            }
        }
        model.prepare(second, updatingAngles: true)
        guard model.mode == .circle else { throw Failed(check: "default circular scan") }
        model.mode = .five
        try model.setPIN(FacePIN("0123")!, for: second)
        model.start()
        let previousSession = camera.receive
        feed(angles[0], sample)
        model.end()
        guard try !library.read(second.id).containsMatch(for: sidePrint) else { throw Failed(check: "partial update wrote data") }
        model.start()
        for _ in 0..<4 {
            previousSession?(.frame(sample, "", angles: FaceAngles(yaw: 0, pitch: 0)))
        }
        previousSession?(.failed("Late timeout"))
        guard model.active, model.capturedAngles == 0 else { throw Failed(check: "old camera callback affected restarted enrollment") }
        feed(angles[0], sidePrint)
        guard model.capturedAngles == 0 else { throw Failed(check: "profile update accepted another identity as the reference") }
        feed(angles[0], sample)
        feed(angles[4], sidePrint)
        guard model.capturedAngles == 1 else { throw Failed(check: "continuous enrollment mixed identities") }
        feed(angles[0], sample)
        feed(angles[4], sample)
        camera.receive?(.failed("Hết thời gian quét khuôn mặt."))
        guard !model.active, model.capturedAngles == 2, !model.canSaveEarly else { throw Failed(check: "pause update") }
        model.start()
        feed(angles[1], sidePrint)
        guard model.capturedAngles == 2 else { throw Failed(check: "new session must verify front first") }
        feed(angles[0], sample)
        for index in [3, 1, 2] { feed(angles[index], sample) }
        let saved = try library.read(second.id)
        guard model.outcome == true, model.selected == second, camera.receive == nil,
              !saved.containsMatch(for: sidePrint), saved.containsMatch(for: sample), saved.pin?.matches("0123") == true,
              try library.list().count == 2 else { throw Failed(check: "five-pose update in place") }
        model.prepare(nil)
        model.name = "Năm góc"
        model.start()
        for pose in [(0,0), (6,1), (-7,0), (1,5), (0,-5)] { feed(pose, sample) }
        guard model.pendingProfile != nil, !model.active, !model.canStart, try library.list().count == 2 else { throw Failed(check: "full scan saved before PIN") }
        try model.finishNewProfile(pin: FacePIN("0712")!)
        guard model.outcome == true, model.profile?.allowedApps == [], model.profile?.pin?.matches("0712") == true, try library.list().count == 3 else { throw Failed(check: "five-pose enrollment") }

        model.prepare(nil)
        model.name = "Đăng ký nhanh"
        model.start()
        guard !model.canSaveEarly else { throw Failed(check: "empty profile") }
        feed(angles[0], sample)
        guard model.canSaveEarly else { throw Failed(check: "front only save unavailable") }
        model.saveAvailableAngles()
        guard model.pendingProfile != nil, try library.list().count == 3 else { throw Failed(check: "partial scan saved before PIN") }
        model.end()
        guard model.pendingProfile == nil, try library.list().count == 3 else { throw Failed(check: "cancel pending enrollment") }
        model.prepare(nil)
        model.name = "Đăng ký nhanh"
        model.start()
        feed(angles[0], sample)
        model.saveAvailableAngles()
        try model.finishNewProfile(pin: FacePIN("0042")!)
        guard model.outcome == true, !model.active, let quick = model.selected,
              try library.read(quick.id).pin?.matches("0042") == true, try library.read(quick.id).allowedApps == [],
              try library.read(quick.id).containsMatch(for: sample), try library.list().count == 4
        else { throw Failed(check: "front only save") }

        var modern = sample
        modern.enrollmentEmbedding = [1] + [Float](repeating: 0, count: 127)
        model.prepare(second, updatingAngles: true)
        model.mode = .circle
        model.start()
        for pose in [(0,0), (0,-10), (-12,-9), (-15,0), (-12,9)] { feed(pose, modern) }
        guard model.active, model.capturedAngles == 5, model.ring?.captured.count == 4, !model.canSaveEarly,
              try library.read(second.id).enrollmentReference?.enrollmentEmbedding == nil
        else { throw Failed(check: "circle must not finish at five angles") }
        camera.receive?(.failed("Timeout"))
        model.start()
        for pose in [(0,0), (0,10), (12,9), (15,0), (12,-9)] { feed(pose, modern) }
        let upgraded = try library.read(second.id)
        guard model.outcome == true, upgraded.pin?.matches("0123") == true,
              upgraded.containsMatch(for: modern), !upgraded.containsMatch(for: sample)
        else { throw Failed(check: "nine-angle migration and PIN retention") }
        model.prepare(nil)
        model.name = "Vòng tròn"
        model.start()
        for pose in [(0,0), (0,-10), (-12,-9), (-15,0), (-12,9), (0,10), (12,9), (15,0), (12,-9)] {
            feed(pose, modern)
        }
        guard !model.active, model.pendingProfile != nil, try library.list().count == 4 else {
            throw Failed(check: "nine angles must still require PIN")
        }
        model.end()
    }
}
