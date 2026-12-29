import Foundation

/// A route is keyed only by the shorter source dimension. Do not persist
/// signed stream URLs, private filenames or account-specific resource IDs.
enum VideoResolution {
    static let maximum = 2160
    static let screen = -1
    static let disabled = -2
    static let original = 0
    static let limit = 128

    static func edge(_ pixels: Double) -> Int? {
        guard pixels.isFinite, (1...8192).contains(pixels) else { return nil }
        return Int(pixels.rounded())
    }

    static func key(_ value: String) -> String? {
        guard let n = Int(value), (1...8192).contains(n), value == String(n) else { return nil }
        return value
    }

    static func custom(_ string: String) -> Int? {
        let number = string.trimmed
        guard !number.isEmpty, number.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(number), (1...maximum).contains(value) else { return nil }
        return value
    }

    static func restored(_ value: String) -> Int? {
        switch value {
        case "Window": return screen
        case "Source": return original
        case "Hd": return 1080
        case "Qhd": return 1440
        case "Uhd": return 2160
        default:
            guard let number = Int(value), (disabled...maximum).contains(number) else { return nil }
            return number
        }
    }

    static func choices(including saved: Int) -> [Int] {
        var values = MediaSource.resolutions.filter { $0 > 0 }
        if (1...maximum).contains(saved), !values.contains(saved) { values.append(saved) }
        return values.sorted(by: >)
    }
}

extension VideoFilter {
    var usesLookupTables: Bool {
        self == .natural || self == .automatic || self == .economy
    }
}

extension AppPreferences {
    func videoRoute(for input: Int) -> Int? {
        guard (1...8192).contains(input), let value = videoOutputs?[String(input)],
              (VideoResolution.disabled...VideoResolution.maximum).contains(value) else { return nil }
        return value
    }

    mutating func setVideoRoute(for input: Int, to target: Int?) {
        guard (1...8192).contains(input) else { return }
        var entries = videoOutputs ?? [:]
        let key = String(input)
        if let target {
            guard (VideoResolution.disabled...VideoResolution.maximum).contains(target),
                  entries[key] != nil || entries.count < VideoResolution.limit else { return }
            entries[key] = target
        } else { entries[key] = nil }
        videoOutputs = entries.isEmpty ? nil : entries
    }

    mutating func normalizeVideoRoutes() {
        guard let entries = videoOutputs else { return }
        videoOutputs = nil
        for key in entries.keys.sorted() where VideoResolution.key(key) != nil {
            guard let input = Int(key) else { continue }
            setVideoRoute(for: input, to: entries[key])
        }
    }

    func videoOptions(for input: Int?) -> AppPreferences {
        guard let input, let target = videoRoute(for: input) else { return self }
        var value = self
        if target == VideoResolution.disabled {
            value.outputHeight = 0
            value.filter = .off
        } else { value.outputHeight = target }
        return value
    }
}
