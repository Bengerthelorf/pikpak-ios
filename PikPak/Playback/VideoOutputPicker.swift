import SwiftUI

/// One native picker for standard and custom sizes. The free-form value
/// is edited separately, so a partially typed height never reaches Metal.
struct VideoOutputPicker: View {
    @Binding var height: Int
    var allowBypass = false
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Picker("输出分辨率", selection: $height) {
            if allowBypass { Text("跳过放大和增强").tag(VideoResolution.disabled) }
            Text("按片源").tag(VideoResolution.original)
            Text("按屏幕").tag(VideoResolution.screen)
            ForEach(VideoResolution.choices(including: height), id: \.self) { output in
                Text(String(output) + "p").tag(output)
            }
        }
        Button("自定义输出分辨率") {
            text = height > 0 ? String(height) : ""
            editing = true
        }
        .accessibilityIdentifier("custom-video-height")
        .alert("自定义输出分辨率", isPresented: $editing) {
            TextField("短边像素", text: $text)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
            Button("取消", role: .cancel) {}
            Button("应用") {
                if let target = VideoResolution.custom(text) { height = target }
            }
            .disabled(VideoResolution.custom(text) == nil)
        } message: {
            Text("输入 1 到 2160 之间的整数。画面按原始比例缩放，长边最多 4096 像素。")
        }
    }
}

struct VideoRoutes: View {
    @Binding var options: AppPreferences
    private var sizes: [Int] { (options.videoOutputs ?? [:]).keys.compactMap { Int($0) }.sorted(by: >) }

    var body: some View {
        Form {
            if sizes.isEmpty {
                Text("播放时可以在“画质”中为当前片源分辨率单独设置输出尺寸。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sizes, id: \.self) { size in
                    Section(String(size) + "p") {
                        VideoOutputPicker(height: target(size), allowBypass: true)
                        Button("使用通用设置") { options.setVideoRoute(for: size, to: nil) }
                    }
                }
            }
        }
        .navigationTitle("按片源分辨率设置")
    }

    private func target(_ size: Int) -> Binding<Int> {
        Binding(get: { options.videoRoute(for: size) ?? options.outputHeight },
                set: { options.setVideoRoute(for: size, to: $0) })
    }
}

struct CurrentVideoRoute: View {
    @Binding var options: AppPreferences
    let input: Int

    private var custom: Binding<Bool> {
        Binding(get: { options.videoRoute(for: input) != nil }, set: { active in
            options.setVideoRoute(for: input, to: active ? options.outputHeight : nil)
        })
    }

    private var target: Binding<Int> {
        Binding(get: { options.videoRoute(for: input) ?? options.outputHeight },
                set: { options.setVideoRoute(for: input, to: $0) })
    }

    var body: some View {
        Section {
            Toggle("为这档片源单独设置", isOn: custom)
                .disabled(!custom.wrappedValue && (options.videoOutputs?.count ?? 0) >= VideoResolution.limit)
            if custom.wrappedValue {
                VideoOutputPicker(height: target, allowBypass: true)
            }
        } header: {
            Text(L("当前片源") + " · \(input)p")
        } footer: {
            Text("按片源短边像素记住输出尺寸。关闭后使用通用设置。")
        }
    }
}
