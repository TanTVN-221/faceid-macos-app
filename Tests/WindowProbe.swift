// Local integration probe. Reads only the disposable Brave process and this process.
import AppKit
import CoreImage
import CoreMedia
import ScreenCaptureKit
import Vision

private enum ProbeError: Error { case missingDisplay, missingTestProcess, missingWindow, captureUnavailable }
private struct Frame {
    let phase: String
    let image: CGImage
    let offsetMS: Double
}

private final class Frames: NSObject, SCStreamOutput {
    let queue = DispatchQueue(label: "brave-guard.probe.frames")
    private let renderer = CIContext()
    private var phase = ""
    private var frames: [Frame] = []
    private var phaseStart: UInt64 = 0
    private var baselineCaptured = false
    private var overflow = false

    func setPhase(_ name: String) {
        queue.sync {
            phaseStart = mach_absolute_time()
            phase = name
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        guard outputType == .screen, !phase.isEmpty,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              attachments.first?[.status] as? Int == SCFrameStatus.complete.rawValue,
              let stamp = attachments.first?[.displayTime] as? NSNumber,
              stamp.uint64Value >= phaseStart, let pixels = buffer.imageBuffer else { return }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let offsetMS = Double(stamp.uint64Value - phaseStart) * Double(timebase.numer) / Double(timebase.denom) / 1e6
        if phase == "baseline", baselineCaptured { return }
        guard frames.count < 120 else { overflow = true; return }
        let image = CIImage(cvPixelBuffer: pixels)
        if let copy = renderer.createCGImage(image, from: image.extent,
                                              format: .BGRA8, colorSpace: CGColorSpaceCreateDeviceRGB(),
                                              deferred: false) {
            frames.append(Frame(phase: phase, image: copy, offsetMS: offsetMS))
            if phase == "baseline", offsetMS > 400 { baselineCaptured = true }
        }
    }

    func evaluate() throws -> Bool {
        let (frames, overflow) = queue.sync { (self.frames, self.overflow) }
        var counts: [String: Int] = [:]
        var markers: [String: Set<String>] = [:]
        var leaks: [Double] = []
        for frame in frames {
            counts[frame.phase, default: 0] += 1
            let found: [String] = try autoreleasepool {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                try VNImageRequestHandler(cgImage: frame.image).perform([request])
                let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined()
                return ["7394", "5826", "8462"].filter { text.contains($0) }
            }
            markers[frame.phase, default: []].formUnion(found)
            if frame.phase == "locked" && !found.isEmpty { leaks.append(frame.offsetMS) }
        }
        for phase in ["baseline", "locked"] {
            print(phase, "complete frames", counts[phase, default: 0], "readable markers", markers[phase, default: []].sorted())
        }
        print("frame limit reached:", overflow)
        if let first = leaks.first, let last = leaks.last {
            print("readable locked frames:", leaks.count, "first/last sampled offsets (ms):", Int(first), Int(last))
            return false
        }
        guard !overflow, markers["baseline"]?.count == 3, counts["locked", default: 0] > 0 else {
            throw ProbeError.captureUnavailable
        }
        return true
    }
}

@main
private enum WindowProbe {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                let passed = try await run()
                exit(passed ? 0 : 2)
            } catch {
                print("INCONCLUSIVE:", error)
                exit(3)
            }
        }
        app.run()
    }

    @MainActor static func run() async throws -> Bool {
        guard CGPreflightScreenCaptureAccess() else { throw ProbeError.captureUnavailable }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        // The disposable profile is the only directory removed by this probe.
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.brave.Browser")!
        let child = Process()
        child.executableURL = Bundle(url: appURL)!.executableURL
        child.arguments = ["--user-data-dir=" + directory.path, "--no-first-run", "--no-default-browser-check",
                           "--disable-sync", "--disable-background-networking", "--disable-component-update",
                           "--window-size=1050,650", "--window-position=50,100", fixture.absoluteString]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
        }
        let pid = child.processIdentifier
        let myPID = ProcessInfo.processInfo.processIdentifier
        // Give the probe a WindowServer surface before selecting its future curtain windows.
        let anchor = NSPanel(contentRect: NSRect(x: 1, y: 1, width: 4, height: 4),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        anchor.orderFrontRegardless()
        defer { anchor.orderOut(nil) }
        var available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        for _ in 0..<50 {
            if available.windows.contains(where: { $0.owningApplication?.processID == pid && $0.title?.contains("7394") == true }) { break }
            try await Task.sleep(nanoseconds: 200_000_000)
            available = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        }
        guard let brave = NSRunningApplication(processIdentifier: pid), brave.bundleIdentifier == "com.brave.Browser",
              let window = available.windows.first(where: { $0.owningApplication?.processID == pid && $0.title?.contains("7394") == true })
        else { throw ProbeError.missingWindow }
        guard let display = available.displays.max(by: { area($0.frame.intersection(window.frame)) < area($1.frame.intersection(window.frame)) })
        else { throw ProbeError.missingDisplay }
        let apps = available.applications.filter { $0.processID == pid || $0.processID == myPID }
        guard apps.contains(where: { $0.processID == pid }), apps.contains(where: { $0.processID == myPID }) else {
            throw ProbeError.missingTestProcess
        }
        let filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = Int(display.width)
        config.height = Int(display.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.showsCursor = false
        let output = Frames()
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        _ = brave.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        try await Task.sleep(nanoseconds: 1_000_000_000)
        output.setPhase("baseline")
        try await stream.startCapture()
        try await Task.sleep(nanoseconds: 500_000_000)
        output.setPhase("")
        let suite = "local.javis.window-probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.brave.Browser"], forKey: "protectedApplications")
        let guardApp = GuardApp(defaults: defaults, tracksProcess: { $0.processIdentifier == pid })
        guardApp.applicationDidFinishLaunching(Notification(name: .init("probe")))
        try await Task.sleep(nanoseconds: 800_000_000)
        guard brave.isHidden else { throw ProbeError.captureUnavailable }
        output.setPhase("locked")
        _ = brave.unhide()
        _ = brave.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
        try await Task.sleep(nanoseconds: 650_000_000)
        output.setPhase("")
        guard !guardApp.hasGrant(for: brave) else { throw ProbeError.captureUnavailable }
        try await stream.stopCapture()
        withExtendedLifetime(guardApp) {}
        return try output.evaluate()
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
