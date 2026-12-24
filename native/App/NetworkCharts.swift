import SwiftUI
import Charts
import DeepCleanCore

// Hai biểu đồ lịch sử mạng xếp chồng, chung trục thời gian: % mất gói và ping.
// Màu do từng bản giao diện đưa vào; không dùng hai trục tung trên cùng một hình.

enum NetworkRange: Int, CaseIterable, Identifiable {
    case hour = 1, sixHours = 6, day = 24
    var id: Int { rawValue }
    var title: String { String(localized: "\(rawValue) giờ") }
}

struct NetworkHistoryCharts: View {
    let minutes: [NetworkMinute]
    let range: NetworkRange
    let tint: Color
    let secondary: Color
    @State private var hovered: Date?

    private struct Bucket: Identifiable {
        let start: Date
        let end: Date
        let loss: Double
        let ping: Double?
        var id: Date { start }
        var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }
    /// Gộp để mỗi cột đủ rộng mà nhìn. Lấy phút tệ nhất trong nhóm: trung bình sẽ giấu mất đợt giật ngắn.
    private func buckets(from start: Date, to end: Date) -> [Bucket] {
        let size = Double(max(1, range.rawValue / 2)) * 60
        let groups = Dictionary(grouping: minutes.filter { $0.time >= start && $0.time <= end }) {
            ($0.time.timeIntervalSince1970 / size).rounded(.down) * size
        }
        return groups.keys.sorted().map { key in
            let items = groups[key]!
            return Bucket(start: Date(timeIntervalSince1970: key), end: Date(timeIntervalSince1970: key + size),
                          loss: items.compactMap(\.internet.loss).max() ?? 0, ping: items.compactMap(\.internet.average).max())
        }
    }

    var body: some View {
        let end = minutes.last.map { max($0.time.addingTimeInterval(60), Date()) } ?? Date()
        let start = end.addingTimeInterval(-Double(range.rawValue) * 3600)
        let data = buckets(from: start, to: end)
        let size = Double(max(1, range.rawValue / 2)) * 60
        let picked = hovered.flatMap { date in data.min { abs($0.middle.timeIntervalSince(date)) < abs($1.middle.timeIntervalSince(date)) } }
            .flatMap { bucket in hovered.map { abs(bucket.middle.timeIntervalSince($0)) <= size ? bucket : nil } ?? nil }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mất gói ra Internet")
                Spacer()
                Text(picked.map { "\($0.start.formatted(date: .omitted, time: .shortened)) · \(lossText($0.loss)) · \($0.ping.map(milliseconds) ?? "—")" }
                     ?? String(localized: "Đường kẻ: ngưỡng báo 5%"))
                    .monospacedDigit()
            }
            .font(.callout).foregroundStyle(secondary)
            Chart {
                RuleMark(y: .value("5%", NetworkVerdict.lossLimit))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(secondary.opacity(0.6))
                ForEach(data) { bucket in
                    RectangleMark(xStart: .value("", bucket.start.addingTimeInterval(size * 0.1)),
                                  xEnd: .value("", min(bucket.end.addingTimeInterval(-size * 0.1), end)),
                                  yStart: .value("", 0), yEnd: .value("", bucket.loss))
                        .foregroundStyle(tint.opacity(picked == nil || picked?.id == bucket.id ? 1 : 0.4))
                }
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...max(10, (data.map(\.loss).max() ?? 0) * 1.1))
            .chartXAxis { AxisMarks { AxisGridLine().foregroundStyle(secondary.opacity(0.15)) } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { axisLabel($0) { "\(Int($0))%" } } }
            .chartXSelection(value: $hovered)
            .frame(height: 96)
            .accessibilityLabel("Mất gói ra Internet")

            Text("Ping ra Internet").font(.callout).foregroundStyle(secondary).padding(.top, 6)
            Chart {
                ForEach(data) { bucket in
                    if let ping = bucket.ping {
                        LineMark(x: .value("", bucket.middle), y: .value("", ping), series: .value("", segment(bucket, in: data, size: size)))
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)).foregroundStyle(tint)
                    }
                }
                if let picked {
                    RuleMark(x: .value("", picked.middle)).foregroundStyle(secondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXScale(domain: start...end)
            .chartYScale(domain: 0...max(40, (data.compactMap(\.ping).max() ?? 0) * 1.15))
            .chartXAxis { AxisMarks { AxisGridLine().foregroundStyle(secondary.opacity(0.15)); AxisValueLabel(format: .dateTime.hour().minute()) } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { axisLabel($0) { "\(Int($0)) ms" } } }
            .chartXSelection(value: $hovered)
            .frame(height: 110)
            .accessibilityLabel("Ping ra Internet")
        }
        .overlay {
            if data.isEmpty { Text("Chưa có số liệu trong khoảng này").foregroundStyle(secondary) }
        }
    }

    @AxisMarkBuilder private func axisLabel(_ value: AxisValue, _ text: @escaping (Double) -> String) -> some AxisMark {
        AxisGridLine().foregroundStyle(secondary.opacity(0.15))
        // Khung nhãn cùng bề rộng, để hai biểu đồ thẳng cột với nhau.
        AxisValueLabel { Text(value.as(Double.self).map(text) ?? "").frame(width: 48, alignment: .trailing) }
    }
    /// Đứt đường ở chỗ không đo (máy ngủ, tắt app) thay vì nối thẳng qua.
    private func segment(_ bucket: Bucket, in data: [Bucket], size: Double) -> Int {
        var number = 0
        for (previous, current) in zip(data, data.dropFirst()) {
            if current.start > bucket.start { break }
            if current.start.timeIntervalSince(previous.start) > size * 1.5 { number += 1 }
        }
        return number
    }
}
