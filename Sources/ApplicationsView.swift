import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AutoLock {
    var title: String {
        switch self {
        case .off: return uiText("Tắt", "Off")
        case .immediately: return uiText("Ngay", "Immediately")
        case .seconds30: return uiText("30 giây", "30 seconds")
        case .minute: return uiText("1 phút", "1 minute")
        case .minutes5: return uiText("5 phút", "5 minutes")
        case .minutes15: return uiText("15 phút", "15 minutes")
        }
    }
}

struct ApplicationsView: View {
    @ObservedObject var owner: GuardApp
    @State private var catalog = [AppTarget]()
    @State private var query = ""
    @State private var loading = true
    @State private var selectionNotice = ""

    private var visible: [AppTarget] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var all = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        for id in owner.selected { all[id] = owner.target(id) }
        return all.values.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
        }.sorted {
            if owner.isProtected($0.id) != owner.isProtected($1.id) { return owner.isProtected($0.id) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(uiText("Ứng dụng", "Applications")).font(.system(size: 28, weight: .semibold))
                Spacer()
                Button(uiText("Khóa tất cả", "Lock all"), action: owner.lockNow).disabled(!owner.protectionEnabled)
                Button(action: choose) {
                    Label(uiText("Thêm…", "Add…"), systemImage: "plus")
                }.buttonStyle(.borderedProminent)
            }
            Text(uiText("Dùng nút đồng hồ để tự khóa khi chuyển sang ứng dụng khác. Nội dung có thể lóe lên trước khi cửa sổ bị ẩn.",
                        "Use the timer to lock an app when you switch away. Content may appear briefly before its windows are hidden."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(uiText("Tìm ứng dụng", "Search apps"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(uiText("Xóa tìm kiếm", "Clear search"))
                    }
                }.padding(7).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                Text(uiText("Đã chọn \(owner.selected.count)", "\(owner.selected.count) selected")).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            let apps = visible
            ScrollView {
                LazyVStack(spacing: 0) {
                    if apps.isEmpty {
                        if loading { ProgressView().controlSize(.small).padding() }
                        else { Text(uiText("Không tìm thấy ứng dụng.", "No matching apps.")).foregroundStyle(.secondary).padding() }
                    }
                    ForEach(apps) { target in
                        ApplicationRow(owner: owner, app: target)
                        if target.id != apps.last?.id { Divider().padding(.leading, 48) }
                    }
                }.padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            let note = selectionNotice.isEmpty ? owner.statusMessage : selectionNotice
            Text(note.isEmpty ? uiText("Các thay đổi cần Touch ID hoặc mật khẩu Mac.", "Changes require Touch ID or your Mac password.") : note)
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).help(note)
        }
        .task {
            let found = await Task.detached(priority: .userInitiated) { AppTarget.discover() }.value
            guard !Task.isCancelled else { return }
            catalog = found
            loading = false
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = uiText("Bảo vệ", "Protect")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, window.isVisible else { return }
            var seen = Set<String>()
            let apps = panel.urls.compactMap(AppTarget.inspect).filter { seen.insert($0.id).inserted }
            selectionNotice = panel.urls.count == apps.count ? "" :
                uiText("Đã bỏ qua ứng dụng trùng, chạy nền hoặc không hỗ trợ.", "Duplicate, background or unsupported apps were skipped.")
            if !apps.isEmpty { owner.changeProtection(apps, enabled: true) }
        }
    }
}

private struct ApplicationRow: View {
    @ObservedObject var owner: GuardApp
    let app: AppTarget

    var body: some View {
        let selected = owner.isProtected(app.id)
        let unlocked = owner.isUnlocked(app.id)
        HStack(spacing: 12) {
            if let url = app.url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 34, height: 34)
            } else {
                Image(systemName: "questionmark.app").font(.title).frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.headline).lineLimit(1)
                if owner.hideFailures.contains(app.id) {
                    Text(uiText("Không thể ẩn cửa sổ", "Could not hide windows")).foregroundStyle(.orange).font(.caption)
                } else if app.url == nil {
                    Text(uiText("Không tìm thấy · Thêm lại", "Missing · Add again")).foregroundStyle(.orange).font(.caption)
                } else if selected {
                    Label(unlocked ? uiText("Đã mở khóa", "Unlocked") : uiText("Đã khóa", "Locked"),
                          systemImage: unlocked ? "lock.open" : "lock.fill")
                        .font(.caption).foregroundStyle(unlocked ? Color.secondary : Color.accentColor)
                }
            }.help(app.url?.path ?? app.id)
            Spacer(minLength: 0)
            if selected && app.url != nil {
                let policy = owner.autoLock(for: app.id)
                let title = uiText("Tự khóa khi chuyển ứng dụng", "Auto-lock after switching apps")
                Menu {
                    Text(title)
                    ForEach(AutoLock.allCases, id: \.self) { option in
                        Button {
                            owner.setAutoLock(option, for: app.id)
                        } label: {
                            if policy == option { Label(option.title, systemImage: "checkmark") }
                            else { Text(option.title) }
                        }
                    }
                } label: {
                    Label(policy.title, systemImage: "timer")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("\(app.name) · \(title)")
                .accessibilityValue(policy.title)
                .help(uiText("Tự khóa khi chuyển ứng dụng. Quay lại trước hạn để hủy đếm giờ.",
                             "Auto-lock after switching apps. Return before the timer ends to cancel it."))
                Button(unlocked ? uiText("Khóa lại", "Lock now") : uiText("Mở…", "Open…")) {
                    if unlocked { owner.lockApplication(app.id) }
                    else { owner.openApplication(app.id) }
                }
            }
            Toggle(app.name, isOn: Binding(get: { owner.isProtected(app.id) },
                set: { owner.changeProtection([app], enabled: $0) }))
                .toggleStyle(.switch).labelsHidden().accessibilityLabel(uiText("Bảo vệ ", "Protect ") + app.name)
        }.padding(.vertical, 10)
    }
}
