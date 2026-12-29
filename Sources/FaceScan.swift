import AVFoundation
import Security
import SwiftUI

/// Keep only the app permissions for the list, never the biometric samples.
enum ProfileAccessStatus: Equatable {
    case all, limited(Set<String>), needsPIN, unreadable
}

@MainActor
final class ScanModel: ObservableObject {
    @Published var preview: AVCaptureVideoPreviewLayer?
    @Published var progress = 0.0
    @Published var active = false
    @Published var profile: FaceProfile?
    @Published var message = ""
    @Published var outcome: Bool?
    @Published var faces = [SavedFace]()
    @Published var selected: SavedFace?
    @Published var name = ""
    @Published var storageIssue = false
    @Published private(set) var accessStatus = [String: ProfileAccessStatus]()
    @Published private(set) var pendingProfile: FaceProfile?
    private let library: FaceLibrary
    private let onCredentialChange: (String) -> Void
    @Published private(set) var updatingAngles = false
    @Published var mode: AngleEnrollment.Mode = .circle
    @Published private(set) var ring: AngleEnrollment.Ring?
    var capturedAngles: Int { enrollment.count }
    var goal: Int { enrollment.goal }
    var canSaveEarly: Bool { selected == nil && canStart && (1..<goal).contains(capturedAngles) }
    var enrolling: Bool { selected == nil || updatingAngles }
    private let makeCapture: @MainActor (ScanPurpose) -> FrameCapture
    private var capture: FrameCapture?
    private var captureID: UUID?
    private var enrollment = AngleEnrollment()
    private var compareRun = FaceMatchRun(profiles: [])

    init(library: FaceLibrary = FaceLibrary(),
         onCredentialChange: @escaping (String) -> Void = { _ in },
         makeCapture: @escaping @MainActor (ScanPurpose) -> FrameCapture = { FaceCapture(purpose: $0) }) {
        self.onCredentialChange = onCredentialChange
        self.makeCapture = makeCapture
        self.library = library
        refresh()
    }

    func refresh() {
        do {
            let libraryState = try library.unlockProfiles()
            var status = [String: ProfileAccessStatus]()
            for entry in libraryState.profiles {
                status[entry.face.id] = entry.profile.allowedApps.map(ProfileAccessStatus.limited) ?? .all
            }
            for face in libraryState.needsPIN { status[face.id] = .needsPIN }
            for face in libraryState.unreadable { status[face.id] = .unreadable }
            accessStatus = status
            faces = (libraryState.profiles.map(\.face) + libraryState.needsPIN + libraryState.unreadable)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            storageIssue = false
        } catch {
            accessStatus = [:]
            faces = []
            storageIssue = true
            message = uiText("Không đọc được danh sách từ Keychain. ", "Could not read profiles from Keychain. ") + error.localizedDescription
        }
    }

    func prepare(_ face: SavedFace?, updatingAngles: Bool = false) {
        end()
        self.updatingAngles = updatingAngles
        selected = face
        profile = nil
        name = face?.name ?? ""
        if let face {
            do { profile = try library.read(face.id) }
            catch { message = uiText("Không đọc được mẫu. ", "Could not read the profile. ") + error.localizedDescription }
        }
    }

    var canStart: Bool {
        guard pendingProfile == nil else { return false }
        if selected != nil { return profile != nil && (!updatingAngles || profile?.pin?.isCurrent == true) }
        return !storageIssue && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func start() {
        guard !active, canStart else { return }
        if enrolling && capturedAngles == 0 {
            enrollment = AngleEnrollment(mode: mode, existingReference: updatingAngles ? profile?.enrollmentReference : nil)
        }
        active = true
        progress = enrollment.progress
        outcome = nil
        message = uiText("Đang mở camera…", "Starting camera…")
        if let profile, !enrolling { compareRun = FaceMatchRun(profiles: [profile]) }
        let capture = makeCapture(enrolling ? .enrollment : .unlock)
        self.capture = capture
        // Resume may reuse a camera. An old frame or timeout must only apply
        // to the attempt that requested it.
        let id = UUID()
        captureID = id
        capture.start(seconds: enrolling ? 60 : 10) { [weak self] sample in
            guard let self, self.captureID == id else { return }
            self.receive(sample)
        }
    }

    private func stopCapture() {
        captureID = nil
        capture?.stop()
        capture = nil
        preview = nil
        active = false
    }

    private func receive(_ sample: CameraSample) {
        guard active else { return }
        switch sample {
        case let .failed(reason):
            if enrolling, capturedAngles > 0 {
                stopCapture()
                enrollment.interrupt()
                ring = enrollment.ring
                progress = enrollment.progress
                message = reason + uiText(" Chọn Tiếp tục quét để lấy các góc còn lại.", " Choose Resume scan to capture the remaining angles.")
            } else { end(reason) }
        case let .preview(layer): preview = layer
        case let .frame(descriptor, guide, restarted, angles):
            if enrolling {
                if restarted { enrollment.interrupt() }
                enrollment.observe(descriptor, angles)
                let hint = descriptor == nil ? guide : enrollment.guide
                if message != hint { message = hint }
                if progress != enrollment.progress { progress = enrollment.progress }
                let dial = enrollment.ring
                if ring != dial { ring = dial }
                if capturedAngles == goal, let newProfile = enrollment.profile { saveEnrollment(newProfile) }
            } else {
                if restarted { _ = compareRun.observe(nil) }
                if message != guide { message = guide }
                let verdict = compareRun.observe(descriptor)
                progress = Double(compareRun.count) / Double(FaceMatchRun.requiredFrames)
                guard let matched = verdict else { return }
                end(matched ? uiText("Khuôn mặt gần với mẫu đã đăng ký.", "Your face matches the saved profile.") : uiText("Khuôn mặt khác mẫu đã đăng ký.", "Your face does not match the saved profile."), result: matched)
            }
        }
    }

    func saveAvailableAngles() {
        guard canSaveEarly, let partial = enrollment.profile else { return }
        saveEnrollment(partial)
    }

    private func saveEnrollment(_ newProfile: FaceProfile) {
        guard let selected else {
            stopCapture()
            pendingProfile = newProfile
            return
        }
        do {
            finishEnrollment(try library.update(selected.id, profile: newProfile))
        } catch {
            end(uiText("Không lưu được mẫu vào Keychain. ", "Could not save the profile to Keychain. ") + error.localizedDescription)
        }
    }

    func finishNewProfile(pin: FacePIN) throws {
        guard selected == nil, let pendingProfile else { throw CocoaError(.validationMissingMandatoryProperty) }
        selected = try library.save(pendingProfile, name: name.trimmingCharacters(in: .whitespacesAndNewlines), pin: pin)
        var saved = pendingProfile
        saved.setAccess([])
        saved.pin = pin
        finishEnrollment(saved)
    }

    private func finishEnrollment(_ saved: FaceProfile) {
        updatingAngles = false
        profile = saved
        refresh()
        end(uiText("Đã lưu \(capturedAngles) góc mặt.", "Saved \(capturedAngles) face angles."), result: true)
    }

    func end(_ text: String = "", result: Bool? = nil) {
        stopCapture()
        enrollment = AngleEnrollment()
        ring = nil
        pendingProfile = nil
        compareRun = FaceMatchRun(profiles: [])
        progress = result == nil ? 0 : 1
        outcome = result
        message = text
    }

    func setPIN(_ verifier: FacePIN, for face: SavedFace) throws {
        try library.setPIN(verifier, for: face.id)
        onCredentialChange(face.id)
        if selected == face { profile?.pin = verifier }
        refresh()
        message = uiText("Đã lưu PIN cho ", "Saved PIN for ") + face.name + "."
    }

    func erase(_ face: SavedFace) {
        do {
            try library.delete(face.id)
            onCredentialChange(face.id)
            selected = nil
            refresh()
            profile = nil
            end(uiText("Đã xóa mẫu trên máy.", "Profile deleted from this Mac."))
        } catch { end(uiText("Không xóa được mẫu. ", "Could not delete the profile. ") + error.localizedDescription) }
    }
}

struct ScanView: View {
    @ObservedObject var model: ScanModel

    private var instruction: String {
        if !model.message.isEmpty { return model.message }
        if !model.enrolling { return uiText("Sẵn sàng đối chiếu với mẫu đã lưu", "Ready to compare with the saved profile") }
        if model.mode == .circle {
            return uiText("Nhìn thẳng, rồi từ từ xoay đầu theo vòng tròn. Đưa chấm tròn tới các vạch được tô sáng.",
                          "Face forward, then slowly move your head in a circle. Guide the dot to the highlighted marks.")
        }
        return uiText("Nhìn thẳng trước, rồi quay hai bên, cúi hoặc ngẩng theo thứ tự bạn muốn.",
                      "Face forward first. Then turn to each side, look down and look up in any order.")
    }

    var body: some View {
        VStack(spacing: 13) {
            Text(model.selected?.name ?? uiText("Thêm khuôn mặt", "Add face")).font(.system(size: 25, weight: .semibold)).lineLimit(1)
            if model.selected == nil {
                TextField(uiText("Tên khuôn mặt", "Profile name"), text: $model.name).textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 270).disabled(model.active || model.capturedAngles > 0)
                    .onChange(of: model.name) { if $0.count > 64 { model.name = String($0.prefix(64)) } }
            }
            if model.enrolling {
                if !model.active && model.capturedAngles == 0 {
                    Picker(uiText("Chế độ quét", "Scan mode"), selection: $model.mode) {
                        Text(uiText("Vòng tròn · 9 góc", "Circle · 9 angles")).tag(AngleEnrollment.Mode.circle)
                        Text(uiText("Nhanh · 5 góc", "Quick · 5 angles")).tag(AngleEnrollment.Mode.five)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 270)
                } else {
                    Text(uiText("Đã thu \(model.capturedAngles)/\(model.goal) góc", "\(model.capturedAngles) of \(model.goal) angles captured"))
                        .font(.headline.monospacedDigit()).foregroundStyle(Color.accentColor)
                }
            }
            FaceScanDial(preview: model.preview, progress: model.progress, active: model.active, outcome: model.outcome, ring: model.ring)
            Text(instruction)
                .font(model.active ? .headline : .body)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(minHeight: 42)
            if !model.active && model.capturedAngles == 0 {
                Text(uiText("Ảnh chỉ được xử lý trong bộ nhớ. Mẫu khuôn mặt được lưu trong Keychain trên máy Mac này.", "Images are processed in memory. Face profiles stay in this Mac’s Keychain."))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if model.canSaveEarly {
                    Button(uiText("Lưu \(model.capturedAngles) góc", "Save \(model.capturedAngles) angles")) { model.saveAvailableAngles() }
                }
                if model.active {
                    Button(uiText("Hủy quét", "Cancel scan")) { model.end(uiText("Đã hủy quét.", "Scan cancelled.")) }
                } else {
                    Button(model.capturedAngles > 0 ? uiText("Tiếp tục quét", "Resume scan") : (model.enrolling ? uiText("Bắt đầu quét", "Start scan") : uiText("Quét để so sánh", "Scan to compare"))) { model.start() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canStart)
                }
            }.controlSize(.large)
        }
        .padding(26).frame(width: 420, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))

    }
}

private struct ScanSweep: View {
    @State private var bottom = false
    var body: some View {
        LinearGradient(colors: [.clear, .mint.opacity(0.46)], startPoint: .top, endPoint: .bottom)
            .frame(height: 22).offset(y: bottom ? 88 : -88)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) { bottom = true }
            }
    }
}


struct LiveCameraView: NSViewRepresentable {
    let preview: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = preview
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct FaceScanDial: View {
    let preview: AVCaptureVideoPreviewLayer?
    let progress: Double
    let active: Bool
    let outcome: Bool?
    var ring: AngleEnrollment.Ring? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var accent: Color { outcome == false ? .orange : .mint }

    var body: some View {
            ZStack {
                Circle().fill(Color.primary.opacity(0.06))
                if let preview = preview {
                    LiveCameraView(preview: preview).id(ObjectIdentifier(preview))
                        .frame(width: 190, height: 190).clipShape(Circle())
                } else {
                    Image(systemName: outcome.map { $0 ? "checkmark" : "arrow.counterclockwise" } ?? "person.crop.circle")
                        .font(.system(size: 60, weight: .light)).foregroundStyle(accent)
                }
                Canvas { context, size in
                    let center = CGPoint(x: size.width/2, y: size.height/2)
                    for index in 0..<64 {
                        // Seven ticks per direction with a gap between sectors.
                        let sector = AngleEnrollment.ViewAngle(rawValue: ((index + 4) / 8) % 8)!
                        if ring != nil && index % 8 == 4 { continue }
                        let angle = Double(index) * .pi / 32 - .pi/2
                        let radius = size.width/2 - 3
                        let highlighted = ring?.suggested == sector
                        let complete = ring?.captured.contains(sector) ?? (Double(index) < progress * 64)
                        let length: CGFloat = highlighted ? 10 : 7
                        var tick = Path()
                        tick.move(to: CGPoint(x: center.x + (radius-length)*cos(angle), y: center.y + (radius-length)*sin(angle)))
                        tick.addLine(to: CGPoint(x: center.x + radius*cos(angle), y: center.y + radius*sin(angle)))
                        let color = complete ? accent : (highlighted ? Color.accentColor : Color.primary.opacity(0.19))
                        context.stroke(tick, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    }
                    if let position = ring?.position {
                        let radius = size.width / 2 - 20
                        let point = CGPoint(x: center.x + radius * sin(position), y: center.y - radius * cos(position))
                        let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                        context.stroke(dot, with: .color(.black.opacity(0.35)), lineWidth: 5)
                        context.fill(dot, with: .color(.accentColor))
                        context.stroke(dot, with: .color(.white), lineWidth: 2)
                    }
                }
                if preview != nil && !reduceMotion && ring == nil {
                    ScanSweep().frame(width: 190, height: 190).clipShape(Circle()).allowsHitTesting(false)
                }
            }
            .frame(width: 216, height: 216)
            .accessibilityLabel(active ? uiText("Tiến độ quét \(Int(progress * 100)) phần trăm", "Scan \(Int(progress * 100)) percent complete") : uiText("Khung quét khuôn mặt", "Face scan frame"))
    }
}
