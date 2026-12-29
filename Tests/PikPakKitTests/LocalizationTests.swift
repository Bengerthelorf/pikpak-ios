import Foundation
import Testing

struct LocalizationTests {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func resource(_ target: String, _ language: String, _ file: String) throws -> [String: String] {
        let url = root.appendingPathComponent("\(target)/\(language).lproj/\(file).strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        var result: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.dropLast().components(separatedBy: " = ")
            try #require(fields.count == 2 && line.hasSuffix(";"))
            let key = try JSONDecoder().decode(String.self, from: Data(fields[0].utf8))
            let value = try JSONDecoder().decode(String.self, from: Data(fields[1].utf8))
            #expect(result[key] == nil && !value.isEmpty)
            result[key] = value
        }
        return result
    }

    @Test func allProductsHaveMatchingLanguagesAndPlaceholders() throws {
        let targets = ["PikPak/Resources", "Widget", "ShareExtension"]
        for target in targets {
            let source = try resource(target, "zh-Hans", "Localizable")
            #expect(source.count >= (target == "PikPak/Resources" ? 800 : 5))
            for language in ["en", "zh-Hant"] {
                let localized = try resource(target, language, "Localizable")
                #expect(Set(localized.keys) == Set(source.keys))
                for (key, value) in localized {
                    #expect(value.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count)
                }
            }
        }
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let prompts = try resource(targets[0], language, "InfoPlist")
            #expect(prompts["NSFaceIDUsageDescription"] != nil)
            #expect(prompts["NSPhotoLibraryAddUsageDescription"] != nil)
        }
    }
}
