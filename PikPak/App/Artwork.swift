import SwiftUI

extension Color {
    init(rgb value: Int) {
        self.init(red: Double((value >> 16) & 255) / 255.0,
                  green: Double((value >> 8) & 255) / 255.0,
                  blue: Double(value & 255) / 255.0)
    }
}

struct Artwork: View {
    let file: CloudItem
    var url: URL?
    var example: Bool
    var radius: CGFloat = 12
    var width: CGFloat = 112
    var height: CGFloat = 162

    var body: some View {
        Group {
            if example, let scene = SampleSpace.scene(file) {
                Landscape(scene: scene, width: width, height: height)
            } else if let imageURL = url ?? file.thumbnail {
                #if os(iOS)
                CachedImage(url: imageURL, fallback: file.kind.symbol)
                #else
                symbol
                #endif
            } else { symbol }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))

    }

    private var symbol: some View {
        ZStack {
            Color.secondary.opacity(0.1)
            Image(systemName: file.kind.symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }
}

/// Original illustrative artwork for the on-device sample collection.
/// The real library uses matched posters or the user's cloud thumbnails.
struct Landscape: View {
    let scene: Int
    var width: CGFloat = 112
    var height: CGFloat = 162

    private var colors: [Int] {
        switch scene {
        case 0: [0x428cae, 0xcbdee0, 0xffc692, 0xffecc4, 0x93acba, 0x476e87, 0x264561, 0x0d2639]
        case 1: [0x203d71, 0x7099af, 0xf9bd91, 0xffe8cd, 0x637d94, 0x34546b, 0x21405a, 0x132343]
        case 2: [0x883d54, 0xe87851, 0xfed8a3, 0xffecc0, 0xee9152, 0xc55234, 0x823337, 0x381f34]
        case 3: [0x0a1938, 0x334577, 0xcc7b96, 0xf9d9c1, 0x74659c, 0x473864, 0x271e43, 0x100e23]
        case 4: [0x196565, 0x7eb1a3, 0xede0ae, 0xffedca, 0x85a997, 0x457d70, 0x1a5147, 0x082d2b]
        case 5: [0x28357d, 0xac77b6, 0xffb99f, 0xffdfad, 0xb983a1, 0x805781, 0x472c62, 0x241638]
        default: [0x01799a, 0x54c0ce, 0xcce5cf, 0xfff6c7, 0x68b0ad, 0x268987, 0x125761, 0x0a3549]
        }
    }

    var body: some View {
        #if os(iOS)
        GeometryReader { proxy in art(w: proxy.size.width, h: proxy.size.height) }
        #else
        if width < 90 {
            LinearGradient(colors: [Color(rgb: colors[0]), Color(rgb: colors[1]), Color(rgb: colors[5])],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: width, height: height)
                .overlay {
                    ridge([0.44,0.54,0.34,0.71,0.55,0.62,0.42], width, height).fill(Color(rgb: colors[7]))
                }
        } else {
            art(w: width, h: height)
        }
        #endif
    }

    private func art(w: CGFloat, h: CGFloat) -> some View {
            let scale = min(w, h)
            let palette = colors.map { Color(rgb: $0) }
            let sun = scale * (scene == 3 ? 0.62 : 0.27)
            let x = w * (scene % 2 == 0 ? 0.7 : 0.29)
            return ZStack(alignment: .topLeading) {
                LinearGradient(colors: [palette[0], palette[1], palette[2], palette[5]],
                               startPoint: .top, endPoint: .bottom)
                if scene == 3 || scene == 5 {
                    Path { p in
                        for i in 0..<25 {
                            let a = w * CGFloat((i * 47 + i * i * 11) % 101) / 101
                            let b = h * CGFloat((i * 83 + 13) % 103) / 189
                            let s = CGFloat(i % 4) * 0.5 + 0.55
                            p.addEllipse(in: CGRect(x: a, y: b, width: s, height: s))
                        }
                    }.fill(Color.white.opacity(0.78))
                }
                Circle().fill(palette[3].opacity(0.14))
                    .frame(width: sun * 1.36, height: sun * 1.36).position(x: x, y: h * 0.36)
                Circle().fill(LinearGradient(colors: [palette[3], scene == 3 ? palette[4] : palette[3].opacity(0.8)],
                                              startPoint: .top, endPoint: .bottom))
                    .frame(width: sun, height: sun).position(x: x, y: h * 0.36)
                if scene == 1 || scene == 6 {
                    Rectangle().fill(LinearGradient(colors: [palette[4], palette[7]], startPoint: .top, endPoint: .bottom))
                        .frame(width: w, height: h * 0.48).offset(y: h * 0.52)
                    Path { p in
                        for i in 0..<18 {
                            let y = h * (0.523 + CGFloat(i) / 42)
                            let dx = CGFloat((i * 19) % 13 - 6) * 0.011 * w
                            let length = w * CGFloat((i * 17) % 26) / 215
                            p.move(to: CGPoint(x: x + dx - length, y: y))
                            p.addLine(to: CGPoint(x: x + dx + length, y: y))
                        }
                    }.stroke(palette[3].opacity(0.55), lineWidth: max(0.65, h * 0.006))
                    ridge([0.6,0.55,0.53,0.57,0.61,0.59,0.52,0.46,0.48,0.39,0.36], w, h, base: 0.6).fill(palette[5])
                    ridge([0.94,0.96,0.98,0.96,0.9,0.91,0.8,0.79,0.71,0.66,0.53], w, h).fill(palette[6])
                    ridge([0.69,0.74,0.76,0.82,0.84,0.87,0.92,0.95,0.93,0.87,0.8], w, h).fill(palette[7])
                } else {
                    ridge([0.42,0.48,0.39,0.33,0.45,0.41,0.53,0.57,0.51,0.55,0.35,0.39], w, h).fill(palette[4])
                    ridge([0.52,0.55,0.48,0.53,0.57,0.61,0.55,0.6,0.53,0.49,0.51,0.45], w, h).fill(palette[5])
                    ridge([0.72,0.69,0.72,0.68,0.64,0.69,0.75,0.72,0.66,0.63,0.56], w, h).fill(palette[6])
                    ridge([0.62,0.68,0.72,0.8,0.84,0.86,0.81,0.82,0.78,0.71,0.69], w, h).fill(palette[7])
                    if scene == 0 || scene == 4 {
                        pines(w, h).fill(palette[7])
                    }
                }
            }
            .frame(width: w, height: h)
            .clipped()
        .allowsHitTesting(false)
    }

    private func ridge(_ heights: [CGFloat], _ w: CGFloat, _ h: CGFloat, base: CGFloat = 1) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: h * base))
            for (i, height) in heights.enumerated() {
                let position = w * CGFloat(i) / CGFloat(heights.count - 1)
                path.addLine(to: CGPoint(x: position, y: h * height))
            }
            path.addLine(to: CGPoint(x: w, y: h * base))
            path.closeSubpath()
        }
    }

    private func pines(_ width: CGFloat, _ height: CGFloat) -> Path {
        Path { path in
            for i in 0..<18 {
                let unit = CGFloat(i) / 17
                let x = width * unit
                let scale = abs(unit - 0.5) * 2.0
                let h = (0.11 + scale * 0.3) * height * (0.4 + CGFloat((i * 7) % 11) / 17)
                let y = (0.9 - 0.16 * scale) * height
                for j in 0..<2 {
                    let span = h * (0.13 + CGFloat(j) * 0.023)
                    let top = y - h + CGFloat(j) * 0.24 * h
                    path.move(to: CGPoint(x: x, y: top))
                    path.addLine(to: CGPoint(x: x - span, y: top + h * 0.6))
                    path.addLine(to: CGPoint(x: x + span, y: top + h * 0.6))
                    path.closeSubpath()
                }
            }
        }
    }
}
