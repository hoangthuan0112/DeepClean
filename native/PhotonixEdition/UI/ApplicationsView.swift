import SwiftUI
import AppKit
import DeepCleanCore
import PhotonixUI

/// Một dòng trong bảng; dung lượng chưa đo = -1 để sort xếp cuối.
private struct ApplicationRow: Identifiable {
    let app: InstalledApplication
    let size: Int64
    /// distantPast khi không rõ, để sort "cũ nhất trước" đưa app không rõ lên đầu.
    let lastUsed: Date
    let isRunning: Bool
    var id: String { app.id }
    var name: String { app.name }
    var version: String { app.version }
    var bundle: String { app.bundleID ?? app.path }
}

private enum ApplicationFilter: String, CaseIterable, Identifiable {
    case all, removable, protected
    var id: String { rawValue }
    var title: String {
        switch self { case .all: return "Tất cả"; case .removable: return "Có thể gỡ"; case .protected: return "Được bảo vệ" }
    }
}

struct ApplicationsView: View {
    @ObservedObject var catalog: ApplicationsModel
    @EnvironmentObject private var coordinator: AppModel
    @State private var query = ""
    @State private var filter: ApplicationFilter = .removable
    @State private var sort: PhxDataTableSort? = PhxDataTableSort(key: "name", direction: .ascending)

    private var rows: [ApplicationRow] {
        let rows = catalog.applications.filter { app in
            (filter != .removable || app.removable) && (filter != .protected || !app.removable)
            && (query.isEmpty || (app.name + app.path + (app.bundleID ?? "")).localizedCaseInsensitiveContains(query))
        }
        .map { app in
            ApplicationRow(app: app, size: catalog.bundleSizes[app.id] ?? -1,
                           lastUsed: catalog.lastUsed[app.id] ?? .distantPast,
                           isRunning: catalog.running.contains(URL(fileURLWithPath: app.path).standardizedFileURL.path))
        }
        let ascending = sort?.direction != .descending
        func text(_ a: String, _ b: String) -> Bool {
            let result = a.localizedStandardCompare(b)
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
        func order<T: Comparable>(_ a: T, _ b: T) -> Bool { ascending ? a < b : a > b }
        return rows.sorted { a, b in
            switch sort?.key {
            case "version": return text(a.version, b.version)
            case "lastUsed": return order(a.lastUsed, b.lastUsed)
            case "bundle": return text(a.bundle, b.bundle)
            case "size": return order(a.size, b.size)
            default: return text(a.name, b.name)
            }
        }
    }
    private var locked: Bool { coordinator.busy || catalog.preparing }
    /// Ô chọn của bảng; ứng dụng được bảo vệ vẫn chọn được để xem nhưng không bị gỡ.
    private var selection: Binding<Set<String>> {
        Binding(get: { catalog.selected }, set: { next in if !locked { catalog.selected = next } })
    }

    var body: some View {
        Page("Ứng dụng", actions: {
            PhxSearchField(text: $query, placeholder: "Tìm", size: .small).textFieldStyle(.plain).frame(width: 220)
            PhxIconButton(.folderOpenOutline, variant: .tertiary, size: .small, accessibilityLabel: "Hiện trong Finder") { revealSelected() }
                .help("Hiện ứng dụng đang chọn trong Finder")
                .disabled(catalog.selected.isEmpty)
            PhxIconButton(.refreshOutline, variant: .tertiary, size: .small, accessibilityLabel: "Làm mới") { catalog.refresh() }
                .help("Đọc lại danh sách ứng dụng")
                .disabled(catalog.loading || catalog.preparing || catalog.uninstalling)
        }, content: {
            VStack(spacing: 0) {
                HStack {
                    PhxSegmentedControl(options: ApplicationFilter.allCases.map { PhxSegmentedItem(value: $0.rawValue, label: title($0)) },
                                        value: filter.rawValue, size: .small) { filter = ApplicationFilter(rawValue: $0) ?? .removable }
                        .fixedSize()
                    Spacer()
                }
                .padding(.horizontal, 24).padding(.bottom, 12)
                Group {
                    if catalog.loading {
                        VStack(spacing: 12) {
                            PhxSpinner()
                            PhxText("Đang đọc ứng dụng đã cài…", color: .secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if rows.isEmpty {
                        if query.isEmpty {
                            PhxEmpty(.folderOpen, title: "Không có ứng dụng",
                                     description: "Không có ứng dụng nào thuộc nhóm “\(filter.title)”.")
                        } else {
                            PhxEmpty(.search, title: "Không có kết quả cho “\(query)”", description: "Kiểm tra chính tả hoặc thử từ khóa khác.")
                        }
                    } else { table }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }, bottom: {
            ActionBar(title: actionTitle, detail: status) {
                PhxButton("Chuyển vào Thùng rác…", variant: .brand, size: .small, leadingIcon: .trashOutline) {
                    catalog.prepare(coordinator: coordinator)
                }
                .shortcut(.delete) { catalog.prepare(coordinator: coordinator) }
                .help("Rà dữ liệu liên quan rồi gỡ ứng dụng đang chọn (⌘⌫)")
                .disabled(catalog.chosen.isEmpty || coordinator.busy || catalog.loading || catalog.preparing)
            }
        })
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in catalog.updateRunning() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in catalog.updateRunning() }
        .phxConfirmErrorDialog(isPresented: Binding(get: { catalog.error != nil && catalog.plan == nil },
                                                    set: { if !$0 { catalog.error = nil } }),
                               title: "Không thực hiện được", description: catalog.error,
                               actions: [PhxDialogAction("OK", variant: .primary, action: onMain { [catalog] in catalog.error = nil })])
        .task { catalog.loadIfNeeded() }
        .sheet(item: $catalog.plan) { plan in
            UninstallReviewView(catalog: catalog, plan: plan).environmentObject(coordinator)
                .interactiveDismissDisabled(catalog.uninstalling)
        }
    }

    private func title(_ option: ApplicationFilter) -> String {
        let count: Int
        switch option {
        case .all: count = catalog.applications.count
        case .removable: count = catalog.applications.filter(\.removable).count
        case .protected: count = catalog.applications.filter { !$0.removable }.count
        }
        return catalog.loading ? option.title : "\(option.title) (\(count))"
    }
    private var actionTitle: String {
        if !catalog.chosen.isEmpty { return "\(catalog.chosen.count) ứng dụng sẽ được gỡ" + chosenSize }
        if !catalog.selected.isEmpty { return "Ứng dụng đã chọn được macOS bảo vệ, không gỡ được" }
        return "Chọn ứng dụng trong danh sách để gỡ"
    }
    private var chosenSize: String {
        let sizes = catalog.chosen.compactMap { catalog.bundleSizes[$0.id] }
        return sizes.isEmpty ? "" : " · " + bytes(sizes.reduce(0, +))
    }
    private var status: String {
        if catalog.loading { return "Đang đọc ứng dụng…" }
        if catalog.preparing { return "Đang rà dữ liệu liên quan…" }
        var parts = ["\(rows.count) ứng dụng"]
        if !catalog.selected.isEmpty {
            let protected = catalog.selected.count - catalog.chosen.count
            parts.append("\(catalog.selected.count) đã chọn" + (protected > 0 ? " (\(protected) được bảo vệ)" : ""))
        }
        let measured = catalog.bundleSizes.values.reduce(0, +)
        if measured > 0 { parts.append(bytes(measured) + " bundle đã đo") }
        let done = catalog.bundleSizes.count + catalog.unmeasured.count
        if done < catalog.applications.count { parts.append("đang đo \(done)/\(catalog.applications.count)") }
        return parts.joined(separator: " · ")
    }

    private var columns: [PhxDataTableColumn<ApplicationRow>] {
        [
            PhxDataTableColumn("name", title: "Tên", minWidth: 220, sortable: true) { row in
                HStack(spacing: 8) {
                    Image(nsImage: catalog.icon(for: row.app)).resizable().interpolation(.high)
                        .frame(width: 20, height: 20).accessibilityHidden(true)
                    PhxText(row.name, truncate: true)
                    if row.isRunning {
                        StatusBadge(text: "Đang mở", tone: .success)
                            .help("Ứng dụng đang chạy — cần đóng trước khi gỡ")
                    }
                    if !row.app.removable {
                        LockIcon().help(row.app.protectedReason ?? "Được bảo vệ")
                    }
                }
                .help(displayPath(row.app.path))
            },
            PhxDataTableColumn("version", title: "Phiên bản", width: 100, sortable: true) { row in
                PhxText(row.version, color: .secondary, truncate: true).monospacedDigit()
            },
            PhxDataTableColumn("lastUsed", title: "Dùng lần cuối", width: 130, sortable: true) { row in
                PhxText(row.lastUsed == .distantPast ? "—" : row.lastUsed.formatted(.relative(presentation: .named).locale(Locale(identifier: "vi_VN"))),
                        color: .secondary, truncate: true)
                    .help(row.lastUsed == .distantPast ? "Spotlight không ghi nhận lần mở"
                                                       : row.lastUsed.formatted(date: .long, time: .shortened))
            },
            PhxDataTableColumn("bundle", title: "Bundle ID", minWidth: 180, sortable: true) { row in
                PhxText(row.app.bundleID ?? displayPath(row.app.path), color: .secondary, truncate: true)
            },
            PhxDataTableColumn("size", title: "Dung lượng", width: 110, alignment: .trailing, sortable: true) { row in
                PhxText(catalog.sizeLabel(for: row.app), color: row.size < 0 ? .secondary : .primary).monospacedDigit()
            }
        ]
    }

    private var table: some View {
        GeometryReader { geo in PhxDataTable(columns: columns, rows: rows, id: \.id, size: .small,
                     selection: selection, sort: $sort, maxHeight: max(geo.size.height - 12, 120),
                     onRowTap: { row in
                         guard !locked else { return }
                         if catalog.selected.contains(row.id) { catalog.selected.remove(row.id) } else { catalog.selected.insert(row.id) }
                     },
                     rowActions: { row in
                         AnyView(HStack(spacing: 4) {
                             PhxIconButton(.appWindowOutline, variant: .tertiary, size: .xsmall, accessibilityLabel: "Mở") {
                                 NSWorkspace.shared.open(URL(fileURLWithPath: row.app.path))
                             }
                             PhxIconButton(.folderOpenOutline, variant: .tertiary, size: .xsmall, accessibilityLabel: "Hiện trong Finder") {
                                 NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.app.path)])
                             }
                             if let id = row.app.bundleID {
                                 PhxIconButton(.copyOutline, variant: .tertiary, size: .xsmall, accessibilityLabel: "Sao chép bundle ID") { copy(id) }
                             }
                         })
                     }) }
            .padding(.horizontal, 24).padding(.bottom, 12)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private func revealSelected() {
        let urls = catalog.applications.filter { catalog.selected.contains($0.id) }.map { URL(fileURLWithPath: $0.path) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

private struct LockIcon: View {
    @Environment(\.colorTokens) private var colors
    var body: some View { PhxIconView(.lockOutline, size: 14, color: colors.foregroundNeutralSecondary) }
}

struct UninstallReviewView: View {
    @ObservedObject var catalog: ApplicationsModel
    let plan: UninstallPlan
    @EnvironmentObject private var coordinator: AppModel
    @State private var confirming = false
    @Environment(\.colorTokens) private var colors
    private var selected: Set<String> { catalog.selectedArtifacts }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                HStack(spacing: -10) {
                    ForEach(plan.applications.prefix(4)) { app in
                        Image(nsImage: catalog.icon(for: app)).resizable().frame(width: 40, height: 40)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    PhxText(catalog.finished ? "Kết quả gỡ" : "Xem trước thao tác gỡ", variant: .headlineSm)
                    PhxText(plan.applications.map(\.name).joined(separator: ", "), color: .secondary, lineClamp: 2)
                }
                Spacer()
                if catalog.uninstalling { PhxSpinner(size: .small) }
            }
            if let error = catalog.error {
                PhxAlert(error, variant: .warning)
            }
            if catalog.finished {
                PhxCodeBlock("uninstall.log", code: catalog.report.joined(separator: "\n"), language: "bash", maxHeight: 440)
                Spacer(minLength: 0)
            } else {
                PhxText("Dữ liệu khớp bundle ID được chọn sẵn. Mục chỉ khớp tên cần xem lại vì có thể chứa hồ sơ cá nhân.",
                        color: .secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        SectionCard("Sẽ chuyển vào Thùng rác") {
                            ForEach(Array(plan.artifacts.enumerated()), id: \.element.id) { index, artifact in
                                artifactRow(artifact, divider: index < plan.artifacts.count - 1)
                            }
                        }
                        if !plan.skipped.isEmpty {
                            SectionCard("Đã giữ lại") {
                                ForEach(Array(plan.skipped.enumerated()), id: \.element.id) { index, item in
                                    RowItem(displayPath(item.path), detail: item.reason, divider: index < plan.skipped.count - 1,
                                            leading: { LockIcon() })
                                }
                            }
                        }
                    }
                }
                .disabled(catalog.uninstalling)
                PhxText("Dữ liệu dùng chung, helper đặc quyền và system extension cần trình gỡ của nhà phát triển.",
                        variant: .bodySm, color: .secondary)
            }
            HStack(spacing: 8) {
                if !catalog.finished {
                    PhxText("Chuyển vào Thùng rác: " + bytes(plan.estimatedBytes(selected: selected)), color: .secondary)
                        .monospacedDigit()
                    Spacer()
                    PhxButton("Đóng app đang chạy", variant: .tertiary, size: .small, leadingIcon: .powerOutline) {
                        catalog.requestQuit()
                    }
                    .disabled(catalog.uninstalling)
                } else { Spacer() }
                PhxButton(catalog.finished ? "Xong" : "Hủy", variant: .secondary, size: .small) { catalog.plan = nil }
                    .shortcut(.escape, modifiers: []) { catalog.plan = nil }
                    .disabled(catalog.uninstalling)
                if !catalog.finished {
                    PhxButton("Chuyển vào Thùng rác…", variant: .brand, size: .small, leadingIcon: .trashOutline) { confirming = true }
                        .shortcut(.return, modifiers: []) { confirming = true }
                        .disabled(coordinator.busy)
                }
            }
        }
        .padding(24)
        .frame(width: 820, height: 640)
        .modifier(PageBackground())
        .phxConfirmWarningDialog(isPresented: $confirming, title: "Gỡ \(plan.applications.count) ứng dụng?",
                                 description: "Ứng dụng và dữ liệu liên quan đã chọn sẽ được chuyển vào Thùng rác và có thể khôi phục thủ công. Dung lượng chỉ được giải phóng sau khi bạn dọn Thùng rác.",
                                 actions: [PhxDialogAction("Hủy", variant: .secondary, action: {}),
                                           PhxDialogAction("Chuyển vào Thùng rác", variant: .primary,
                                                           action: onMain { [catalog, coordinator] in catalog.execute(coordinator: coordinator) })])
        .deepCleanTheme()
    }

    private func artifactRow(_ artifact: UninstallArtifact, divider: Bool) -> some View {
        let detail = displayPath(artifact.path) + (artifact.note.isEmpty ? "" : "\n" + artifact.note)
        return RowItem(artifact.title, detail: detail, divider: divider, leading: {
            if artifact.kind == .application {
                PhxIconView(.appsOutline, size: 18, color: colors.foregroundBrandPrimary).frame(width: 20)
            } else {
                PhxCheckbox(checked: selected.contains(artifact.id), size: .small) { on in
                    guard !catalog.uninstalling, artifact.selectable else { return }
                    if on { catalog.selectedArtifacts.insert(artifact.id) } else { catalog.selectedArtifacts.remove(artifact.id) }
                }
                .disabled(!artifact.selectable)
            }
        }, trailing: {
            PhxText(artifact.size.map(bytes) ?? "Chưa đo đầy đủ", color: .secondary).monospacedDigit()
        })
        .help(artifact.path)
    }
}
