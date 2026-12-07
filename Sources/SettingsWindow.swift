import AppKit
import SwiftUI
import ServiceManagement
import AVFoundation

@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let scan: ScanModel
    private let navigation = SettingsNavigation()

    init(owner: GuardApp, library: FaceLibrary = FaceLibrary()) {
        scan = ScanModel(library: library)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 500),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Brave Guard"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.contentMinSize = NSSize(width: 700, height: 470)
        window.contentView = NSHostingView(rootView: SettingsView(owner: owner, scan: scan, navigation: navigation))
        window.delegate = self
        window.center()
    }

    func show(faces: Bool = false) {
        if faces { navigation.page = .faces }
        if !navigation.scanning { scan.refresh() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func hide() {
        navigation.pinFace = nil
        cancelScan()
        if let sheet = window.attachedSheet { window.endSheet(sheet); sheet.orderOut(nil) }
        window.orderOut(nil)
        window.contentView = nil
    }

    func cancelScan() {
        if navigation.scanning {
            scan.end()
            navigation.scanning = false
        }
    }

    func windowWillClose(_ notification: Notification) { hide() }
}

private enum SettingsPage { case faces, settings }

@MainActor
private final class SettingsNavigation: ObservableObject {
    @Published var page = SettingsPage.faces
    @Published var scanning = false
    @Published var pinFace: SavedFace?
}

private struct SettingsView: View {
    @ObservedObject var owner: GuardApp
    @ObservedObject var scan: ScanModel
    @ObservedObject var navigation: SettingsNavigation
    @State private var deleting: SavedFace?
    @AppStorage(InterfaceLanguage.key) private var language = InterfaceLanguage.vietnamese.rawValue
    @AppStorage(InterfaceAppearance.key) private var appearance = InterfaceAppearance.system.rawValue
    private let paper = Color(nsColor: .windowBackgroundColor)

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Brave Guard", systemImage: "lock.shield.fill").font(.headline)
                    .foregroundStyle(Color.accentColor).padding(.vertical, 18)
                nav(uiText("Khuôn mặt", "Faces"), "person.crop.square", .faces)
                nav(uiText("Cài đặt", "Settings"), "slider.horizontal.3", .settings)
                Spacer()
                VStack(alignment: .leading, spacing: 3) {
                    Text(uiText("Tác giả: Nhật Tân", "Author: Nhật Tân"))
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text(uiText("Phiên bản \(version)", "Version \(version)"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            .padding(16).frame(width: 170).background(Color.primary.opacity(0.04))
            Divider()
            Group {
                if navigation.page == .faces { facesPage } else { settingsPage }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 700, minHeight: 470).background(paper)
        .onChange(of: appearance) { _ in InterfaceAppearance.apply() }
        .onChange(of: language) { _ in
            owner.refreshInterfaceLanguage()
            scan.message = ""
            scan.refresh()
        }
        .sheet(isPresented: $navigation.scanning, onDismiss: { scan.end() }) {
            if scan.pendingProfile != nil {
                FacePINEditor(name: scan.name, save: scan.finishNewProfile(pin:))
            } else {
                VStack(spacing: 0) {
                    ScanView(model: scan)
                    Button(uiText("Đóng", "Close")) { scan.end(); navigation.scanning = false }
                        .keyboardShortcut(.cancelAction).padding(.bottom, 14)
                }.background(paper)
            }
        }
        .sheet(item: $navigation.pinFace) { face in
            FacePINEditor(name: face.name) { try scan.setPIN($0, for: face) }
        }
        .alert(uiText("Xóa khuôn mặt này?", "Delete this face?"), isPresented: Binding(get: { deleting != nil },
                                                         set: { if !$0 { deleting = nil } }),
               presenting: deleting) { face in
            Button(uiText("Xóa", "Delete"), role: .destructive) { deleting = nil; owner.manageFaces { scan.erase(face) } }
            Button(uiText("Giữ lại", "Keep"), role: .cancel) {}
        } message: { face in Text(uiText("Mẫu “\(face.name)” sẽ được xóa khỏi Keychain của Mac.", "“\(face.name)” will be removed from this Mac’s Keychain.")) }
    }

    private func nav(_ title: String, _ icon: String, _ page: SettingsPage) -> some View {
        Button {
            navigation.page = page
            owner.objectWillChange.send()
        } label: {
            Label(title, systemImage: icon).font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(navigation.page == page ? Color.accentColor.opacity(0.12) : .clear)
                .foregroundStyle(navigation.page == page ? Color.accentColor : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain)
    }

    private var facesPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(uiText("Khuôn mặt", "Faces")).font(.system(size: 28, weight: .semibold))
                Spacer()
                if !scan.faces.isEmpty { addFace }
            }
            Text(uiText("Đăng ký và đối chiếu mẫu 2D trên máy Mac này.", "Enroll and compare face profiles on this Mac.")).foregroundStyle(.secondary)
            Divider()
            if scan.storageIssue {
                Text(scan.message)
                Button(uiText("Đọc lại Keychain", "Reload Keychain")) { scan.refresh() }
            } else if scan.faces.isEmpty {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "viewfinder.circle").font(.system(size: 54, weight: .light)).foregroundStyle(Color.accentColor)
                    Text(uiText("Chưa có khuôn mặt", "No faces yet")).font(.title3.bold())
                    addFace
                }.frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(scan.faces) { face in
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle.fill").font(.title).foregroundStyle(Color.accentColor)
                                Text(face.name).font(.headline).lineLimit(2)
                                Spacer()
                                Button(scan.needsPIN.contains(face.id) ? uiText("Đặt PIN", "Set PIN") : uiText("Mã PIN", "PIN")) { owner.manageFaces { navigation.pinFace = face } }
                                Button(uiText("Cập nhật góc", "Update angles")) { owner.manageFaces { presentScan(face, updatingAngles: true) } }
                                    .disabled(scan.needsPIN.contains(face.id))
                                Button(uiText("So sánh", "Compare")) { presentScan(face) }
                                Button { deleting = face } label: { Image(systemName: "trash") }
                                    .help(uiText("Xóa ", "Delete ") + face.name).accessibilityLabel(uiText("Xóa ", "Delete ") + face.name)
                            }.padding(.vertical, 12)
                            Divider()
                        }
                    }
                }
            }
            if !navigation.scanning && !scan.storageIssue && !scan.message.isEmpty {
                Text(scan.message).font(.callout)
            }
            Text(uiText("Mẫu khuôn mặt được lưu trong Keychain trên máy Mac này.", "Face profiles are stored in this Mac’s Keychain."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var addFace: some View {
        Button { owner.manageFaces { presentScan(nil) } } label: { Label(uiText("Thêm khuôn mặt", "Add face"), systemImage: "plus") }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private func presentScan(_ face: SavedFace?, updatingAngles: Bool = false) {
        scan.prepare(face, updatingAngles: updatingAngles)
        navigation.scanning = true
    }

    private var settingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(uiText("Cài đặt", "Settings")).font(.system(size: 28, weight: .semibold))
                Divider()
                Picker(uiText("Ngôn ngữ", "Language"), selection: $language) {
                    Text(verbatim: "Tiếng Việt").tag(InterfaceLanguage.vietnamese.rawValue)
                    Text(verbatim: "English").tag(InterfaceLanguage.english.rawValue)
                }
                .fixedSize()
                Picker(uiText("Giao diện", "Appearance"), selection: $appearance) {
                    Text(uiText("Hệ thống", "System")).tag(InterfaceAppearance.system.rawValue)
                    Text(uiText("Sáng", "Light")).tag(InterfaceAppearance.light.rawValue)
                    Text(uiText("Tối", "Dark")).tag(InterfaceAppearance.dark.rawValue)
                }
                .pickerStyle(.segmented)
                Divider()
                Toggle(uiText("Bảo vệ cửa sổ Brave", "Protect Brave windows"), isOn: Binding(get: { owner.protectionEnabled },
                                                             set: { _ in owner.toggleProtection() }))
                    .toggleStyle(.switch)
                Text(uiText("Bản thử nghiệm có thể để lộ tiêu đề tab hoặc nội dung trước khi ẩn cửa sổ.", "In this preview, a tab title or page content may appear before the window is hidden."))
                    .font(.callout).foregroundStyle(.secondary)
                if owner.protectionEnabled {
                    Toggle(uiText("Tự quét khuôn mặt khi mở Brave", "Scan my face when Brave opens"), isOn: Binding(get: { owner.faceUnlockEnabled },
                                                                           set: owner.setFaceUnlock))
                        .toggleStyle(.switch)
                    Text(uiText("Khi mở Brave, bạn có thể nhìn vào camera hoặc chạm Touch ID ngay. Camera 2D có thể nhận nhầm người hoặc ảnh chụp. Nếu quét thất bại hoặc hết 10 giây, bạn có thể dùng PIN của hồ sơ hoặc xác thực Mac.", "Look at the camera or use Touch ID when Brave opens. The 2D camera may accept another person or a photo. If the scan fails or times out after 10 seconds, use your profile PIN or Mac authentication."))
                        .font(.callout).foregroundStyle(.secondary)
                    if owner.faceUnlockEnabled {
                        Button(uiText("Kiểm tra quyền đọc mẫu…", "Check profile access…"), action: owner.checkFaceAccess)
                    }
                    HStack {
                        Button(uiText("Mở Brave…", "Open Brave…"), action: owner.openBrave)
                        Button(uiText("Khóa Brave ngay", "Lock Brave now"), action: owner.lockNow)
                    }
                }
                Divider()
                if owner.loginStatus == .requiresApproval {
                    Text(uiText("macOS đang chờ duyệt mục đăng nhập.", "macOS is waiting for login item approval."))
                    Button(uiText("Duyệt trong Cài đặt hệ thống…", "Review in System Settings…"), action: owner.loginSettings)
                } else {
                    Toggle(uiText("Mở khi đăng nhập Mac", "Open at login"), isOn: Binding(get: { owner.loginStatus == .enabled },
                                                                  set: { _ in owner.toggleLogin() }))
                        .toggleStyle(.switch)
                }
                Divider()
                Label("Camera", systemImage: "camera").font(.headline)
                Text(cameraStatus).foregroundStyle(.secondary)
                if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                    Button(uiText("Mở cài đặt quyền camera…", "Open camera privacy settings…")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                if !owner.statusMessage.isEmpty { Text(owner.statusMessage).font(.callout) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cameraStatus: String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return uiText("Đã cho phép Brave Guard dùng camera.", "Brave Guard has camera access.")
        case .denied: return uiText("Bạn đã từ chối quyền dùng camera.", "Camera access was denied.")
        case .restricted: return uiText("Quyền camera bị giới hạn trên Mac này.", "Camera access is restricted on this Mac.")
        default: return uiText("macOS sẽ hỏi quyền dùng camera khi bạn bắt đầu quét.", "macOS will ask for camera access when you start a scan.")
        }
    }
}

struct FacePINEditor: View {
    let name: String
    let save: (FacePIN) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var focusedRow: PINRow? = .pin
    @State private var confirmation = ""
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(uiText("Đặt PIN cho ", "Set PIN for ") + name).font(.title2.bold())
            VStack(alignment: .leading, spacing: 6) {
                Text(uiText("PIN mới gồm 4 chữ số", "New 4-digit PIN")).foregroundStyle(.secondary)
                PINCells(label: uiText("PIN mới gồm 4 chữ số", "New 4-digit PIN"), digits: $pin, focus: $focusedRow) {
                    if FacePIN.accepts(pin) { focusedRow = .confirmation }
                }
                .onChange(of: pin) { value in
                    if FacePIN.accepts(value) { focusedRow = .confirmation }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(uiText("Nhập lại PIN", "Confirm PIN")).foregroundStyle(.secondary)
                PINCells(label: uiText("Nhập lại PIN", "Confirm PIN"), digits: $confirmation, focus: $focusedRow, row: .confirmation, onReturn: savePIN)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(uiText("Hủy", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(uiText("Lưu PIN", "Save PIN"), action: savePIN)
                .keyboardShortcut(.defaultAction)
                .disabled(!FacePIN.accepts(pin) || confirmation != pin)
            }
        }.padding(24).frame(width: 288)
        .onAppear { focusedRow = .pin }
    }
    private func savePIN() {
        guard FacePIN.accepts(pin), confirmation == pin else { return }
        do {
            guard let verifier = FacePIN(pin, confirming: confirmation) else { throw CocoaError(.validationMissingMandatoryProperty) }
            try save(verifier)
            dismiss()
        } catch {
            self.error = uiText("Không lưu được PIN. ", "Could not save the PIN. ") + error.localizedDescription
        }
    }

}
