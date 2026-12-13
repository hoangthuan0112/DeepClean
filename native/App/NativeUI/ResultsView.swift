import SwiftUI
import DeepCleanCore

// Danh sách kết quả quét: lọc, đánh dấu, xem chi tiết và tạo script dọn dẹp.

enum ResultFilter: String, CaseIterable, Identifiable {
    case all, safe, review, skipped
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return String(localized: "Tất cả")
        case .safe: return String(localized: "Có thể tạo lại")
        case .review: return String(localized: "Cần xem lại")
        case .skipped: return String(localized: "Bỏ qua")
        }
    }
}

struct ResultsView: View {
    @EnvironmentObject private var model: AppModel
    let scope: Scope?
    var focused: String? = nil

    @State private var filter: ResultFilter = .all
    @State private var search = ""
    @State private var detail: ScanItem?

    private var items: [ScanItem] {
        let all = model.latest?.items ?? []
        let inScope = scope.map { want in all.filter { $0.scope == want } } ?? all
        let filtered: [ScanItem]
        switch filter {
        case .all, .skipped: filtered = inScope
        case .safe: filtered = inScope.filter { $0.category == .safe }
        case .review: filtered = inScope.filter { $0.category == .review }
        }
        guard !search.isEmpty else { return filtered.sorted { $0.size > $1.size } }
        return filtered.filter {
            $0.title.localizedCaseInsensitiveContains(search) || $0.path.localizedCaseInsensitiveContains(search)
        }.sorted { $0.size > $1.size }
    }

    private var markedBytes: Int64 { uniqueBytes(model.selectedItems) }

    var body: some View {
        Page(scope?.title ?? String(localized: "Kết quả quét")) {
            Button("Bỏ đánh dấu", systemImage: "xmark.circle") { model.selected.removeAll() }
                .disabled(model.selected.isEmpty || model.busy)
            Button {
                model.prepare()
            } label: {
                Label("Dọn các mục đã đánh dấu…", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.selectedItems.isEmpty || model.busy)
        } content: {
            VStack(spacing: 0) {
                if filter == .skipped {
                    skippedList
                } else {
                    itemList
                }
                Divider()
                footer
            }
            .searchable(text: $search, placement: .toolbar, prompt: "Lọc theo tên hoặc đường dẫn")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Lọc", selection: $filter) {
                        ForEach(ResultFilter.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 420)
                }
            }
            .onAppear { if let focused { detail = items.first { $0.id == focused } } }
            .sheet(item: $detail) { item in ItemDetailView(item: item) }
        }
    }

    private var itemList: some View {
        List {
            ForEach(items) { item in
                ItemRow(item: item, detail: { detail = item })
            }
        }
        .listStyle(.inset)
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Không có mục nào", systemImage: "tray",
                                       description: Text("Thử đổi bộ lọc hoặc quét lại."))
            }
        }
    }

    private var skippedList: some View {
        List(model.latest?.skipped ?? []) { skipped in
            VStack(alignment: .leading, spacing: 2) {
                Text(displayPath(skipped.path)).lineLimit(1).truncationMode(.middle)
                Text(skipped.reason).font(.callout).foregroundStyle(.secondary)
            }
        }
        .listStyle(.inset)
        .overlay {
            if (model.latest?.skipped ?? []).isEmpty {
                ContentUnavailableView("Không bỏ qua vị trí nào", systemImage: "checkmark.circle")
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("\(model.selected.count) mục đã đánh dấu")
                .foregroundStyle(.secondary)
            if markedBytes > 0 {
                Text("· \(bytes(markedBytes))").monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer()
            Button("Đánh dấu mục an toàn") { model.markRegenerable() }
                .disabled(model.busy || model.regenerableIDs.isEmpty)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}

private struct ItemRow: View {
    @EnvironmentObject private var model: AppModel
    let item: ScanItem
    let detail: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { model.selected.contains(item.id) },
                                     set: { model.toggle(item, checked: $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!item.selectable || model.busy)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                    if item.permanentLoss {
                        Text("Không tạo lại được").font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.red.opacity(0.2), in: Capsule())
                    } else if item.category == .review {
                        Text("Cần xem lại").font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.orange.opacity(0.18), in: Capsule())
                    }
                    if !item.selectable {
                        Image(systemName: "lock").font(.caption).foregroundStyle(.secondary)
                            .help("Công cụ này tự dọn; Deep Clean chỉ hướng dẫn.")
                    }
                }
                Text(displayPath(item.path))
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            Text(item.sizeText).monospacedDigit().foregroundStyle(.secondary)
            Button("Chi tiết", systemImage: "info.circle", action: detail)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            Button("Hiện trong Finder", systemImage: "folder") { model.reveal(item.path) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: detail)
    }
}

private struct ItemDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: ScanItem

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.title).font(.title3).bold()
            GroupBox {
                VStack(spacing: 8) {
                    InfoRow(label: "Dung lượng", value: item.sizeText)
                    InfoRow(label: "Công cụ", value: item.tool)
                    InfoRow(label: "Phạm vi", value: item.scope.title)
                    InfoRow(label: "Cách dọn", value: item.clean.kind.title)
                    InfoRow(label: "Lần quét trước", value: item.previousSize.map(bytes) ?? "—")
                    InfoRow(label: "Sửa gần nhất",
                            value: item.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Không xác định"))
                }
                .padding(.vertical, 4)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Ảnh hưởng").font(.headline)
                Text(item.impact).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Đường dẫn").font(.headline)
                Text(item.path).font(.callout.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !item.clean.command.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Lệnh").font(.headline)
                    Text(item.clean.command).font(.callout.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Hiện trong Finder", systemImage: "folder") { model.reveal(item.path) }
                Spacer()
                Button("Đóng") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

extension CleanAction.Kind {
    var title: String {
        switch self {
        case .official: return String(localized: "Lệnh chính thức của công cụ")
        case .manual: return String(localized: "Xóa thủ công")
        case .guide: return String(localized: "Chỉ hướng dẫn")
        case .unavailable: return String(localized: "Chưa có cách dọn an toàn")
        }
    }
}
