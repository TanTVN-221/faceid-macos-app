import AVFoundation
import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

enum UnlockScanResult {
    case authorized, system(String), cancelled
}

@MainActor
final class FaceUnlockPrompt: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var preview: AVCaptureVideoPreviewLayer?
    @Published private(set) var progress = 0.0
    @Published private(set) var message = uiText("Đang mở camera Mac…", "Starting Mac camera…")
    @Published private(set) var scanning = false
    @Published private(set) var outcome: Bool?
    @Published private(set) var canUseSystem = false
    @Published private(set) var checkingPIN = false
    var enteringPIN: Bool { canUseSystem && !pinFaces.isEmpty }
    @Published private(set) var pinError = ""
    static let panelWidth: CGFloat = 400
    static let scanHeight: CGFloat = 408
    var panelHeight: CGFloat {
        if enteringPIN { return 350 }
        if canUseSystem { return 220 }
        return Self.scanHeight
    }
    let pinFaces: [SavedFace]
    private let makeAuthContext: () -> LAContext
    @Published private(set) var touchContext: LAContext?
    private var touchAttempt: UUID?
    private let registered: [RegisteredFace]
    private let defaults: UserDefaults
    private var deadline: SuspendingClock.Instant?
    private var deadlineTask: Task<Void, Never>?
    private let expiredMessage = uiText("Không xác nhận được khuôn mặt trong 10 giây.", "Face could not be verified within 10 seconds.")
    private var confirmation: Task<Void, Never>?
    private var scanID: UUID?
    private let capture: FrameCapture
    private var run: FaceMatchRun
    private let window: NSWindow
    private var completion: ((UnlockScanResult) -> Void)?

    let appName: String

    init(appName: String = "Brave", registered: [RegisteredFace], defaults: UserDefaults, capture: FrameCapture,
         makeAuthContext: @escaping () -> LAContext, completion: @escaping (UnlockScanResult) -> Void) {
        let eligible = registered.filter { $0.profile.pin?.isCurrent == true }
        self.appName = appName
        self.registered = eligible
        self.defaults = defaults
        self.pinFaces = eligible.map(\.face)
        self.makeAuthContext = makeAuthContext
        self.capture = capture
        run = FaceMatchRun(profiles: eligible.map(\.profile))
        self.completion = completion
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.scanHeight),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = uiText("Mở khóa \(appName)", "Unlock \(appName)")
        window.isReleasedWhenClosed = false
        window.level = .modalPanel
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        let host = NSHostingView(rootView: UnlockView(prompt: self))
        host.sizingOptions = []
        window.contentView = host
        window.center()
    }

    func start(unavailable: String?) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if unavailable != nil || registered.isEmpty {
            message = unavailable ?? uiText("Hãy đặt PIN 4 số trong Khuôn mặt.", "Set a four-digit PIN in Faces.")
            canUseSystem = true
            resizePanel()
            return
        }
        let id = UUID()
        scanID = id
        scanning = true
        progress = 0
        message = uiText("Đang mở camera Mac…", "Starting Mac camera…")
        prepareTouchID()
        // Bound startup separately: a preview layer can exist long before frames arrive.
        deadlineTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15), clock: .suspending)
            guard !Task.isCancelled, let self, self.scanID == id, self.deadline == nil else { return }
            self.pause(uiText("Camera chưa sẵn sàng.", "The camera did not start."))
        }
        capture.start(seconds: nil) { [weak self] sample in
            guard let self, self.completion != nil, self.scanID == id else { return }
            switch sample {
            case let .failed(reason):
                self.pause(reason)
            case let .preview(layer):
                self.preview = layer
            case let .frame(descriptor, guide, restarted, _):
                self.startDeadline(id)
                if let deadline = self.deadline, SuspendingClock.now >= deadline {
                    self.pause(self.expiredMessage)
                    return
                }
                if restarted { _ = self.run.observe(nil) }
                let verdict = self.run.observe(descriptor)
                let progress = Double(self.run.count) / Double(FaceMatchRun.requiredFrames)
                if self.progress != progress { self.progress = progress }
                if verdict == true { self.confirmMatch(); return }
                // A burst of misses at 30 fps can take less than half a second.
                // Allow recovery without relaxing the 12-frame same-profile rule.
                let hint = verdict == false ? uiText("Nhìn thẳng vào camera", "Look straight at the camera") : guide
                if self.message != hint { self.message = hint }
            }
        }
    }

    private func prepareTouchID() {
        let auth = makeAuthContext()
        auth.touchIDAuthenticationAllowableReuseDuration = 0
        guard auth.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              auth.biometryType == .touchID else { return }
        auth.localizedFallbackTitle = ""
        auth.localizedCancelTitle = uiText("Hủy Touch ID", "Cancel Touch ID")
        touchContext = auth
    }

    func startTouchID(in icon: LAAuthenticationView) {
        let auth = icon.context
        guard touchContext === auth, icon.window === window, window.isVisible,
              (scanning || enteringPIN), completion != nil, touchAttempt == nil else { return }
        let attempt = UUID()
        touchAttempt = attempt
        auth.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                            localizedReason: uiText("Chạm Touch ID để mở \(appName).", "Use Touch ID to unlock \(appName).")) { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self, self.touchAttempt == attempt, self.completion != nil else { return }
                self.touchContext = nil
                self.touchAttempt = nil
                if ok { self.finish(.authorized) }
            }
        }
    }

    private func startDeadline(_ id: UUID) {
        guard deadline == nil else { return }
        deadlineTask?.cancel()
        let end = SuspendingClock.now.advanced(by: .seconds(10))
        deadline = end
        deadlineTask = Task { [weak self] in
            try? await Task.sleep(until: end, clock: .suspending)
            guard !Task.isCancelled, let self, self.scanID == id else { return }
            self.pause(self.expiredMessage)
        }
    }

    private func stopTouchID() {
        let touch = touchContext
        touchContext = nil
        touch?.invalidate()
        touchAttempt = nil
    }

    private func endCapture() {
        deadlineTask?.cancel()
        deadlineTask = nil
        deadline = nil
        scanID = nil
        capture.stop()
    }

    private func confirmMatch() {
        endCapture()
        stopTouchID()
        preview = nil
        scanning = false
        outcome = true
        message = uiText("Đã nhận diện khuôn mặt", "Face recognized")
        confirmation = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled, let self, self.completion != nil else { return }
            self.finish(.authorized)
        }
    }

    private func pause(_ reason: String) {
        canUseSystem = true
        outcome = false
        endCapture()
        scanning = false
        preview = nil
        progress = 0
        message = reason
        if enteringPIN && touchContext == nil { prepareTouchID() }
        resizePanel()
    }

    private func resizePanel() {
        let content = NSRect(x: 0, y: 0, width: Self.panelWidth, height: panelHeight)
        var frame = window.frameRect(forContentRect: content)
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    func verifyPIN(_ pin: String, for id: String) async {
        guard enteringPIN, completion != nil, !checkingPIN, FacePIN.accepts(pin),
              let verifier = registered.first(where: { $0.face.id == id })?.profile.pin else { return }
        let retryDate = defaults.double(forKey: "pinNextTry")
        let wait = retryDate - Date().timeIntervalSince1970
        guard wait <= 0 else {
            pinError = uiText("Thử lại sau \(Int(ceil(min(wait, 60)))) giây.", "Try again in \(Int(ceil(min(wait, 60)))) seconds.")
            return
        }
        checkingPIN = true
        let valid = await Task.detached(priority: .userInitiated) { verifier.matches(pin) }.value
        checkingPIN = false
        guard completion != nil, canUseSystem else { return }
        if valid {
            finish(.authorized)
        } else {
            let failures = min(max(0, defaults.integer(forKey: "pinFailures")), 5) + 1
            let delay = min(60, 1 << failures)
            defaults.set(failures, forKey: "pinFailures")
            defaults.set(Date().addingTimeInterval(Double(delay)).timeIntervalSince1970, forKey: "pinNextTry")
            pinError = uiText("PIN chưa đúng. Thử lại sau \(delay) giây.", "Incorrect PIN. Try again in \(delay) seconds.")
        }
    }

    func useSystemAuthentication() {
        guard canUseSystem else { return }
        finish(.system(message))
    }

    func cancel() { finish(.cancelled) }

    private func finish(_ result: UnlockScanResult) {
        let callback = completion
        stop()
        callback?(result)
    }

    func stop() {
        confirmation?.cancel()
        confirmation = nil
        completion = nil
        endCapture()
        stopTouchID()
        preview = nil
        window.delegate = nil
        window.orderOut(nil)
        window.contentView = nil
    }

    func windowWillClose(_ notification: Notification) { finish(.cancelled) }
}

private struct TouchIDIcon: NSViewControllerRepresentable {
    let auth: LAContext
    let didAppear: (LAAuthenticationView) -> Void

    final class Controller: NSViewController {
        var didAppear: ((LAAuthenticationView) -> Void)?

        let icon: LAAuthenticationView
        private var startScheduled = false

        init(auth: LAContext) {
            icon = LAAuthenticationView(context: auth, controlSize: .mini)
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = NSView()
            // LocalAuthentication validates the native control's geometry.
            // Keep its fitting size in window coordinates, including during layout.
            icon.setFrameSize(icon.fittingSize)
            view.addSubview(icon)
            NotificationCenter.default.addObserver(self, selector: #selector(keyWindowChanged),
                                                   name: NSWindow.didBecomeKeyNotification, object: nil)
        }

        override func viewDidLayout() {
            super.viewDidLayout()
            let size = icon.fittingSize
            icon.frame = NSRect(x: (view.bounds.width - size.width) / 2,
                                y: (view.bounds.height - size.height) / 2,
                                width: size.width, height: size.height)
            scheduleStart()
        }

        override func viewDidAppear() {
            super.viewDidAppear()
            scheduleStart()
        }

        @objc private func keyWindowChanged(_ notification: Notification) {
            if notification.object as? NSWindow === view.window { scheduleStart() }
        }

        private func scheduleStart() {
            guard didAppear != nil, !startScheduled, view.window?.isKeyWindow == true else { return }
            startScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.view.layoutSubtreeIfNeeded()
                self.startScheduled = false
                guard let window = self.icon.window, window.isKeyWindow, window.isVisible,
                      !self.icon.bounds.isEmpty, self.icon.visibleRect.contains(self.icon.bounds),
                      !self.icon.isHiddenOrHasHiddenAncestor else { return }
                let start = self.didAppear
                self.didAppear = nil
                start?(self.icon)
            }
        }
    }

    func makeNSViewController(context: Context) -> Controller {
        let controller = Controller(auth: auth)
        controller.didAppear = didAppear
        return controller
    }

    func updateNSViewController(_ controller: Controller, context: Context) {}
}

private struct UnlockView: View {
    @ObservedObject var prompt: FaceUnlockPrompt
    @State private var faceID: String
    @State private var pin = ""
    @State private var focusedRow: PINRow?

    init(prompt: FaceUnlockPrompt) {
        self.prompt = prompt
        _faceID = State(initialValue: prompt.pinFaces.first?.id ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                if prompt.enteringPIN { pinForm }
                else if prompt.canUseSystem { unavailable }
                else { scan }
                // Keep the native view mounted while switching from the camera to PIN.
                if let auth = prompt.touchContext {
                    HStack(spacing: 6) {
                        TouchIDIcon(auth: auth, didAppear: prompt.startTouchID)
                            .id(ObjectIdentifier(auth)).frame(width: 24, height: 24)
                        Text(uiText("Chạm Touch ID", "Use Touch ID")).font(.callout).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 30)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 28)

            Divider()
            HStack {
                Button(uiText("Hủy", "Cancel"), action: prompt.cancel).keyboardShortcut(.cancelAction)
                Spacer()
                if prompt.canUseSystem {
                    Button(uiText("Mật khẩu Mac…", "Mac password…"), action: prompt.useSystemAuthentication)
                        .help(uiText("Chọn dùng mật khẩu trong hộp thoại macOS.", "Choose Use Password in the macOS dialog."))
                }
                if prompt.enteringPIN {
                    Button(uiText("Mở khóa", "Unlock"), action: submitPIN)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!FacePIN.accepts(pin) || prompt.checkingPIN)
                }
            }
            .padding(.horizontal, 20).frame(height: 52)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
        }
        .frame(width: FaceUnlockPrompt.panelWidth, height: prompt.panelHeight)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var scan: some View {
        VStack(spacing: 12) {
            UnlockFaceGlyph(preview: prompt.preview, progress: prompt.progress, outcome: prompt.outcome)
            Text(prompt.message)
                .font(.system(size: 16, weight: .medium)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 36)
        }
    }

    private var unavailable: some View {
        VStack(spacing: 12) {
            Label(uiText("\(prompt.appName) đang khóa", "\(prompt.appName) is locked"), systemImage: "lock.fill")
                .font(.title2.weight(.semibold))
            Text(prompt.message).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private var pinForm: some View {
        VStack(spacing: 12) {
            Text(uiText("Nhập mã PIN", "Enter your PIN")).font(.title2.weight(.semibold))
            Text(prompt.message).font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineLimit(2)
            if prompt.pinFaces.count > 1 {
                Picker(uiText("Hồ sơ", "Profile"), selection: $faceID) {
                    ForEach(prompt.pinFaces) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 250).disabled(prompt.checkingPIN)
                .onChange(of: faceID) { _ in pin = ""; focusedRow = .pin }
            } else if let face = prompt.pinFaces.first {
                Text(face.name).lineLimit(1).foregroundStyle(.secondary)
            }
            PINCells(label: uiText("PIN 4 chữ số", "4-digit PIN"), digits: $pin, focus: $focusedRow, onReturn: submitPIN)
                .disabled(prompt.checkingPIN)
            if !prompt.pinError.isEmpty {
                Label(prompt.pinError, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear {
            focusedRow = .pin
        }
    }

    private func submitPIN() {
        guard FacePIN.accepts(pin), !prompt.checkingPIN else { return }
        let candidate = pin, id = faceID
        pin = ""
        Task { await prompt.verifyPIN(candidate, for: id) }
    }
}
