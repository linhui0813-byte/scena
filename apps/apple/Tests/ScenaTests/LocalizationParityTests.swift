import Foundation
import Testing

@Suite("Localization Parity Tests (en vs zh-Hans)")
struct LocalizationParityTests {
    private static func xcstringsURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ScenaTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // apple
            .appendingPathComponent("Generated/Localizable.xcstrings")
    }

    private static func extractFormatSpecifiers(from text: String) -> [String] {
        let pattern = #"%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?(?:ll|l|hh|h|z|t|q)?[@dDuUxXoOfeEgGcCsSpaA%]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: text) else { return nil }
            let token = String(text[swiftRange])
            return token == "%%" ? nil : token
        }
    }

    @Test("zh-Hans has 100% key coverage, zero empty strings, and matching format specifiers")
    func zhHansParityAndPlaceholders() throws {
        let url = Self.xcstringsURL()
        let data = try Data(contentsOf: url)
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        #expect(strings.count >= 398)

        var missingZh: [String] = []
        var emptyValues: [String] = []
        var specifierMismatches: [String] = []

        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let locs = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let enUnit = (locs["en"]?["stringUnit"] as? [String: Any])?["value"] as? String
            let zhUnit = (locs["zh-Hans"]?["stringUnit"] as? [String: Any])?["value"] as? String

            guard let en = enUnit else {
                emptyValues.append("en:\(key)")
                continue
            }
            guard let zh = zhUnit else {
                missingZh.append(key)
                continue
            }
            if en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyValues.append("en:\(key)")
            }
            if zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyValues.append("zh-Hans:\(key)")
            }
            let enSpecs = Self.extractFormatSpecifiers(from: en).sorted()
            let zhSpecs = Self.extractFormatSpecifiers(from: zh).sorted()
            if enSpecs != zhSpecs {
                specifierMismatches.append("\(key): en=\(enSpecs) zh=\(zhSpecs)")
            }
        }

        #expect(missingZh.isEmpty, "Missing zh-Hans keys: \(missingZh.prefix(10))")
        #expect(emptyValues.isEmpty, "Empty localized values: \(emptyValues.prefix(10))")
        #expect(specifierMismatches.isEmpty, "Format specifier mismatches: \(specifierMismatches.prefix(10))")
    }
}
