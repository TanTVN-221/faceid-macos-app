import AppKit
import SwiftUI
import AVFoundation

/// Uses the production camera and enrollment state machine. No profile is written.
@MainActor private final class LiveTrial: ObservableObject {
    @Published var preview: AVCaptureVideoPreviewLayer?
    @Published var message = "Đang mở camera…"
    @Published var count = 0
    @Published var progress = 0.0
    private let camera = FaceCapture(purpose: .enrollment)
    private var run = AngleEnrollment()
    private var frames = 0
    private var verifiedInput = 0
    private var closed = false

    func start() {
        camera.start(seconds: 60) { [weak self] sample in
            guard let self else { return }
            switch sample {
            case let .preview(layer): preview = layer
            case let .failed(reason): finish(reason)
            case let .frame(face, hint, restarted, pose):
                frames += 1
                if face?.enrollmentEmbedding != nil { verifiedInput += 1 }
                if restarted { run.interrupt() }
                run.observe(face, pose)
                message = face == nil ? hint : run.guide
                progress = run.progress
                if count != run.count {
                    count = run.count
                    print("Webcam: \(count)/5")
                    fflush(stdout)
                }
                if count == 5 { finish("Đã quét đủ năm góc.") }
            }
        }
    }

    func finish(_ reason: String) {
        guard !closed else { return }
        closed = true
        camera.stop()
        let passed = count == 5 && verifiedInput > 0 && run.profile?.isValid == true
        print("\(passed ? "PASS" : "INCOMPLETE") webcam: \(count)/5, \(frames) camera observations, \(verifiedInput) with embeddings. \(reason)")
        fflush(stdout)
        exit(passed ? 0 : 1)
    }
}

@main private enum WebcamEnrollmentProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let trial = LiveTrial()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 410),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Brave Guard · Kiểm thử webcam"
        window.contentView = NSHostingView(rootView: TrialView(trial: trial))
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        trial.start()
        // Includes the time spent waiting for the macOS camera permission prompt.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { trial.finish("Hết thời gian chờ.") }
        withExtendedLifetime((window, trial)) { app.run() }
    }

    private struct TrialView: View {
        @ObservedObject var trial: LiveTrial
        var body: some View {
            VStack(spacing: 12) {
                FaceScanDial(preview: trial.preview, progress: trial.progress, active: true, outcome: nil)
                Text("\(trial.count)/5 góc").font(.headline.monospacedDigit())
                Text(trial.message).multilineTextAlignment(.center)
                Text("Lượt thử này chỉ xử lý trong bộ nhớ.").foregroundStyle(.secondary)
                Button("Dừng kiểm thử") { trial.finish("Đã dừng.") }
            }.padding(20).frame(width: 420, height: 410)
        }
    }
}
