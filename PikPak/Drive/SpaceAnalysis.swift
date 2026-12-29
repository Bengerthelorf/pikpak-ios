import Foundation
import SwiftUI
#if os(iOS)
import Charts
#endif

struct SpaceAnalysis: View {
    @ObservedObject var model: Workspace
    @State private var byCount = true
    @State private var summary: DriveStatistics?

    var body: some View {
        List {
            if let quota = model.account {
                Section {
                    if let storage = quota.quota(.storage) {
                        LabeledContent("已使用", value: storage.summary)
                        if let value = storage.fraction {
                            ProgressView(value: value).accessibilityLabel("云盘容量")
                        }
                    }
                    LabeledContent("回收站", value: Display.bytes(quota.trash))
                }
            }
            #if os(iOS)
            if let progress = model.indexProgress {
                HStack { ProgressView(); Text("正在更新索引"); Spacer(); Text("\(progress)").monospacedDigit() }
            }
            #endif
            if let summary {
                usage(summary)
                activity(summary)
                Section {
                    NavigationLink("查找重复文件") { DuplicateScreen(model: model) }
                }
                Section("大文件") {
                    ForEach(summary.largest) { file in
                        Button {
                            if model.example {
                                model.sampleRequest = nil
                                model.area = .drive
                                model.path = (model.index?.path(file) ?? []).map(Place.folder) + [.detail(file)]
                            } else {
                                #if os(iOS)
                                model.native?.locate(file)
                                #endif
                            }
                        } label: {
                            FileCell(model: model, file: file, tile: false, selection: nil)
                        }.buttonStyle(.plain)
                        #if os(iOS)
                        .contextMenu {
                            if !model.example {
                                Button("下载", systemImage: "arrow.down.circle") { model.download([file]); model.presented = nil }
                                Button("移动至回收站", systemImage: "trash", role: .destructive) { model.confirmDelete([file], permanently: false) }
                            }
                        }
                        #endif
                    }
                }
            }
            #if os(iOS)
            if summary == nil && model.indexProgress == nil {
                ContentUnavailableView("暂无云盘索引", systemImage: "chart.pie")
                Button("更新索引") { model.ensureIndex() }
            }
            #endif
        }
        .navigationTitle("空间分析")
        #if os(iOS)
        .task {
            if model.index == nil { await model.syncIndex() }
        }
        .task(id: model.index?.snapshot.lastSync) {
            guard let index = model.index else { summary = nil; return }
            let result = await Task.detached { DriveStatistics(index: index) }.value
            if !Task.isCancelled { summary = result }
        }
        .refreshable { await model.syncIndex() }
        #else
        .onAppear { if let index = model.index { summary = DriveStatistics(index: index) } }
        #endif
    }

    private func usage(_ stats: DriveStatistics) -> some View {
        Section("文件分布") {
            if stats.count > 0 {
                Picker("统计方式", selection: $byCount) {
                    Text("按数量").tag(true)
                    Text("按大小").tag(false)
                }.pickerStyle(.segmented)
            }
            if stats.count > 0 && (byCount || stats.bytes > 0) {
                #if os(iOS)
                Chart(stats.usage) { entry in
                    SectorMark(angle: .value(byCount ? L("数量") : L("大小"), byCount ? Int64(entry.count) : entry.bytes), innerRadius: .ratio(0.63), angularInset: 1)
                        .foregroundStyle(by: .value(L("种类"), entry.kind.title))
                }
                .chartLegend(position: .bottom, alignment: .center).frame(height: 230)
                #else
                SummaryChart(stats: stats, byCount: byCount)
                #endif
            }
            ForEach(stats.usage) { entry in
                HStack {
                    #if arch(wasm32)
                    Circle().fill(SummaryChart.color(entry.kind)).frame(width: 10, height: 10)
                    #endif
                    Text(entry.kind.title)
                    Spacer()
                    Text("\(entry.count) · " + Display.bytes(entry.bytes)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func activity(_ stats: DriveStatistics) -> some View {
        Section {
            #if os(iOS)
            ActivityCalendar(stats: stats)
            #else
            WeekHeatmap(stats: stats)
            #endif
        } header: { Text("云盘活动") } footer: { Text("按最近 26 周的文件创建日期统计。") }
    }
}

#if os(iOS)
/// A weekly chart for quick inspection. The native date picker provides an
/// exact selection without requiring a tap on a tiny day in the matrix.
private struct ActivityCalendar: View {
    let stats: DriveStatistics
    @State private var selection: Date?

    var body: some View {
        if let first = stats.days.first, let last = stats.days.last,
           let current = stats.activityDay(on: selection) {
            chart(current: current)
            DatePicker("日期", selection: Binding(
                get: { current.date }, set: { selection = $0 }
            ), in: first.date...last.date, displayedComponents: .date)
            .accessibilityIdentifier("activity-date")
            LabeledContent("当日新增", value: current.count.formatted())
            if let count = stats.weekTotal(through: current) {
                LabeledContent("截至当日的 7 天", value: count.formatted())
            }
        }
    }

    private func chart(current: DriveStatistics.Day) -> some View {
        Chart(stats.days.indices, id: \.self) { index in
            let day = stats.days[index]
            RectangleMark(
                x: .value(L("周"), String(index / 7)),
                y: .value(L("日期"), String(index % 7)),
                width: .ratio(0.84), height: .ratio(0.84)
            )
            .cornerRadius(2)
            .foregroundStyle(color(day, current: current))
            .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted))
            .accessibilityValue(L("文件数量") + " " + day.count.formatted())
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: ["6", "5", "4", "3", "2", "1", "0"])
        .chartGesture { proxy in
            SpatialTapGesture().onEnded { tap in
                guard let cell = proxy.value(at: tap.location, as: (String, String).self),
                      let week = Int(cell.0), let row = Int(cell.1),
                      let day = stats.activityDay(week: week, row: row) else { return }
                selection = day.date
            }
        }
        .frame(height: 112)
        .padding(.vertical, 8)
    }

    private func color(_ day: DriveStatistics.Day, current: DriveStatistics.Day) -> Color {
        if day.date == current.date { return .accentColor }
        if day.count == 0 { return Color.secondary.opacity(0.12) }
        let fraction = Double(day.count) / Double(max(1, stats.maxCount))
        return Color.green.opacity(0.3 + 0.7 * sqrt(fraction))
    }
}
#endif

private struct DuplicateScreen: View {
    @ObservedObject var model: Workspace
    @State private var groups: [[CloudItem]]?
    @State private var selected = Set<String>()
    @State private var progress = 0.0
    @State private var checking = false
    @State private var failure: String?
    @State private var ask = false
    #if os(iOS)
    @State private var scan: Task<Void, Never>?
    #endif
    private var candidates: [CloudItem] { (groups ?? []).flatMap { $0 }.filter { selected.contains($0.id) } }

    var body: some View {
        List {
            Section {
                if checking {
                    ProgressView(value: progress)
                    #if os(iOS)
                    Button("取消") { scan?.cancel() }
                    #endif
                } else {
                    Button("开始检查") { find() }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            } footer: {
                Text("只列出大小和内容哈希相同的文件。缺少哈希时会逐项读取云端文件信息，每组至少保留一个文件。")
            }
            if let groups {
                if groups.isEmpty { Text("没有发现重复文件").foregroundStyle(.secondary) }
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    Section(Display.bytes(group.first?.bytes ?? 0)) {
                        ForEach(group) { file in
                            let chosen = selected.contains(file.id)
                            Button {
                                if chosen { selected.remove(file.id) } else { selected.insert(file.id) }
                            } label: {
                                HStack {
                                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(file.name)
                                        Text("/" + (model.index?.path(file).map(\.name).joined(separator: "/") ?? ""))
                                            .foregroundStyle(.secondary).font(.caption)
                                    }
                                }
                            }.disabled(!chosen && group.filter { !selected.contains($0.id) }.count < 2)
                        }
                    }
                }
            }
        }
        .navigationTitle("重复文件")
        #if os(iOS)
        .onDisappear { scan?.cancel() }
        .onChange(of: model.index?.snapshot.lastSync) { _, _ in if !checking { groups = nil; selected.removeAll() } }
        #endif
        .alert("移到回收站？", isPresented: $ask) {
            Button("取消", role: .cancel) {}
            Button("移到回收站", role: .destructive) { discard() }
        }
        .safeAreaInset(edge: .bottom) {
            if !candidates.isEmpty {
                Button(role: .destructive) {
                    let keepers = (groups ?? []).compactMap { group -> CloudItem? in
                        guard group.contains(where: { selected.contains($0.id) }) else { return nil }
                        return group.first { !selected.contains($0.id) }
                    }
                    guard !keepers.isEmpty else { failure = PikError.stale.localizedDescription; return }
                    if model.example { ask = true }
                    #if os(iOS)
                    if !model.example { model.confirmDelete(candidates, permanently: false, retaining: keepers) }
                    #endif
                } label: {
                    Label(L("移到回收站") + " · " + Display.bytes(candidates.reduce(0) { $0 + ($1.bytes ?? 0) }), systemImage: "trash")
                }.buttonStyle(.bordered).padding()
                #if os(iOS)
                .floatingPanel()
                #endif
            }
        }
    }

    private func discard() {
        guard model.example, let index = model.index, !selected.isEmpty else { return }
        let live = index.duplicates(in: "")
        guard live.allSatisfy({ group in group.contains { !selected.contains($0.id) } }),
              Set(live.flatMap { $0.map(\.id) }).isSuperset(of: selected) else {
            failure = PikError.stale.localizedDescription
            return
        }
        for file in candidates {
            model.folders[file.parent]?.removeAll { $0.id == file.id }
            model.trash.insert(file, at: 0)
        }
        model.rebuildExample()
        find()
    }

    private func find() {
        if model.example {
            groups = model.index?.duplicates(in: "") ?? []
            selected.removeAll()
            return
        }
        #if os(iOS)
        guard let services = model.native else { return }
        checking = true
        selected.removeAll()
        groups = nil
        progress = 0
        failure = nil
        scan = Task {
            defer { checking = false }
            do {
                groups = try await services.repo.scanDuplicates(in: "") { done, total in
                    Task { @MainActor in progress = Double(done) / Double(max(1, total)) }
                }
            } catch is CancellationError { }
            catch { failure = error.localizedDescription }
        }
        #endif
    }
}
#if arch(wasm32)
/// Swift Charts is not part of the Cloud viewer. Render the same breakdown
/// with SwiftUI paths and keep the exact values in accessible list rows.
private struct SummaryChart: View {
    let stats: DriveStatistics
    let byCount: Bool

    static func color(_ kind: FileKind) -> Color {
        switch kind {
        case .video: Color(rgb: 0x3478ef)
        case .image: Color(rgb: 0x32bba3)
        case .audio: Color(rgb: 0xa169d3)
        case .archive: Color(rgb: 0xf39f43)
        case .document: Color(rgb: 0x45c2e0)
        default: Color.gray
        }
    }

    private func fraction(_ item: DriveStatistics.Usage) -> Double {
        if byCount { return Double(item.count) / Double(max(stats.count, 1)) }
        return Double(item.bytes) / Double(max(stats.bytes, 1))
    }

    private func sector(_ item: DriveStatistics.Usage) -> Path {
        var preceding = 0.0
        for value in stats.usage {
            if value.id == item.id { break }
            preceding += fraction(value)
        }
        let start = preceding * 2 * Double.pi - Double.pi / 2
        let angle = fraction(item) * 2 * Double.pi
        let space = min(0.012, angle / 5)
        return Path { path in
            for n in 0...96 {
                let theta = start + space + (angle - space * 2) * Double(n) / 96
                let point = CGPoint(x: 83 + 82 * cos(theta), y: 83 + 82 * sin(theta))
                if n == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            for n in 0...96 {
                let theta = start + angle - space - (angle - space * 2) * Double(n) / 96
                path.addLine(to: CGPoint(x: 83 + 57 * cos(theta), y: 83 + 57 * sin(theta)))
            }
            path.closeSubpath()
        }
    }

    var body: some View {
        HStack {
            Spacer()
            ZStack {
                ForEach(stats.usage) { entry in
                    sector(entry).fill(Self.color(entry.kind)).allowsHitTesting(false).accessibilityHidden(true)
                }
                VStack {
                    Text(byCount ? String(stats.count) : Display.bytes(stats.bytes)).font(.title3.bold())
                    Text(byCount ? L("文件") : L("大小")).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(width: 166, height: 166)
            Spacer()
        }
        .padding(.vertical, 8)
    }
}

private struct WeekHeatmap: View {
    var stats: DriveStatistics
    @State private var previous = 0
    private func level(_ count: Int) -> Int {
        count == 0 ? 0 : min(4, 1 + (count - 1) * 4 / max(stats.maxCount, 1))
    }
    private func cells(_ value: Int) -> Path {
        Path { path in
            for (index, entry) in stats.days.enumerated() where level(entry.count) == value {
                let x = CGFloat((index / 7) * 11)
                let y = CGFloat((index % 7) * 11)
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + 9, y: y))
                path.addLine(to: CGPoint(x: x + 9, y: y + 9))
                path.addLine(to: CGPoint(x: x, y: y + 9))
                path.closeSubpath()
            }
        }
    }

    private var weekCount: Int {
        stats.days.dropLast(previous * 7).suffix(7).reduce(0) { $0 + $1.count }
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                ForEach(0..<5, id: \.self) { value in
                    cells(value).fill(value == 0 ? Color.secondary.opacity(0.12) : Color.green.opacity(0.26 + 0.18 * Double(value)))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                RoundedRectangle(cornerRadius: 3).stroke(.blue, lineWidth: 1.5)
                    .frame(width: 12, height: 79)
                    .offset(x: CGFloat(25 - previous) * 11 - 1.5, y: -2)
            }.frame(width: 284, height: 76)
            HStack {
                Button { previous += 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(previous >= 25).accessibilityLabel("上一周")
                Spacer()
                Text(previous == 0 ? "最近 7 天" : "\(previous) 周前")
                Text("\(weekCount) 项").foregroundStyle(.secondary)
                Spacer()
                Button { previous -= 1 } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(previous <= 0).accessibilityLabel("下一周")
            }.buttonStyle(.borderless)
        }
        .padding(.top, 8)
    }
}
#endif
