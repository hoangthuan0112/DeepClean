import SwiftUI
import AppKit
import DeepCleanCore

// Trang Ứng dụng: danh sách app đã cài, chọn app để gỡ cùng dữ liệu còn lại.

struct ApplicationsView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var catalog: ApplicationsModel
    @State private var search = ""
    @State private var showProtected = false
    @State private var sort = [KeyPathComparator(\ApplicationRow.size, order: .reverse)]

    private var rows: [ApplicationRow] {
        catalog.applications
            .filter { showProtected || $0.removable }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                        || ($0.bundleID ?? "").localizedCaseInsensitiveContains(search) }
            .map { app in
                ApplicationRow(app: app,
                               size: catalog.bundleSizes[app.id] ?? -1,
                               lastUsed: catalog.lastUsed[app.id] ?? .distantPast,
                               isRunning: catalog.running.contains(app.id))
            }
            .sorted(using: sort)
    }

    var body: some View {
        Page("Ứng dụng") {
            Button("Làm mới", systemImage: "arrow.clockwise") { catalog.refresh() }
                .disabled(catalog.loading || catalog.uninstalling)
            Button("Tìm phần sót lại…", systemImage: "sparkle.magnifyingglass") { catalog.findOrphans(coordinator: model) }
                .help("Tìm dữ liệu của những ứng dụng đã gỡ từ trước")
                .disabled(model.busy || catalog.preparing || catalog.loading || catalog.uninstalling)
            Button {
                catalog.prepare(coordinator: model)
            } label: {
                Label("Gỡ cài đặt…", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .disabled(catalog.chosen.isEmpty || model.busy || catalog.preparing)
        } content: {
            VStack(spacing: 0) {
                Table(rows, sortOrder: $sort) {
                    TableColumn("") { row in
                        Toggle("", isOn: Binding(get: { catalog.selected.contains(row.id) },
                                                 set: { on in
                                                     if on { catalog.selected.insert(row.id) }
                                                     else { catalog.selected.remove(row.id) }
                                                 }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .disabled(!row.app.removable || catalog.uninstalling)
                    }
                    .width(28)
                    TableColumn("Ứng dụng", value: \.name) { row in
                        HStack(spacing: 8) {
                            Image(nsImage: catalog.icon(for: row.app))
                                .resizable().frame(width: 18, height: 18)
                            Text(row.name)
                            if row.isRunning {
                                Text("đang chạy").font(.caption).foregroundStyle(.secondary)
                            }
                            if let reason = row.app.protectedReason {
                                Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).help(reason)
                            }
                        }
                    }
                    TableColumn("Phiên bản", value: \.version) { row in
                        Text(row.version).foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 90)
                    TableColumn("Dung lượng", value: \.size) { row in
                        Text(catalog.sizeLabel(for: row.app)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(min: 90, ideal: 110)
                    TableColumn("Dùng lần cuối", value: \.lastUsed) { row in
                        Text(row.lastUsed == .distantPast ? "—"
                             : row.lastUsed.formatted(date: .abbreviated, time: .omitted))
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 100, ideal: 120)
                }
                .overlay {
                    if catalog.loading && catalog.applications.isEmpty {
                        ProgressView("Đang đọc danh sách ứng dụng…")
                    } else if rows.isEmpty {
                        ContentUnavailableView("Không có ứng dụng nào", systemImage: "square.grid.2x2")
                    }
                }
                Divider()
                HStack {
                    Toggle("Hiện cả ứng dụng được bảo vệ", isOn: $showProtected)
                        .toggleStyle(.checkbox)
                    Spacer()
                    Text("\(catalog.selected.count) đã chọn").foregroundStyle(.secondary)
                    if !catalog.skipped.isEmpty {
                        Text("· \(catalog.skipped.count) vị trí không đọc được")
                            .foregroundStyle(.secondary)
                            .help(catalog.skipped.map(\.path).joined(separator: "\n"))
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .searchable(text: $search, placement: .toolbar, prompt: "Tìm ứng dụng")
            .onAppear { catalog.loadIfNeeded(); catalog.updateRunning() }
            .sheet(item: $catalog.plan) { plan in
                UninstallReviewView(catalog: catalog, plan: plan).environmentObject(model)
            }
            .alert("Không gỡ được ứng dụng", isPresented: Binding(get: { catalog.error != nil },
                                                                 set: { if !$0 { catalog.error = nil } })) {
                Button("OK") { catalog.error = nil }
            } message: {
                Text(catalog.error ?? "")
            }
        }
    }
}

/// Một dòng trong bảng; dung lượng chưa đo = -1 để sort xếp cuối.
struct ApplicationRow: Identifiable {
    let app: InstalledApplication
    let size: Int64
    let lastUsed: Date
    let isRunning: Bool
    var id: String { app.id }
    var name: String { app.name }
    var version: String { app.version }
}

// MARK: - Xem lại trước khi gỡ

struct UninstallReviewView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var catalog: ApplicationsModel
    @Environment(\.dismiss) private var dismiss
    let plan: UninstallPlan

    private var running: [String] { catalog.runningNames(for: plan) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(plan.applications.isEmpty ? "Phần sót lại của ứng dụng đã gỡ" : "Gỡ \(plan.applications.count) ứng dụng").font(.title3).bold()
            Text("Mọi thứ được chuyển vào Thùng rác; riêng mục cần mật khẩu quản trị sẽ bị xóa hẳn. Bỏ chọn những mục bạn muốn giữ.")
                .foregroundStyle(.secondary)

            if !running.isEmpty {
                GroupBox {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Đang chạy: \(running.joined(separator: ", ")). Sẽ bị buộc đóng khi gỡ.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            List {
                ForEach(plan.artifacts) { artifact in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(get: { catalog.selectedArtifacts.contains(artifact.id) },
                                                 set: { on in
                                                     if on { catalog.selectedArtifacts.insert(artifact.id) }
                                                     else { catalog.selectedArtifacts.remove(artifact.id) }
                                                 }))
                            .toggleStyle(.checkbox).labelsHidden()
                            .disabled(!artifact.selectable || catalog.uninstalling)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(artifact.title)
                            Text(displayPath(artifact.path)).font(.callout.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                            Text(artifact.note).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 12)
                        Text(artifact.size.map(bytes) ?? "—").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .help(artifact.path + "\n" + artifact.note)
                }
            }
            .frame(minHeight: 220)

            if catalog.uninstalling {
                ProgressView("Đang chuyển vào Thùng rác…")
            }
            if catalog.finished && !catalog.report.isEmpty {
Label(!catalog.changedAnything ? "Chưa có gì bị gỡ hay chuyển vào Thùng rác." : "Các mục đã nằm trong Thùng rác, trừ những dòng ghi “Đã xóa (quyền quản trị)” là đã xóa hẳn. Cho tới khi bạn dọn Thùng rác, dung lượng chưa được giải phóng và các app dọn dẹp khác vẫn có thể thấy ứng dụng như còn cài.", systemImage: "trash")
                    .font(.callout).foregroundStyle(.secondary)
                GroupBox("Kết quả") {
                    ScrollView {
                        Text(catalog.report.joined(separator: "\n"))
                            .font(.callout.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Thu hồi khoảng \(bytes(plan.estimatedBytes(selected: catalog.selectedArtifacts)))")
                        .foregroundStyle(.secondary).monospacedDigit()
                    if catalog.permanentCount(in: plan) > 0 {
                        Text("\(catalog.permanentCount(in: plan)) mục cấp hệ thống sẽ bị xóa hẳn, không khôi phục được")
                            .font(.callout).foregroundStyle(.red)
                    }
                }
                Spacer()
                Button("Đóng") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Chuyển vào Thùng rác") { catalog.execute(coordinator: model) }
                    .buttonStyle(.borderedProminent)
                    .disabled(catalog.uninstalling || catalog.selectedArtifacts.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
    }
}
