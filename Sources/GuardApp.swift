import AppKit
import LocalAuthentication
import ServiceManagement

@MainActor
final class GuardApp: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
    private let brave: String
    private let workspace = NSWorkspace.shared
    private let defaults: UserDefaults
    private let faceLibrary: FaceLibrary
    private let makeUnlockCapture: @MainActor () -> FrameCapture
    private let makeAuthContext: () -> LAContext
    private let tracksProcess: (NSRunningApplication) -> Bool

    init(defaults: UserDefaults = .standard, protectedBundleID: String = "com.brave.Browser", faceLibrary: FaceLibrary = FaceLibrary(),
         makeUnlockCapture: @escaping @MainActor () -> FrameCapture = { FaceCapture(purpose: .unlock) },
         makeAuthContext: @escaping () -> LAContext = { LAContext() },
         tracksProcess: @escaping (NSRunningApplication) -> Bool = { _ in true }) {
        self.brave = protectedBundleID
        self.makeUnlockCapture = makeUnlockCapture
        self.makeAuthContext = makeAuthContext
        self.faceLibrary = faceLibrary
        self.defaults = defaults
        self.tracksProcess = tracksProcess
        super.init()
    }
    private let curtain = PrivacyCurtain()
    private let login = SMAppService.mainApp
    private var access = AccessState()
    private var settings: SettingsWindow?
    private var approvedQuit = false
    private var unlockPrompt: FaceUnlockPrompt?
    var faceUnlockEnabled: Bool { defaults.bool(forKey: "faceUnlockEnabled") }
    private var context: LAContext?
    private var status: NSStatusItem!
    private var timer: Timer?
    private var suspended = Set<String>()
    private var resumeUnlock = false
    private var wakeTask: Task<Void, Never>?
    private var hideStarted: TimeInterval?
    private var holdCurtainUntil: TimeInterval = 0
    @Published private var note = ""
    var statusMessage: String { note }
    var loginStatus: SMAppService.Status { login.status }
    var protectionEnabled: Bool { protected }
    private var protected: Bool {
        (defaults.stringArray(forKey: "protectedApplications") ?? []).contains(brave)
    }
    private var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: brave).filter { !$0.isTerminated && tracksProcess($0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        status.menu = menu
        updateIcon()
        let center = workspace.notificationCenter
        for name in [NSWorkspace.willLaunchApplicationNotification, NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(applicationEvent), name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(sessionEvent), name: name, object: nil)
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(sessionEvent),
                                                                name: .init(name), object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        relock()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.enforce() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if NSApp.delegate === self {
            InterfaceAppearance.apply()
            installAppMenu()
            let event = NSAppleEventManager.shared().currentAppleEvent
            let loginLaunch = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == keyAELaunchedAsLogInItem
                || event?.paramDescriptor(forKeyword: AEKeyword(keyAELaunchedAsLogInItem)) != nil
            if !loginLaunch { showSettings() }
        }
    }

    func refreshInterfaceLanguage() {
        note = ""
        installAppMenu()
    }

    private func installAppMenu() {
        let bar = NSMenu()
        let appMenu = NSMenu()
        let root = bar.addItem(withTitle: "Brave Guard", action: nil, keyEquivalent: "")
        root.submenu = appMenu
        let settingsItem = appMenu.addItem(withTitle: uiText("Mở Brave Guard", "Open Brave Guard"), action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        let quitItem = appMenu.addItem(withTitle: uiText("Thoát Brave Guard…", "Quit Brave Guard…"), action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        let edit = NSMenu(title: uiText("Sửa", "Edit"))
        bar.addItem(withTitle: uiText("Sửa", "Edit"), action: nil, keyEquivalent: "").submenu = edit
        for (title, action, key) in [(uiText("Cắt", "Cut"), "cut:", "x"), (uiText("Sao chép", "Copy"), "copy:", "c"),
                                     (uiText("Dán", "Paste"), "paste:", "v"), (uiText("Chọn tất cả", "Select All"), "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let windows = NSMenu(title: uiText("Cửa sổ", "Window"))
        bar.addItem(withTitle: uiText("Cửa sổ", "Window"), action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: uiText("Đóng", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) { objectWillChange.send() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue
        if approvedQuit || !protected || [kAEShutDown, kAERestart, kAEReallyLogOut].contains(reason ?? 0) {
            return .terminateNow
        }
        authenticate(.quit)
        return .terminateCancel
    }

    @objc private func showSettings() { openSettings(faces: false) }

    private func openSettings(faces: Bool) {
        guard suspended.isEmpty else { return }
        settings?.hide()
        authenticate(.openSettings) { [weak self] in
            guard let self else { return }
            self.settings = SettingsWindow(owner: self, library: self.faceLibrary)
            self.settings?.show(faces: faces)
        }
    }

    func applicationWillHide(_ notification: Notification) { settings?.hide() }

    private func welcome() {
        let alert = NSAlert()
        alert.messageText = uiText("Brave Guard · Bản thử nghiệm", "Brave Guard · Preview")
        alert.informativeText = uiText("Kiểm thử trên Mac đã ghi nhận tiêu đề tab và nội dung xuất hiện trước khi xác thực. Chỉ bật để thử với dữ liệu mẫu.", "Tests on this Mac have shown that tab titles and page content can appear before authentication. Enable only with test data.")
        alert.addButton(withTitle: uiText("Để sau", "Later"))
        alert.addButton(withTitle: uiText("Bật để thử", "Enable for testing"))
        NSApp.activate(ignoringOtherApps: true)
        setProtection(alert.runModal() == .alertSecondButtonReturn)
    }

    private func updateIcon() {
        let symbol = protected ? "lock.shield.fill" : "shield.slash"
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Brave Guard")
        status.button?.toolTip = "Brave Guard"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let granted = running.contains { access.permits(brave, pid: $0.processIdentifier) }
        add(protected ? (granted ? uiText("Brave đã mở khóa", "Brave is unlocked") : uiText("Đang bảo vệ Brave", "Protecting Brave")) : uiText("Bảo vệ đang tắt", "Protection is off"), nil, to: menu)
        if !note.isEmpty { add(note, nil, to: menu) }
        menu.addItem(.separator())
        add(uiText("Mở Brave Guard", "Open Brave Guard"), #selector(showSettings), to: menu)
        if protected {
            add(uiText("Mở Brave…", "Open Brave…"), #selector(openBrave), to: menu)
            add(uiText("Khóa Brave ngay", "Lock Brave now"), #selector(lockNow), to: menu)
        }
        add(uiText("Quét khuôn mặt 2D…", "Scan a face…"), #selector(showFaceScan), to: menu)
        add(protected ? uiText("Tắt bảo vệ…", "Turn off protection…") : uiText("Bật bảo vệ Brave", "Protect Brave"), #selector(toggleProtection), to: menu)
        menu.addItem(.separator())
        switch login.status {
        case .enabled: add(uiText("✓ Mở khi đăng nhập", "✓ Open at login"), #selector(toggleLogin), to: menu)
        case .requiresApproval: add(uiText("Cho phép mở khi đăng nhập…", "Allow opening at login…"), #selector(loginSettings), to: menu)
        default: add(uiText("Mở khi đăng nhập", "Open at login"), #selector(toggleLogin), to: menu)
        }
        add(uiText("Thoát Brave Guard…", "Quit Brave Guard…"), #selector(quit), to: menu)
    }

    private func add(_ title: String, _ action: Selector?, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = action != nil
    }

    @objc private func showFaceScan() { openSettings(faces: true) }

    @objc func toggleProtection() {
        if protected { authenticate(.disable) } else { welcome() }
    }

    private func setProtection(_ enabled: Bool) {
        defaults.set(enabled ? [brave] : [], forKey: "protectedApplications")
        note = ""
        relock(closeSettings: false)
        updateIcon()
    }

    @objc func loginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc func toggleLogin() {
        if login.status == .enabled && protected {
            authenticate(.disableLogin)
            return
        }
        changeLogin(enabled: login.status != .enabled)
    }

    private func changeLogin(enabled: Bool) {
        do {
            if enabled { try login.register() } else { try login.unregister() }
            note = ""
            if login.status == .requiresApproval { loginSettings() }
        } catch {
            report(uiText("Mục đăng nhập: ", "Login item: ") + error.localizedDescription)
        }
    }

    @objc private func quit() {
        if protected { authenticate(.quit) } else { NSApp.terminate(nil) }
    }

    @objc func lockNow() { note = ""; relock() }

    private func relock(closeSettings: Bool = true) {
        wakeTask?.cancel()
        wakeTask = nil
        resumeUnlock = false
        unlockPrompt?.stop()
        unlockPrompt = nil
        if closeSettings { settings?.hide() }
        access.lockAll()
        context?.invalidate()
        context = nil
        enforce()
    }

    @objc private func sessionEvent(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.willSleepNotification: suspended.insert("sleep")
        case NSWorkspace.didWakeNotification: suspended.remove("sleep")
        case NSWorkspace.screensDidSleepNotification: suspended.insert("display")
        case NSWorkspace.screensDidWakeNotification: suspended.remove("display")
        case NSWorkspace.sessionDidResignActiveNotification: suspended.insert("session")
        case NSWorkspace.sessionDidBecomeActiveNotification: suspended.remove("session")
        case .init("com.apple.screenIsLocked"): suspended.insert("lock")
        case .init("com.apple.screenIsUnlocked"): suspended.remove("lock")
        default: return
        }
        // Wake, display and login events may arrive in separate bursts. Preserve
        // only the request to open Brave, never the previous authentication.
        let interrupted = resumeUnlock || unlockPrompt != nil
        relock()
        resumeUnlock = interrupted
        guard suspended.isEmpty, resumeUnlock else { return }
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400), clock: .suspending)
            guard !Task.isCancelled, let self, self.suspended.isEmpty, self.resumeUnlock else { return }
            self.resumeUnlock = false
            self.wakeTask = nil
            self.openBrave()
        }
    }

    @objc private func displaysChanged() {
        curtain.displaysChanged()
        enforce()
    }

    @objc private func applicationEvent(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didActivateApplicationNotification,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier, app.activationPolicy == .regular {
            settings?.hide()
        }
        guard protected, app.bundleIdentifier == brave, tracksProcess(app) else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            relock()
            return
        }
        let wantsOpen = notification.name == NSWorkspace.didActivateApplicationNotification ||
            notification.name == NSWorkspace.didUnhideApplicationNotification
        let denied = !access.permits(brave, pid: app.processIdentifier)
        if denied {
            // Hide and cover immediately, even if AppKit still reports the old hidden state.
            coverTransition()
            _ = app.hide()
        }
        enforce()
        let launchedForScan = faceUnlockEnabled && notification.name == NSWorkspace.didLaunchApplicationNotification
        if (wantsOpen || launchedForScan) && denied { openBrave() }
    }

    func hasGrant(for app: NSRunningApplication) -> Bool {
        guard let identifier = app.bundleIdentifier else { return false }
        return access.permits(identifier, pid: app.processIdentifier)
    }

    private func coverTransition() {
        curtain.show()
        holdCurtainUntil = ProcessInfo.processInfo.systemUptime + 0.45
    }

    private func enforce() {
        let visible = protected ? running.filter { !hasGrant(for: $0) && !$0.isHidden } : []
        if visible.isEmpty {
            if !protected || ProcessInfo.processInfo.systemUptime >= holdCurtainUntil {
                curtain.dismiss()
            }
            hideStarted = nil
            return
        }
        coverTransition()
        let now = ProcessInfo.processInfo.systemUptime
        if hideStarted == nil { hideStarted = now }
        for app in visible { _ = app.hide() }
        if let start = hideStarted, now - start > 1 {
            report(uiText("Brave chưa ẩn được. Chọn Mở Brave để xác thực.", "Could not hide Brave. Choose Open Brave to authenticate."))
        }
    }

    @objc func openBrave() {
        guard protected else { return }
        guard suspended.isEmpty else {
            if faceUnlockEnabled { resumeUnlock = true }
            return
        }
        guard wakeTask == nil else { return }
        if let app = running.first(where: { access.permits(brave, pid: $0.processIdentifier) }) {
            reveal(app)
        } else {
            authenticate(.open(brave))
        }
    }

    func checkFaceAccess() {
        do {
            let faces = try faceLibrary.list(allowInteraction: true)
            guard !faces.isEmpty else { report(uiText("Chưa có khuôn mặt đã đăng ký.", "No registered faces.")); return }
            // Only a deliberate Settings action may present the Keychain's own ACL dialog.
            for face in faces { _ = try? faceLibrary.read(face.id) }
            let result = try faceLibrary.unlockProfiles()
            guard result.unreadable.isEmpty else {
                let names = result.unreadable.map(\.name).joined(separator: ", ")
                report(uiText("Không đọc được mẫu: ", "Could not read profiles: ") + names)
                return
            }
            if !result.needsPIN.isEmpty {
                let names = result.needsPIN.map(\.name).joined(separator: ", ")
                report(uiText("Hãy đặt PIN 4 số trong Khuôn mặt cho: ", "Set a four-digit PIN in Faces for: ") + names)
                return
            }
            report(uiText("Brave Guard đọc được mẫu tự động.", "Automatic access to face profiles is working."))
        } catch {
            report(uiText("Keychain chưa cho phép đọc mẫu tự động. Hãy kiểm tra quyền cho bản Brave Guard đang cài hoặc đăng ký lại mẫu.", "Keychain has not granted automatic access. Check access for this copy of Brave Guard or enroll again."))
        }
    }

    func setFaceUnlock(_ enabled: Bool) {
        guard enabled != faceUnlockEnabled else { return }
        authenticate(.setFaceUnlock(enabled))
    }

    func manageFaces(_ perform: @escaping () -> Void) {
        if faceUnlockEnabled {
            authenticate(.manageFaces, onApproval: perform)
        } else {
            perform()
        }
    }

    private func authenticate(_ intent: Intent, onApproval: (() -> Void)? = nil) {
        guard suspended.isEmpty, let request = access.begin(intent) else { return }
        if case .open = intent, faceUnlockEnabled {
            settings?.hide()
            let profiles: [RegisteredFace]
            let unavailable: String?
            do {
                let result = try faceLibrary.unlockProfiles()
                profiles = result.profiles
                if result.unreadable.isEmpty {
                    let reason = result.needsPIN.isEmpty ? uiText("Chưa có khuôn mặt đã đăng ký.", "No registered faces.") :
                        uiText("Vào Brave Guard → Khuôn mặt → Đặt PIN để dùng hồ sơ này.", "Open Brave Guard → Faces → Set PIN to enable your profile.")
                    unavailable = profiles.isEmpty ? reason : nil
                } else {
                    let warning = uiText("Một số mẫu không đọc được. Chọn “Kiểm tra quyền đọc mẫu” trong Cài đặt.", "Some profiles could not be read. Choose “Check profile access” in Settings.")
                    report(warning)
                    unavailable = profiles.isEmpty ? warning : nil
                }
            } catch {
                profiles = []
                unavailable = uiText("Không thể đọc mẫu tự động. Trong Cài đặt của Brave Guard, chọn “Kiểm tra quyền đọc mẫu”.", "Could not read face profiles. Choose “Check profile access” in Brave Guard settings.")
            }
            let prompt = FaceUnlockPrompt(registered: profiles, defaults: defaults, capture: makeUnlockCapture(),
                                          makeAuthContext: makeAuthContext) { [weak self] result in
                guard let self, self.access.pending == request else { return }
                self.unlockPrompt = nil
                switch result {
                case .authorized: self.complete(request, success: true)
                case let .system(reason): self.systemAuth(request, explanation: reason)
                case .cancelled: self.complete(request, success: false)
                }
            }
            unlockPrompt = prompt
            prompt.start(unavailable: unavailable)
            return
        }
        systemAuth(request, onApproval: onApproval)
    }

    private func systemAuth(_ request: AccessRequest, explanation: String = "", onApproval: (() -> Void)? = nil) {
        guard access.pending == request else { return }
        let auth = makeAuthContext()
        auth.touchIDAuthenticationAllowableReuseDuration = 0
        auth.localizedCancelTitle = uiText("Hủy", "Cancel")
        if case .open = request.intent, !explanation.isEmpty {
            auth.localizedFallbackTitle = uiText("Dùng mật khẩu Mac", "Use Mac password")
        }
        context = auth
        let reason: String
        switch request.intent {
        case .open: reason = uiText("Mở cửa sổ Brave trên máy Mac này.", "Open Brave windows on this Mac.")
        case .disable: reason = uiText("Tắt bảo vệ cửa sổ Brave.", "Turn off Brave window protection.")
        case .disableLogin: reason = uiText("Tắt tự động mở Brave Guard khi đăng nhập.", "Stop opening Brave Guard at login.")
        case .quit: reason = uiText("Thoát Brave Guard và dừng bảo vệ.", "Quit Brave Guard and stop protecting Brave.")
        case .openSettings: reason = uiText("Mở giao diện quản lý Brave Guard.", "Open Brave Guard settings.")
        case .manageFaces: reason = uiText("Thay đổi danh sách khuôn mặt được phép mở Brave.", "Change which faces can unlock Brave.")
        case let .setFaceUnlock(enabled):
            reason = enabled ? uiText("Cho phép tất cả mẫu khuôn mặt đã đăng ký mở Brave bằng camera 2D.", "Allow all registered faces to unlock Brave using the 2D camera.") : uiText("Tắt mở khóa Brave bằng khuôn mặt.", "Turn off face unlock for Brave.")
        }
        NSApp.activate(ignoringOtherApps: true)
        let prompt = explanation.isEmpty ? reason : explanation + " " + reason
        auth.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt) { success, error in
            DispatchQueue.main.async {
                guard self.access.pending == request else { return }
                self.context = nil
                self.complete(request, success: success, error: error?.localizedDescription, onApproval: onApproval)
            }
        }
    }

    private func complete(_ request: AccessRequest, success: Bool, error: String? = nil, onApproval: (() -> Void)? = nil) {
        guard access.pending == request else { return }
        let apps = running
        guard access.finish(request, success: success, pids: Set(apps.map(\.processIdentifier))) else {
            report(error ?? uiText("Đã hủy xác thực.", "Authentication cancelled."))
            enforce()
            return
        }
        note = ""
        switch request.intent {
        case .open:
            defaults.removeObject(forKey: "pinFailures")
            defaults.removeObject(forKey: "pinNextTry")
            enforce()
            if let app = apps.first { reveal(app) } else { launch(request) }
        case .disable: setProtection(false)
        case .disableLogin: changeLogin(enabled: false)
        case .quit:
            approvedQuit = true
            NSApp.terminate(nil)
        case let .setFaceUnlock(enabled):
            defaults.set(enabled, forKey: "faceUnlockEnabled")
            relock(closeSettings: false)
        case .manageFaces, .openSettings: onApproval?()
        }
    }

    private func launch(_ request: AccessRequest) {
        guard let url = workspace.urlForApplication(withBundleIdentifier: brave) else {
            relock()
            report(uiText("Chưa tìm thấy Brave Stable trên máy.", "Brave Stable was not found on this Mac."))
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        workspace.openApplication(at: url, configuration: config) { app, error in
            DispatchQueue.main.async {
                guard self.access.launching == request else { return }
                guard let app, !app.isTerminated, app.bundleIdentifier == self.brave,
                      self.access.bindLaunch(request, app: self.brave, pid: app.processIdentifier) else {
                    self.relock()
                    self.report(error?.localizedDescription ?? uiText("Không thể mở Brave.", "Could not open Brave."))
                    return
                }
                self.enforce()
                self.reveal(app)
            }
        }
    }

    private func reveal(_ app: NSRunningApplication) {
        guard access.permits(brave, pid: app.processIdentifier) else { return }
        _ = app.unhide()
        _ = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
    }

    private func report(_ message: String) {
        note = message
        status.button?.toolTip = message
    }
}
