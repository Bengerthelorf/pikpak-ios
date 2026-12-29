import Foundation

enum CaptionLanguage: String, CaseIterable, Sendable, Identifiable {
    case device = "Device", simplified = "Simplified", traditional = "Traditional"
    case english = "English", japanese = "Japanese", korean = "Korean"
    var id: Self { self }
    var title: String {
        switch self {
        case .device: L("设备语言")
        case .simplified: L("简体中文")
        case .traditional: L("繁体中文")
        case .english: L("英语")
        case .japanese: L("日语")
        case .korean: L("韩语")
        }
    }

    #if !arch(wasm32)
    private var aliases: Set<String> {
        switch self {
        case .device: []
        case .simplified: ["chs", "sc", "gb", "gbk", "hans", "cn", "简体", "簡體", "简中", "簡中"]
        case .traditional: ["cht", "tc", "big5", "hant", "tw", "hk", "mo", "繁体", "繁體", "繁中"]
        case .english: ["en", "eng", "english", "英语", "英語"]
        case .japanese: ["ja", "jpn", "jp", "japanese", "日语", "日語", "日本語"]
        case .korean: ["ko", "kor", "kr", "korean", "韩语", "韓語", "한국어"]
        }
    }

    static func detect(_ value: String) -> Self? {
        let labels = value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if let primary = labels.first, let language = [Self.english, .japanese, .korean].first(where: { $0.aliases.contains(primary) }) {
            return language
        }
        let tokens = Set(labels)
        if let identified = allCases.first(where: { !$0.aliases.isDisjoint(with: tokens) }) { return identified }
        return labels.first == "zh" ? .simplified : nil
    }

    func score(_ value: String, deviceTag: String = Locale.preferredLanguages.first ?? "") -> Int {
        let selected: Self? = self == .device ? Self.detect(deviceTag) : self
        guard let selected else { return 1 }
        let tokens = Set(value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if Self.detect(value) == selected && !selected.aliases.isDisjoint(with: tokens) { return 3 }
        if (selected == .simplified || selected == .traditional),
           !tokens.isDisjoint(with: ["zh", "zho", "chi", "chinese", "中文"]) { return 2 }
        return Self.detect(value) == nil ? 1 : 0
    }
    #endif
}

enum CaptionEncoding: String, Sendable, CaseIterable, Identifiable {
    case auto = "Auto", utf8 = "Utf8", utf16 = "Utf16", gb18030 = "Gb18030"
    case big5 = "Big5", sjis = "Sjis", windows1252 = "Windows1252"
    var id: Self { self }
    var title: String {
        switch self {
        case .auto: L("自动检测")
        case .utf8: "UTF-8"
        case .utf16: "UTF-16"
        case .gb18030: "GB18030"
        case .big5: "Big5"
        case .sjis: "Shift_JIS"
        case .windows1252: "Windows-1252"
        }
    }
}

enum CaptionPosition: String, Sendable, CaseIterable, Identifiable {
    case bottom = "Bottom", raised = "Raised", top = "Top"
    var id: Self { self }
    var title: String {
        switch self {
        case .bottom: L("底部")
        case .raised: L("上移")
        case .top: L("顶部")
        }
    }
}

enum CaptionTreatment: String, Sendable, CaseIterable, Identifiable {
    case original = "Original", outline = "Outline", box = "Box"
    var id: Self { self }
    var title: String {
        switch self {
        case .original: L("标准")
        case .outline: L("描边")
        case .box: L("深色背景")
        }
    }
}

struct CaptionPreferences: Sendable, Equatable {
    var language = CaptionLanguage.device
    var encoding = CaptionEncoding.auto
    var placement = CaptionPosition.bottom
    var style = CaptionTreatment.box
    var delay = 0.0
    var secondDelay = 0.0

    func margin(height: Double, percent: Double, controls: Bool) -> Double {
        let percent = placement == .raised ? 22.0 : max(0, min(80, percent))
        let inset = height * percent / 100
        let toolbar = controls ? min(placement == .top ? 86 : 146, height * 0.34) : 0
        return max(inset, toolbar, min(24, height * 0.045))
    }

    // Reserve the measured, possibly two-track caption block. Lanes stay in
    // place while cues change, so scrolling text never jumps between rows.
    func occupiedBand(height: Double, inset: Double, content: Double) -> ClosedRange<Double>? {
        guard content > 0, height > 0 else { return nil }
        let start = placement == .top ? inset : height - inset - content
        return min(height, max(0, start - 4))...max(0, min(height, start + content + 4))
    }

    func sampleCommentsAtTop(height: Double, inset: Double) -> Bool {
        let nearEdge = inset < height * 0.33
        return (placement == .top) != nearEdge
    }
}

#if !arch(wasm32)
extension CaptionPreferences: Codable {}
extension CaptionLanguage: Codable {}
extension CaptionEncoding: Codable {}
extension CaptionPosition: Codable {}
extension CaptionTreatment: Codable {}
#endif
