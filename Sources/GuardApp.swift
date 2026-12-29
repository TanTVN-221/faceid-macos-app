import AppKit
import LocalAuthentication
import ServiceManagement

@MainActor
final class GuardApp: NSObject, NSApplicationDelegate, NSMenuDelegate, ObservableObject {
    private let workspace = NSWorkspace.shared
    private let defaults: UserDefaults
    private let faceLibrary: FaceLibrary
    private let makeUnlockCapture: @MainActor () -> FrameCapture
    private let makeAuthContext: () -> LAContext
    private let activateApp: (NSRunningApplication) -> Bool
    private let tracksProcess: (NSRunningApplication) -> Bool

    init(defaults: UserDefaults = .standard, faceLibrary: FaceLibrary = FaceLibrary(),
         makeUnlockCapture: @escaping @MainActor () -> FrameCapture = { FaceCapture(purpose: .unlock) },
         makeAuthContext: @escaping () -> LAContext = { LAContext() },
         activateApp: @escaping (NSRunningApplication) -> Bool = {
             $0.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
         },
         tracksProcess: @escaping (NSRunningApplication) -> Bool = { _ in true }) {
        let selection = Set((defaults.stringArray(forKey: "protectedApplications") ?? []).filter(AppTarget.allowed))
        self.selected = selection
        let saved = defaults.dictionary(forKey: "autoLockSeconds") ?? [:]
        self.autoLocks = saved.filter { selection.contains($0.key) }.compactMapValues { value in
            (value as? Int).flatMap(AutoLock.init(rawValue:))
        }
        self.paths = defaults.dictionary(forKey: "protectedAppPaths") as? [String: String] ?? [:]
        self.requirements = defaults.dictionary(forKey: "protectedAppRequirements") as? [String: Data] ?? [:]
        self.makeUnlockCapture = makeUnlockCapture
        self.makeAuthContext = makeAuthContext
        self.activateApp = activateApp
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
    private var resumeUnlock: String?
    private var wakeTask: Task<Void, Never>?
    private var revealTask: Task<Void, Never>?
    private var revealTarget: NSRunningApplication?
    private var relocking: [NSRunningApplication: TimeInterval] = [:]
    private var hiding = HideTracker()
    @Published private(set) var hideFailures = Set<String>()
    private var holdCurtainUntil: TimeInterval = 0
    @Published private var note = ""
    var statusMessage: String {
        guard !hideFailures.isEmpty else { return note }
        let names = hideFailures.sorted().map(appName).joined(separator: ", ")
        return uiText("Không ẩn được \(names). Nội dung có thể hiển thị.", "Could not hide \(names). Content may be visible.")
    }
    var loginStatus: SMAppService.Status { login.status }
    var protectionEnabled: Bool { protected }
    @Published private(set) var selected: Set<String>
    @Published private var autoLocks: [String: AutoLock]
    private var paths: [String: String]
    private var requirements: [String: Data]
    private var requested = [String: NSRunningApplication]()
    private var granted = [String: NSRunningApplication]()
    private var protected: Bool { !selected.isEmpty }
    func isProtected(_ id: String) -> Bool { selected.contains(id) }
    func autoLock(for id: String) -> AutoLock { autoLocks[id] ?? .off }
    func isUnlocked(_ id: String) -> Bool { granted[id].map(hasGrant) == true }
    func secondsUntilLock(_ id: String) -> Int? {
        guard isUnlocked(id) else { return nil }
        return access.secondsUntilLock(id, now: ProcessInfo.processInfo.systemUptime)
    }
    private var running: [NSRunningApplication] {
        workspace.runningApplications.filter {
            guard let id = $0.bundleIdentifier, selected.contains(id), !$0.isTerminated,
                  $0.activationPolicy == .regular else { return false }
            return tracksProcess($0)
        }
    }

    func target(_ id: String) -> AppTarget {
        let path = paths[id].map { URL(fileURLWithPath: $0) }
        if let url = path ?? workspace.urlForApplication(withBundleIdentifier: id),
           let app = AppTarget.inspect(url), app.id == id { return app }
        let name = id == "com.brave.Browser" ? "Brave" : path?.deletingPathExtension().lastPathComponent ?? id
        return AppTarget(id: id, name: name, url: nil)
    }

    private func appName(_ id: String) -> String {
        if id == "com.brave.Browser" { return "Brave" }
        return requested[id]?.localizedName ?? target(id).name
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
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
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
            // Opening settings counts as leaving the app. A transient Guard prompt does not.
            self.switched(to: ProcessInfo.processInfo.processIdentifier)
            self.settings = SettingsWindow(owner: self, library: self.faceLibrary)
            self.settings?.show(faces: faces)
        }
    }

    func applicationWillHide(_ notification: Notification) { settings?.hide() }

    private func updateIcon() {
        let symbol = protected ? "lock.shield.fill" : "shield.slash"
        status.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Brave Guard")
        status.button?.toolTip = "Brave Guard"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let count = selected.count
        add(protected ? uiText("Bảo vệ \(count) ứng dụng", "Protected apps · \(count)") :
            uiText("Bảo vệ đang tắt", "Protection is off"), nil, to: menu)
        if !statusMessage.isEmpty { add(statusMessage, nil, to: menu) }
        menu.addItem(.separator())
        add(uiText("Mở Brave Guard", "Open Brave Guard"), #selector(showSettings), to: menu)
        if protected {
            add(uiText("Khóa tất cả", "Lock all"), #selector(lockNow), to: menu)
            for app in selected.map(target).sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                let item = NSMenuItem(title: app.name, action: nil, keyEquivalent: "")
                if let url = app.url {
                    let image = workspace.icon(forFile: url.path)
                    image.size = NSSize(width: 16, height: 16)
                    item.image = image
                }
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                add(uiText("Mở \(app.name)…", "Open \(app.name)…"), #selector(menuOpen(_:)), to: submenu)
                submenu.items.last?.representedObject = app.id
                add(uiText("Khóa ngay", "Lock now"), #selector(menuLock(_:)), to: submenu)
                submenu.items.last?.representedObject = app.id
                item.submenu = submenu
                menu.addItem(item)
            }
        }
        add(uiText("Quét khuôn mặt 2D…", "Scan a face…"), #selector(showFaceScan), to: menu)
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

    @objc private func menuOpen(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { openApplication(id) }
    }

    @objc private func menuLock(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { lockApplication(id) }
    }

    func setAutoLock(_ policy: AutoLock, for id: String) {
        guard isProtected(id), autoLock(for: id) != policy else { return }
        authenticate(.setAutoLock(id, policy))
    }

    private func saveAutoLocks() {
        defaults.set(autoLocks.mapValues(\.rawValue), forKey: "autoLockSeconds")
    }

    func changeProtection(_ targets: [AppTarget], enabled: Bool) {
        guard !targets.isEmpty else { return }
        authenticate(.changeProtection(enabled)) { [weak self] in
            guard let self else { return }
            var updated = self.selected
            var skipped = false
            for target in targets {
                let id = target.id
                if enabled {
                    guard let url = target.url, let app = AppTarget.inspect(url), app.id == id else {
                        skipped = true
                        continue
                    }
                    self.paths[id] = url.path
                    self.requirements[id] = app.signingRequirement
                    updated.insert(id)
                } else {
                    updated.remove(id)
                    self.autoLocks[id] = nil
                    self.paths[id] = nil
                    self.requirements[id] = nil
                }
                self.revoke(id)
            }
            self.defaults.set(self.paths, forKey: "protectedAppPaths")
            self.defaults.set(self.requirements, forKey: "protectedAppRequirements")
            self.defaults.set(updated.sorted(), forKey: "protectedApplications")
            self.saveAutoLocks()
            self.selected = updated
            self.updateIcon()
            self.enforce()
            if skipped { self.report(uiText("Có ứng dụng không còn khả dụng.", "Some apps are no longer available.")) }
        }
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

    func credentialChanged(_ id: String) {
        PINAttempts(defaults: defaults, id: id).clear()
        revokeGrants()
        drainQueue()
    }

    // A settings edit ends all open sessions. Requests queued behind owner
    // authentication still go through drainQueue and read the updated Keychain.
    private func revokeGrants() {
        cancelReveal()
        // An open prompt or pending launch may still carry a credential
        // snapshot from before the edit. Keep unrelated queued apps in order.
        if case let .open(id)? = access.pending?.intent ?? access.launching?.intent {
            revoke(id)
        }
        for app in granted.values { markRelocking(app) }
        granted.removeAll()
        access.revokeGrants()
        objectWillChange.send()
        enforce()
    }

    private func relock() {
        cancelReveal()
        wakeTask?.cancel()
        wakeTask = nil
        resumeUnlock = nil
        unlockPrompt?.stop()
        unlockPrompt = nil
        settings?.hide()
        requested.removeAll()
        for app in granted.values { markRelocking(app) }
        granted.removeAll()
        access.lockAll()
        objectWillChange.send()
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
        // only the interrupted scan's destination, never its authentication or queued requests.
        var interrupted = resumeUnlock
        if unlockPrompt != nil, case let .open(id)? = access.pending?.intent { interrupted = id }
        relock()
        resumeUnlock = interrupted
        guard suspended.isEmpty, let id = resumeUnlock else { return }
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400), clock: .suspending)
            guard !Task.isCancelled, let self, self.suspended.isEmpty else { return }
            self.resumeUnlock = nil
            self.wakeTask = nil
            self.drainQueue()
        }
        // Reserve the first slot while the camera settles. New launches wait behind it.
        openApplication(id)
    }

    @objc private func displaysChanged() {
        curtain.displaysChanged()
        enforce()
    }

    @objc private func applicationEvent(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didHideApplicationNotification {
            // A real hide completes the lock. A user can reopen immediately.
            relocking[app] = nil
            return
        }
        defer { drainQueue() }
        if notification.name == NSWorkspace.didActivateApplicationNotification,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier, app.activationPolicy == .regular {
            settings?.hide()
            // An actual foreground switch ends the retry window. Never pull
            // focus back if the user already chose a different application.
            // A launch-time hide can temporarily return focus to the app behind
            // the target. Wait for the reveal check instead of dropping the grant.
            let transient = revealTarget.map { !$0.isEqual(app) && ($0.isHidden || !$0.isFinishedLaunching) } ?? false
            if !transient && app.isActive && tracksProcess(app) {
                if let target = revealTarget, !target.isEqual(app) { cancelReveal() }
                switched(to: app.processIdentifier)
            }
        }
        guard let id = app.bundleIdentifier, isProtected(id), tracksProcess(app) else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            if requested[id]?.isEqual(app) == true || granted[id]?.isEqual(app) == true || resumeUnlock == id {
                lockApplication(id)
            }
            return
        }
        guard app.activationPolicy == .regular else { return }
        expireGrants()
        // A delayed activation or unhide from our own reveal can arrive after
        // Lock all, even before the app has resigned the foreground.
        let wantsOpen = app.isActive && (notification.name == NSWorkspace.didActivateApplicationNotification ||
            notification.name == NSWorkspace.didUnhideApplicationNotification)
        let wasRelocking = (relocking[app] ?? 0) > ProcessInfo.processInfo.systemUptime
        let denied = !hasGrant(for: app)
        if denied {
            // Hide and cover immediately, even if AppKit still reports the old hidden state.
            if !hiding.failures.contains(app.processIdentifier) { coverTransition() }
            _ = app.hide()
        }
        enforce()
        let launchedForScan = notification.name == NSWorkspace.didLaunchApplicationNotification
        if (wantsOpen || launchedForScan) && denied && !wasRelocking { requestOpen(id, instance: app) }
    }

    func hasGrant(for app: NSRunningApplication) -> Bool {
        guard let identifier = app.bundleIdentifier else { return false }
        return !app.isTerminated && granted[identifier]?.isEqual(app) == true &&
            access.permits(identifier, pid: app.processIdentifier)
    }

    private func coverTransition() {
        curtain.show()
        holdCurtainUntil = ProcessInfo.processInfo.systemUptime + 0.45
    }

    private func switched(to pid: pid_t) {
        guard !autoLocks.isEmpty, !granted.isEmpty else { return }
        let previous = access.deadlines
        let expired = access.switched(to: pid, rules: autoLocks, now: ProcessInfo.processInfo.systemUptime)
        if !expired.isEmpty {
            removeGrants(expired)
            enforce()
        } else if previous != access.deadlines {
            objectWillChange.send()
        }
    }

    private func expireGrants() {
        guard !autoLocks.isEmpty, !granted.isEmpty else { return }
        removeGrants(access.expire(now: ProcessInfo.processInfo.systemUptime))
    }

    private func removeGrants(_ expired: Set<String>) {
        guard !expired.isEmpty else { return }
        if let id = revealTarget?.bundleIdentifier, expired.contains(id) { cancelReveal() }
        for id in expired { granted[id] = nil }
        objectWillChange.send()
    }

    private func markRelocking(_ app: NSRunningApplication) {
        // AppKit may briefly report hidden + inactive while an earlier reveal
        // is still in flight. Ignore only workspace events for this instance.
        relocking[app] = ProcessInfo.processInfo.systemUptime + 0.45
    }

    private func enforce() {
        expireGrants()
        let visible = protected ? running.filter { !hasGrant(for: $0) && !$0.isHidden } : []
        let now = ProcessInfo.processInfo.systemUptime
        relocking = relocking.filter { app, deadline in
            now < deadline && !app.isTerminated && !hasGrant(for: app)
        }
        hiding.update(visible: Set(visible.map(\.processIdentifier)), now: now)
        let failed = Set(visible.filter { hiding.failures.contains($0.processIdentifier) }.compactMap(\.bundleIdentifier))
        if failed != hideFailures {
            hideFailures = failed
            status.button?.toolTip = statusMessage.isEmpty ? "Brave Guard" : statusMessage
        }
        if hiding.needsCover {
            curtain.show()
        } else if !protected || now >= holdCurtainUntil {
            curtain.dismiss()
        }
        for app in visible { _ = app.hide() }
    }

    func openApplication(_ id: String) {
        guard isProtected(id) else { return }
        expireGrants()
        if let app = granted[id], hasGrant(for: app) { reveal(app); return }
        requestOpen(id, instance: running.first { $0.bundleIdentifier == id })
    }

    private func requestOpen(_ id: String, instance: NSRunningApplication?) {
        guard suspended.isEmpty else {
            if faceUnlockEnabled && resumeUnlock == nil { resumeUnlock = id }
            return
        }
        guard access.enqueue(id) else { return }
        requested[id] = instance
        if let target = revealTarget, target.isFinishedLaunching, target.isActive, !target.isHidden {
            cancelReveal()
        }
        drainQueue()
    }

    private func drainQueue() {
        guard suspended.isEmpty, wakeTask == nil, revealTask == nil else { return }
        while let id = access.nextOpen() {
            guard isProtected(id), requested[id]?.isTerminated != true else {
                requested[id] = nil
                continue
            }
            settings?.hide()
            authenticate(.open(id))
            return
        }
    }

    func lockApplication(_ id: String) {
        revoke(id)
        enforce()
        drainQueue()
    }

    private func revoke(_ id: String) {
        if let app = granted[id] { markRelocking(app) }
        if revealTarget?.bundleIdentifier == id { cancelReveal() }
        if resumeUnlock == id {
            wakeTask?.cancel()
            wakeTask = nil
            resumeUnlock = nil
        }
        if access.pending?.intent == .open(id) {
            unlockPrompt?.stop()
            unlockPrompt = nil
            context?.invalidate()
            context = nil
        }
        requested[id] = nil
        granted[id] = nil
        access.lock(id)
        objectWillChange.send()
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

    func profileAccess(_ face: SavedFace) throws -> Set<String>? {
        try faceLibrary.read(face.id).allowedApps
    }

    func saveAccess(_ apps: Set<String>?, for face: SavedFace, completion: @escaping (Bool) -> Void) {
        authenticate(.manageFaces) { [weak self] in
            guard let self else { return }
            do {
                try self.faceLibrary.setAccess(apps, for: face.id)
                self.revokeGrants()
                completion(true)
            } catch { completion(false) }
        }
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
        cancelReveal()
        if case let .open(id) = intent, faceUnlockEnabled {
            let profiles: [RegisteredFace]
            let unavailable: String?
            do {
                let result = try faceLibrary.unlockProfiles()
                profiles = result.profiles.filter { $0.profile.allows(id) }
                if profiles.isEmpty && !result.profiles.isEmpty {
                    systemAuth(request)
                    return
                }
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
            let prompt = FaceUnlockPrompt(appName: appName(id), registered: profiles, defaults: defaults, capture: makeUnlockCapture(),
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
        case let .open(id): reason = uiText("Mở khóa \(appName(id)).", "Unlock \(appName(id)).")
        case let .setAutoLock(id, policy):
            let name = appName(id)
            reason = uiText("Đổi tự khóa của \(name) thành “\(policy.title)”. Ứng dụng sẽ khóa lại.",
                            "Set auto-lock for \(name) to “\(policy.title)”. This will lock the app.")
        case let .changeProtection(enabled):
            reason = enabled ? uiText("Bật bảo vệ ứng dụng đã chọn.", "Protect the selected apps.") :
                uiText("Tắt bảo vệ ứng dụng đã chọn.", "Stop protecting the selected apps.")
        case .disableLogin: reason = uiText("Tắt tự động mở Brave Guard khi đăng nhập.", "Stop opening Brave Guard at login.")
        case .quit: reason = uiText("Thoát Brave Guard và dừng bảo vệ.", "Quit Brave Guard and stop protecting apps.")
        case .openSettings: reason = uiText("Mở giao diện quản lý Brave Guard.", "Open Brave Guard settings.")
        case .manageFaces: reason = uiText("Thay đổi danh sách khuôn mặt được phép mở ứng dụng.", "Change which faces can unlock protected apps.")
        case let .setFaceUnlock(enabled):
            reason = enabled ? uiText("Cho phép mở ứng dụng bằng camera 2D theo quyền của từng hồ sơ.", "Enable 2D face unlock according to each profile’s app permissions.") : uiText("Tắt mở khóa bằng khuôn mặt.", "Turn off face unlock for protected apps.")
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
        defer { drainQueue() }
        var instance: NSRunningApplication?
        if case let .open(id) = request.intent {
            instance = requested.removeValue(forKey: id)
            guard selected.contains(id), instance?.isTerminated != true else {
                access.lock(id)
                return
            }
        }
        let pids: Set<pid_t> = instance.map { [$0.processIdentifier] } ?? []
        guard access.finish(request, success: success, pids: pids) else {
            report(error ?? uiText("Đã hủy xác thực.", "Authentication cancelled."))
            enforce()
            return
        }
        note = ""
        switch request.intent {
        case let .open(id):
            if let app = instance {
                guard matchesTarget(app, id: id) else { rejectLaunch(id); return }
                granted[id] = app
                objectWillChange.send()
                enforce()
                reveal(app)
            } else { launch(request, id: id) }
        case .changeProtection: onApproval?()
        case let .setAutoLock(id, policy):
            guard isProtected(id) else { return }
            autoLocks[id] = policy == .off ? nil : policy
            saveAutoLocks()
            revoke(id)
            enforce()
        case .disableLogin: changeLogin(enabled: false)
        case .quit:
            approvedQuit = true
            NSApp.terminate(nil)
        case let .setFaceUnlock(enabled):
            defaults.set(enabled, forKey: "faceUnlockEnabled")
            revokeGrants()
        case .manageFaces, .openSettings: onApproval?()
        }
    }

    private func matchesTarget(_ app: NSRunningApplication, id: String) -> Bool {
        guard app.bundleIdentifier == id, !app.isTerminated, tracksProcess(app) else { return false }
        guard let path = paths[id] else { return true } // Legacy Brave selection.
        guard let url = app.bundleURL, let candidate = AppTarget.inspect(url),
              candidate.id == id, candidate.url?.path == path else { return false }
        return candidate.matches(requirements[id])
    }

    private func rejectLaunch(_ id: String) {
        revoke(id)
        report(uiText("Không xác minh được \(id). Hãy chọn lại ứng dụng.", "Could not verify \(id). Select the app again."))
        enforce()
    }

    private func launch(_ request: AccessRequest, id: String) {
        let target = target(id)
        guard let url = target.url, target.matches(requirements[id]) else { rejectLaunch(id); return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        workspace.openApplication(at: url, configuration: config) { app, _ in
            DispatchQueue.main.async {
                guard self.access.launching == request else { return }
                defer { self.drainQueue() }
                guard let app, self.matchesTarget(app, id: id),
                      self.access.bindLaunch(request, app: id, pid: app.processIdentifier) else {
                    self.rejectLaunch(id)
                    return
                }
                self.granted[id] = app
                self.objectWillChange.send()
                self.enforce()
                self.reveal(app, launched: true)
            }
        }
    }

    private func cancelReveal() {
        revealTask?.cancel()
        revealTask = nil
        revealTarget = nil
    }

    private func reveal(_ app: NSRunningApplication, launched: Bool = false) {
        guard hasGrant(for: app), access.pending == nil else { return }
        cancelReveal()
        revealTarget = app
        // Launch Services may return a process before AppKit has created its
        // first window. Keep the next prompt from taking focus during handoff.
        revealTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.revealTask = nil
                    self.revealTarget = nil
                    self.drainQueue()
                }
            }
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while !app.isFinishedLaunching && ProcessInfo.processInfo.systemUptime < deadline {
                guard !Task.isCancelled, self.hasGrant(for: app) else { return }
                try? await Task.sleep(for: .milliseconds(60))
            }
            // Let the hide requested by willLaunch finish before activating.
            if launched { try? await Task.sleep(for: .milliseconds(180)) }
            for _ in 0..<2 {
                guard !Task.isCancelled, self.hasGrant(for: app) else { return }
                guard app.isFinishedLaunching else { break }
                if app.isHidden { _ = app.unhide() }
                let accepted = self.activateApp(app)
                try? await Task.sleep(for: .milliseconds(accepted ? 180 : 90))
                guard !Task.isCancelled, self.hasGrant(for: app) else { return }
                if app.isActive && !app.isHidden { return }
            }
            // A background process may be denied direct activation. Use the
            // Dock-style reopen path only for the same verified, live app.
            // Never transfer its grant to the process returned by Launch Services.
            if app.isFinishedLaunching, let id = app.bundleIdentifier,
               let url = app.bundleURL, self.matchesTarget(app, id: id) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.createsNewApplicationInstance = false
                self.workspace.openApplication(at: url, configuration: config) { _, _ in }
                for _ in 0..<12 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, self.hasGrant(for: app) else { return }
                    if app.isActive && !app.isHidden { return }
                }
            }
            let name = app.localizedName ?? "App"
            self.report(uiText("Không đưa được \(name) lên trước. Hãy chọn ứng dụng trong Dock.",
                               "Could not bring \(name) forward. Select it in the Dock."))
        }
    }

    private func report(_ message: String) {
        note = message
        status.button?.toolTip = message
    }
}
