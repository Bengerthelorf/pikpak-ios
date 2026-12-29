import SwiftUI

#if os(iOS)
struct PlaybackMarks: View {
    @ObservedObject var model: Workspace
    @ObservedObject var player: PlayerSession
    var body: some View {
        if let file = player.item {
            MarksEditor(model: model, fileID: file.id, workKey: player.workKey ?? file.id, position: player.position,
                        duration: player.duration, repeating: $player.repeating, cancelled: $player.skipping.cancelled) {
                player.seek($0)
            }
        }
    }
}
#endif

struct MarksEditor: View {
    @ObservedObject var model: Workspace
    let fileID: String
    let workKey: String
    let position: Double
    let duration: Double
    @Binding var repeating: Bool
    @Binding var cancelled: Bool
    var seek: (Double) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    private var markers: [Bookmark] { model.state.notes.bookmarks[fileID] ?? [] }
    private var loop: RepeatRange? { model.state.notes.loops[fileID] }
    private var rule: SkipRule { model.state.notes.skip[workKey] ?? SkipRule() }
    private var usable: Bool { (loop?.valid ?? false) && (loop?.end ?? 0) <= duration }
    private var canSkip: Bool { duration >= 60 }

    var body: some View {
        Form {
            Section("书签") {
                TextField("书签名称（可选）", text: $name)
                Button(L("添加书签") + " · " + Display.duration(position)) {
                    model.state.notes.record(fileID, title: name, at: position)
                    name = ""
                }
                ForEach(markers) { bookmark in
                    Button {
                        seek(bookmark.seconds)
                        dismiss()
                    } label: {
                        HStack {
                            Text(bookmark.name).lineLimit(1)
                            Spacer()
                            Text(Display.duration(bookmark.seconds)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    #if os(iOS)
                    .swipeActions {
                        Button("删除", role: .destructive) { remove(bookmark) }
                    }
                    #endif
                    #if !os(iOS)
                    Button("移除书签") { remove(bookmark) }.font(.footnote)
                    #endif
                }
            }
            Section("循环播放") {
                edit(.loop, value: loop)
                Toggle("重复播放所选片段", isOn: Binding(get: { repeating && usable }, set: { enabled in
                    repeating = enabled
                    if enabled, let loop, usable { seek(loop.start) }
                })).disabled(!usable)
            }
            if canSkip {
                Section("同一作品的所有剧集") {
                    edit(.intro, value: rule.opening)
                    edit(.credits, value: rule.ending)
                    if !rule.intervals.isEmpty {
                        Toggle("本集不跳过", isOn: $cancelled)
                    }
                }
            }
        }
        .navigationTitle("书签与跳过")
    }

    private func remove(_ bookmark: Bookmark) {
        var values = markers
        values.removeAll { $0.id == bookmark.id }
        model.state.notes.bookmarks[fileID] = values.isEmpty ? nil : values
    }

    private func edit(_ kind: IntervalPurpose, value: RepeatRange?) -> some View {
        NavigationLink {
            IntervalEditor(kind: kind, position: position, duration: duration, original: value, rule: rule) { change in
                if kind == .loop {
                    model.state.notes.loops[fileID] = change
                    repeating = false
                } else {
                    var update = rule
                    if kind == .intro { update.opening = change } else { update.ending = change }
                    model.state.notes.skip[workKey] = update == SkipRule() ? nil : update
                }
            }
        } label: {
            HStack {
                Text(kind.title)
                Spacer()
                if let value {
                    Text(Display.duration(value.start) + " – " + Display.duration(value.end))
                        .monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("未设置").foregroundStyle(.secondary)
                }
            }
        }.disabled(duration < 0.5)
    }
}

private enum IntervalPurpose {
    case loop, intro, credits
    var title: String {
        switch self {
        case .loop: L("A–B 区间")
        case .intro: L("跳过片头")
        case .credits: L("跳过片尾")
        }
    }
}

private struct IntervalEditor: View {
    let kind: IntervalPurpose
    let position: Double
    let duration: Double
    let original: RepeatRange?
    let rule: SkipRule
    let save: (RepeatRange?) -> Void
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var initialized = false
    @Environment(\.dismiss) private var dismiss

    private var range: RepeatRange { RepeatRange(start: start, end: end) }
    private var valid: Bool {
        guard range.valid && end <= duration else { return false }
        if kind == .loop { return true }
        var change = rule
        if kind == .intro { change.opening = range } else { change.ending = range }
        return change.valid(for: duration)
    }
    var body: some View {
        Form {
            TimeFields(start: $start, end: $end, duration: duration, current: position)
            Section {
                if !valid {
                    Text(kind == .loop ? L("结束时间应晚于开始时间。") : L("区间不得重叠，且每段必须短于总时长的一半。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button("保存") { save(range); dismiss() }.disabled(!valid)
                if original != nil {
                    Button("清除区间", role: .destructive) { save(nil); dismiss() }
                }
            }
        }
        .navigationTitle(kind.title)
        .onAppear {
            if initialized { return }
            initialized = true
            let length = min(90, duration * 0.25)
            switch kind {
            case .intro: start = 0; end = length
            case .credits: start = duration - length; end = duration
            case .loop: start = min(position, max(0, duration - 10)); end = min(duration, start + 10)
            }
            if let original { start = min(duration, original.start); end = min(duration, original.end) }
        }
    }
}

struct TimeFields: View {
    @Binding var start: Double
    @Binding var end: Double
    let duration: Double
    let current: Double
    var body: some View {
        time(L("开始时间"), $start)
        time(L("结束时间"), $end)
    }
    private func time(_ label: String, _ binding: Binding<Double>) -> some View {
        Section(label) {
            HStack {
                Text(Display.duration(binding.wrappedValue)).monospacedDigit()
                Spacer()
                Button("使用当前位置") { binding.wrappedValue = current }
            }
            Slider(value: binding, in: 0...max(1, duration), step: 0.5).accessibilityLabel(label)
            #if os(iOS)
            HStack {
                TextField(label, value: binding, format: .number.precision(.fractionLength(0...3)))
                    .keyboardType(.decimalPad)
                    .monospacedDigit()
                Text("秒").foregroundStyle(.secondary)
                Stepper(label, value: binding, in: 0...max(1, duration), step: 0.1).labelsHidden()
            }
            #endif
        }
    }
}
