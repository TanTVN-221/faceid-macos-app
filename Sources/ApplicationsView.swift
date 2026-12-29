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

enum AppFilter {
    case all, protected, unlocked

    func results(in apps: [AppTarget], protected: Set<String>, unlocked: Set<String>, query: String) -> [AppTarget] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            if self != .all && !protected.contains(app.id) { return false }
            if self == .unlocked && !unlocked.contains(app.id) { return false }
            return search.isEmpty || app.name.localizedCaseInsensitiveContains(search) || app.id.localizedCaseInsensitiveContains(search)
        }.sorted {
            if protected.contains($0.id) != protected.contains($1.id) { return protected.contains($0.id) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

struct ApplicationsView: View {
    @ObservedObject var owner: GuardApp
    @State private var catalog = [AppTarget]()
    @State private var query = ""
    @State private var filter = AppFilter.all
    @State private var loading = true
    @State private var selectionNotice = ""

    private var available: [AppTarget] {
        var all = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        for id in owner.selected { all[id] = owner.target(id) }
        return Array(all.values)
    }

    private var emptyMessage: String {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return uiText("Không tìm thấy ứng dụng trong danh sách này.", "No matching apps in this list.")
        }
        switch filter {
        case .unlocked: return uiText("Không có ứng dụng nào đang mở khóa.", "No apps are currently unlocked.")
        case .protected: return uiText("Chọn Tất cả để bật bảo vệ cho ứng dụng.", "Choose All to protect an app.")
        case .all: return uiText("Chọn Thêm để tìm ứng dụng.", "Choose Add to find an app.")
        }
    }

    var body: some View {
        let unlocked = owner.selected.filter { owner.isUnlocked($0) }
        let apps = filter.results(in: available, protected: owner.selected, unlocked: unlocked, query: query)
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
                Picker(uiText("Lọc ứng dụng", "Filter apps"), selection: $filter) {
                    Text(uiText("Tất cả", "All")).tag(AppFilter.all)
                    Text(uiText("Bảo vệ · \(owner.selected.count)", "Protected · \(owner.selected.count)")).tag(AppFilter.protected)
                    Text(uiText("Đã mở khóa · \(unlocked.count)", "Unlocked · \(unlocked.count)")).tag(AppFilter.unlocked)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(uiText("Tìm ứng dụng", "Search apps"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel(uiText("Xóa tìm kiếm", "Clear search"))
                    }
                }.padding(7).background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if apps.isEmpty {
                        if loading && filter == .all { ProgressView().controlSize(.small).padding() }
                        else { Text(emptyMessage).foregroundStyle(.secondary).padding() }
                    }
                    ForEach(apps) { target in
                        ApplicationRow(owner: owner, app: target)
                        if target.id != apps.last?.id { Divider().padding(.leading, 48) }
                    }
                }.padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            let warning = !owner.hideFailures.isEmpty
            let note = warning || selectionNotice.isEmpty ? owner.statusMessage : selectionNotice
            Text(note.isEmpty ? uiText("Các thay đổi cần Touch ID hoặc mật khẩu Mac.", "Changes require Touch ID or your Mac password.") : note)
                .font(.callout).foregroundStyle(warning ? Color.orange : .secondary).lineLimit(2).help(note)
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
                } else if unlocked, owner.secondsUntilLock(app.id) != nil {
                    // Only a visible row with an active deadline needs a clock.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        if let seconds = owner.secondsUntilLock(app.id) {
                            let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
                            let text = seconds == 0 ? uiText("Đang khóa…", "Locking…") :
                                uiText("Khóa sau \(time)", "Locks in \(time)")
                            Label(text, systemImage: "timer").font(.caption).monospacedDigit()
                                .foregroundStyle(seconds <= 10 ? Color.orange : .secondary)
                        }
                    }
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
            }
            if selected && (app.url != nil || unlocked) {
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
