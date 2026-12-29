import SwiftUI

struct SubtitleLine: View {
    let text: String
    let size: Double
    var secondary = false
    var style = CaptionTreatment.box
    var lines = 4

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: size * (secondary ? 0.88 : 1), weight: .medium))
            .multilineTextAlignment(.center)
            .foregroundStyle(secondary ? Color.yellow : .white)
            .lineLimit(lines)
            .minimumScaleFactor(0.6)
            .shadow(color: .black, radius: style == .outline ? 0 : 2, x: style == .outline ? 1 : 0, y: 0)
            .shadow(color: style == .outline ? .black : .clear, radius: 0, x: -1, y: 0)
            .shadow(color: style == .outline ? .black : .clear, radius: 0, x: 0, y: -1)
            .shadow(color: style == .outline ? .black : .clear, radius: 0, x: 0, y: 1)
            .padding(.horizontal, 5)
            .background(Color.black.opacity(style == .box ? 0.62 : 0), in: RoundedRectangle(cornerRadius: 5))
    }
}

struct CaptionExample: View {
    let settings: AppPreferences

    var body: some View {
        ZStack {
            Landscape(scene: 1, width: 368, height: 184)
            let types = settings.visibility
            let options = settings.captions
            let top = options.placement == .top
            let inset = options.margin(height: 184, percent: settings.subtitlesMargin, controls: false)
            let above = options.sampleCommentsAtTop(height: 184, inset: inset)
            if settings.showDanmaku && (types.scrolling || types.top || types.bottom) {
                Text("听，海浪的声音")
                    .font(.system(size: settings.danmakuSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 2)
                    .opacity(settings.danmakuOpacity)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 18)
                    .padding(above ? .top : .bottom, 5)
                    .frame(maxWidth: .infinity, alignment: types.scrolling ? .trailing : .center)
                    .frame(maxHeight: .infinity, alignment: above ? .top : .bottom)
            }
            SubtitleLine(text: L("我们在日出前抵达了海岸。"), size: settings.subtitlesSize, style: options.style, lines: 2)
                .padding(.horizontal, 12)
                .frame(maxHeight: max(32, min(96, 184 - inset - (inset < 61 ? settings.danmakuSize * 1.4 + 9 : 0))), alignment: top ? .top : .bottom)
                .padding(top ? .top : .bottom, inset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: top ? .top : .bottom)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 184)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("字幕与弹幕预览")
        .allowsHitTesting(false)
    }
}
