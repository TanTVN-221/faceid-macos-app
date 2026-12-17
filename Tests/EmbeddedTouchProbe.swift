import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

@MainActor private final class ProbeCamera: FrameCapture {
    var receive: ((CameraSample) -> Void)?
    func start(seconds: UInt64?, receive: @escaping (CameraSample) -> Void) { self.receive = receive }
    func stop() { receive = nil }
}

private final class ProbeContext: LAContext, @unchecked Sendable {
    private(set) var requested = false
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String,
                                 reply: @escaping (Bool, Error?) -> Void) {
        requested = true
        super.evaluatePolicy(policy, localizedReason: localizedReason) { ok, error in
            if let error = error as NSError? { print("Touch ID evaluation: \(error.domain) \(error.code)") }
            reply(ok, error)
        }
    }
}

/// Desktop-only: exercise the real embedded macOS biometric UI in isolation. No Brave or webcam.
@main enum EmbeddedTouchProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task { @MainActor in
            let context = ProbeContext()
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
                  context.biometryType == .touchID else {
                print("SKIP: Touch ID unavailable"); exit(77)
            }
            let camera = ProbeCamera()
            var approved = false
            let pixels = (0..<FacePrint.side * FacePrint.side).map { UInt8($0 % 251) }
            let sample = FacePrint(pixels: pixels)!
            var profile = FaceProfile(samples: [sample, sample, sample])!
            profile.pin = FacePIN("0123")!
            let fixture = RegisteredFace(face: SavedFace(id: "probe", name: "Probe"),
                                         profile: profile)
            let prompt = FaceUnlockPrompt(registered: [fixture], defaults: .standard, capture: camera,
                                          makeAuthContext: { context }) {
                if case .authorized = $0 { approved = true }
            }
            prompt.start(unavailable: nil)
            func icon(in view: NSView) -> LAAuthenticationView? {
                if let view = view as? LAAuthenticationView { return view }
                return view.subviews.lazy.compactMap { icon(in: $0) }.first
            }
            for _ in 0..<22 where !approved {
                camera.receive?(.frame(nil, "Touch ID test"))
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let content = app.windows.first(where: { $0.delegate === prompt })?.contentView
            let native = content.flatMap { icon(in: $0) }
            let visible = native.map {
                $0.context === context && $0.window?.isKeyWindow == true && !$0.bounds.isEmpty
                    && $0.visibleRect.contains($0.bounds) && $0.convert($0.bounds, to: nil).size == $0.fittingSize
            } ?? false
            let listening = context.requested && visible && prompt.touchContext === context
                && camera.receive != nil && prompt.scanning
            if !approved && !listening {
                print("requested=\(context.requested) visible=\(visible) key=\(content?.window?.isKeyWindow == true) context=\(prompt.touchContext === context) scanning=\(prompt.scanning)")
            }
            if !approved && listening {
                camera.receive?(.failed("Camera not available"))
                try? await Task.sleep(for: .seconds(1))
                let pinIcon = content.flatMap { icon(in: $0) }
                guard approved || (prompt.enteringPIN && camera.receive == nil &&
                    prompt.touchContext === context && pinIcon === native &&
                    pinIcon?.window?.isKeyWindow == true && pinIcon?.isHiddenOrHasHiddenAncestor == false &&
                    (app.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true)
                else { print("FAIL: embedded Touch ID or PIN focus lost at handoff"); exit(1) }
            }
            prompt.cancel()
            guard approved || listening else {
                print("FAIL: macOS ended embedded authentication during the live camera session"); exit(1)
            }
            print(approved ? "PASS: physical Touch ID completed" : "PASS: embedded Touch ID remained available during camera scan and PIN entry")
            exit(0)
        }
        app.run()
    }
}
