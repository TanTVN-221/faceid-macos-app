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
        scan = ScanModel(library: library, onCredentialChange: { [weak owner] id in
            owner?.credentialChanged(id)
        })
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
        navigation.accessFace = nil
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

private enum SettingsPage { case apps, faces, settings }

@MainActor
private final class SettingsNavigation: ObservableObject {
    @Published var page = SettingsPage.apps
    @Published var scanning = false
    @Published var accessFace: SavedFace?
    @Published var pinFace: SavedFace?
}

private struct SettingsView: View {
    @ObservedObject var owner: GuardApp
    @ObservedObject var scan: ScanModel
    @ObservedObject var navigation: SettingsNavigation
    @State private var deleting: SavedFace?
    @State private var newlyEnrolled: SavedFace?
    @AppStorage(InterfaceLanguage.key) private var language = InterfaceLanguage.vietnamese.rawValue
    @AppStorage(InterfaceAppearance.key) private var appearance = InterfaceAppearance.system.rawValue
    private let paper = Color(nsColor: .windowBackgroundColor)

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Brave Guard", systemImage: "lock.shield.fill").font(.headline)
                    .foregroundStyle(Color.accentColor).padding(.vertical, 18)
                nav(uiText("Ứng dụng", "Applications"), "square.grid.2x2", .apps)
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
                switch navigation.page {
                case .apps: ApplicationsView(owner: owner)
                case .faces: facesPage
                case .settings: settingsPage
                }
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 700, minHeight: 470).background(paper)
        .onChange(of: appearance) { _ in InterfaceAppearance.apply() }
        .onChange(of: language) { _ in
            owner.refreshInterfaceLanguage()
            scan.message = ""
            scan.refresh()
        }
        .sheet(isPresented: $navigation.scanning, onDismiss: {
            scan.end()
            if let face = newlyEnrolled {
                newlyEnrolled = nil
                navigation.accessFace = face
            }
        }) {
            if scan.pendingProfile != nil {
                FacePINEditor(name: scan.name) { pin in
                    try scan.finishNewProfile(pin: pin)
                    newlyEnrolled = scan.selected
                }
            } else {
                VStack(spacing: 0) {
                    ScanView(model: scan)
                    Button(uiText("Đóng", "Close")) { scan.end(); navigation.scanning = false }
                        .keyboardShortcut(.cancelAction).padding(.bottom, 14)
                }.background(paper)
            }
        }
        .sheet(item: $navigation.accessFace, onDismiss: { scan.refresh() }) { face in
            ProfileAccessView(owner: owner, face: face)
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
            if page == .faces { scan.refresh() }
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
            Text(uiText("Hồ sơ mới chưa có quyền mở ứng dụng. Chọn Quyền để cấp quyền.",
                        "New profiles start with no apps. Choose Access to grant permission.")).foregroundStyle(.secondary)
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
                            let access = scan.accessStatus[face.id] ?? .unreadable
                            HStack(spacing: 8) {
                                Image(systemName: "person.crop.circle.fill").font(.title).foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(face.name).font(.headline).lineLimit(1).help(face.name)
                                    Text(access.summary(protected: owner.selected))
                                        .font(.caption).lineLimit(2)
                                        .foregroundStyle(access == .unreadable || access == .needsPIN ? Color.orange : .secondary)
                                }
                                Spacer(minLength: 0)
                                Button(uiText("Quyền", "Access")) { navigation.accessFace = face }
                                    .disabled(access == .needsPIN)
                                Button(access == .needsPIN ? uiText("Đặt PIN", "Set PIN") : uiText("Mã PIN", "PIN")) { owner.manageFaces { navigation.pinFace = face } }
                                Button(uiText("Cập nhật góc", "Update angles")) { owner.manageFaces { presentScan(face, updatingAngles: true) } }
                                    .disabled(access == .needsPIN)
                                Button(uiText("So sánh", "Compare")) { presentScan(face) }
                                Button { deleting = face } label: { Image(systemName: "trash") }
                                    .help(uiText("Xóa ", "Delete ") + face.name).accessibilityLabel(uiText("Xóa ", "Delete ") + face.name)
                            }.controlSize(.small).padding(.vertical, 12)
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
                Toggle(uiText("Quét khuôn mặt khi mở ứng dụng được bảo vệ", "Scan my face when a protected app opens"),
                       isOn: Binding(get: { owner.faceUnlockEnabled }, set: owner.setFaceUnlock))
                    .toggleStyle(.switch)
                Text(uiText("Chọn Khuôn mặt → Quyền để giới hạn ứng dụng cho từng hồ sơ. Bạn có thể chạm Touch ID ngay khi quét hoặc nhập PIN sau khi quét thất bại. Camera 2D có thể nhận nhầm người hoặc ảnh chụp.",
                            "Choose Faces → Access to limit which apps each profile can unlock. Use Touch ID while scanning or enter a PIN after a failed scan. The 2D camera may accept a photo or another person."))
                    .font(.callout).foregroundStyle(.secondary)
                if owner.faceUnlockEnabled {
                    Button(uiText("Kiểm tra quyền đọc mẫu…", "Check profile access…"), action: owner.checkFaceAccess)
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

extension ProfileAccessStatus {
    func summary(protected: Set<String>) -> String {
        switch self {
        case .all: return uiText("Tất cả ứng dụng", "All apps")
        case .needsPIN: return uiText("Cần PIN 4 số", "Needs 4-digit PIN")
        case .unreadable: return uiText("Không đọc được hồ sơ", "Profile unreadable")
        case .limited(let ids):
            if ids.isEmpty { return uiText("Chưa cấp quyền", "No apps") }
            let active = ids.intersection(protected).count
            let inactive = ids.count - active
            let count = uiText("\(active) ứng dụng", active == 1 ? "1 app" : "\(active) apps")
            return inactive == 0 ? count : count + uiText(" · \(inactive) đã tắt bảo vệ", " · \(inactive) protection off")
        }
    }
}

struct ProfileAccessDraft {
    private let saved: Set<String>?
    let appIDs: Set<String>
    var all: Bool
    var allowed: Set<String>
    var value: Set<String>? { all ? nil : allowed }
    var changed: Bool { saved != value }

    init(saved: Set<String>?, protected: Set<String>) {
        self.saved = saved
        all = saved == nil
        allowed = saved ?? protected
        // Keep previously allowed apps available for undo, even with protection off.
        appIDs = protected.union(allowed)
    }

    mutating func clear() {
        all = false
        allowed.removeAll()
    }
}

private struct ProfileAccessView: View {
    @ObservedObject var owner: GuardApp
    let face: SavedFace
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ProfileAccessDraft(saved: [], protected: [])
    @State private var apps = [AppTarget]()
    @State private var search = ""
    @State private var loaded = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(face.name, systemImage: "person.crop.circle.fill").font(.title2.bold()).lineLimit(2)
            Text(uiText("Quyền mở bằng khuôn mặt và PIN", "Face and PIN access")).font(.headline)
            Toggle(uiText("Tất cả ứng dụng hiện tại và sau này", "All current and future protected apps"), isOn: $draft.all)
                .toggleStyle(.switch).disabled(!loaded)
            if loaded {
                if draft.all {
                    Text(uiText("Hồ sơ này có thể mở mọi ứng dụng được bảo vệ, kể cả ứng dụng thêm sau này.",
                                "This profile can unlock every protected app, including apps you add later."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if apps.isEmpty {
                    Text(uiText("Chưa có ứng dụng được bảo vệ.", "No protected apps yet."))
                } else {
                    appList
                }
                HStack {
                    let status = draft.value.map(ProfileAccessStatus.limited) ?? .all
                    Text(status.summary(protected: owner.selected)).foregroundStyle(.secondary)
                    Spacer()
                    Button(uiText("Bỏ chọn tất cả", "Clear all")) {
                        draft.clear()
                        search = ""
                    }.buttonStyle(.link).disabled(draft.value == [])
                }
            }
            Spacer(minLength: 0)
            Text(uiText("Lưu sẽ khóa lại tất cả ứng dụng. Touch ID và mật khẩu Mac vẫn dùng được.",
                        "Saving locks all apps again. Touch ID and your Mac password remain available."))
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(uiText("Hủy", "Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(uiText("Lưu", "Save")) {
                    owner.saveAccess(draft.value, for: face) { ok in
                        if ok { dismiss() }
                        else { error = uiText("Không lưu được quyền.", "Could not save permissions.") }
                    }
                }.disabled(!loaded || !draft.changed).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 430).frame(minHeight: 420).background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            guard !loaded else { return }
            do {
                let saved = try owner.profileAccess(face)
                draft = ProfileAccessDraft(saved: saved, protected: owner.selected)
                apps = draft.appIDs.map(owner.target).sorted {
                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                loaded = true
            } catch { self.error = uiText("Không đọc được hồ sơ.", "Could not read profile.") }
        }
    }

    private var appList: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = apps.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
        return VStack(spacing: 8) {
            if apps.count > 5 {
                TextField(uiText("Tìm ứng dụng", "Search apps"), text: $search)
                    .textFieldStyle(.roundedBorder)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if matches.isEmpty {
                        Text(uiText("Không tìm thấy ứng dụng.", "No matching apps.")).foregroundStyle(.secondary)
                    }
                    ForEach(matches) { app in
                        Toggle(isOn: Binding(get: { draft.allowed.contains(app.id) }, set: { enabled in
                            if enabled { draft.allowed.insert(app.id) } else { draft.allowed.remove(app.id) }
                        })) {
                            HStack {
                                Text(app.name).lineLimit(1)
                                if !owner.isProtected(app.id) {
                                    Text(uiText("Đã tắt bảo vệ", "Protection off")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }.help(app.id)
                    }
                }.padding(12)
            }.frame(height: min(154, CGFloat(apps.count * 30 + 16)))
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
