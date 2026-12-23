import Foundation
import Testing
@testable import MacPrefCore

@Suite("Localization")
struct LocalizationTests {
    @Test func interfacePreferenceIsStableAndFallsBackSafely() {
        #expect(InterfaceLanguage(storedValue: nil) == .system)
        #expect(InterfaceLanguage(storedValue: "unsupported") == .system)
        #expect(InterfaceLanguage(storedValue: "system").override == nil)
        #expect(InterfaceLanguage(storedValue: "en").override == "en")
        #expect(InterfaceLanguage(storedValue: "zh-Hans").override == "zh-Hans")
        #expect(InterfaceLanguage.simplifiedChinese.title == "简体中文")
    }
    @Test func languageMatchingAndFallback() {
        #expect(L10n.resolve(["en-GB", "zh-Hans"]) == "en")
        #expect(L10n.resolve(["zh_Hans_US", "en"]) == "zh-Hans")
        #expect(L10n.resolve(["zh-Hant-TW"]) == "zh-Hans")
        #expect(L10n.resolve(["fr-FR", "en-US"]) == "en")
        #expect(L10n.resolve([]) == "en")
    }
    @Test func translatedTextAndInterpolatedValues() {
        #expect(L10n.tr("后台项目", language: "en") == "Background Items")
        #expect(L10n.tr("后台项目", language: "zh-Hans") == "后台项目")
        let name = "长名称 %@ %1$@ ' $()"
        #expect(L10n.tr("选择 \(name)", language: "en") == "Select " + name)
        #expect(L10n.tr("选择 \(name)", language: "zh-Hans") == "选择 " + name)
        #expect(L10n.tr("从列表移除“\("Example Wi-Fi")”？", language: "en") == "Remove “Example Wi-Fi” from the list?")
        #expect(L10n.tr("Unknown key \(name)", language: "en") == "Unknown key " + name)
        #expect(L10n.tr("100% \(name)", language: "en") == "100% " + name)
        #expect(L10n.tr("在 Finder 中显示\(name)", language: "en") == "Show " + name + " in Finder")
    }
    @Test func englishPluralRulesAndChineseCounts() {
        #expect(L10n.count(.backgroundSwitches, 0, language: "en") == "0 switches")
        #expect(L10n.count(.backgroundSwitches, 1, language: "en") == "1 switch")
        #expect(L10n.count(.backgroundSwitches, 2, language: "en") == "2 switches")
        #expect(L10n.count(.backgroundSwitches, 2, language: "zh-Hans") == "2 个开关")
        #expect(L10n.count(.entries, 1, language: "en") == "1 entry")
        #expect(L10n.count(.entries, 430, language: "en") == "430 entries")
        #expect(L10n.count(.backgroundFiles, 1, language: "zh-Hans") == "1 个后台文件")
        for language in L10n.supportedLanguages {
            for key in L10n.Count.allCases {
                for value in [0, 1, 2, 430] {
                    let text = L10n.count(key, value, language: language)
                    #expect(!text.contains("%") && !text.hasPrefix("count."))
                }
            }
        }
    }
    @Test func catalogsHaveMatchingKeysAndFormatArguments() throws {
        func catalog(_ language: String) throws -> [String: String] {
            let url = try #require(L10n.resources.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
            return try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String])
        }
        let english = try catalog("en"), chinese = try catalog("zh-Hans")
        #expect(english.count >= 480)
        #expect(Set(english.keys) == Set(chinese.keys))
        let pattern = try NSRegularExpression(pattern: #"%[0-9]+\$@"#)
        func arguments(_ text: String) -> [String] {
            pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { (text as NSString).substring(with: $0.range) }.sorted()
        }
        for (key, value) in english {
            #expect(!value.isEmpty)
            #expect(arguments(key) == arguments(value), "Format arguments differ for \(key)")
            #expect(chinese[key] == key)
        }
    }
    @Test func clockTimesUseTwentyFourHoursInEveryInterfaceLanguage() throws {
        let calendar = Calendar(identifier: .gregorian)
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 7, minute: 52)))
        let evening = try #require(calendar.date(bySettingHour: 19, minute: 52, second: 0, of: morning))
        let midnight = calendar.startOfDay(for: morning)
        for language in L10n.supportedLanguages {
            #expect(L10n.date(morning, date: .omitted, time: .shortened, language: language) == "07:52")
            #expect(L10n.date(midnight, date: .omitted, time: .shortened, language: language) == "00:00")
            let dateTime = L10n.date(evening, date: .abbreviated, time: .standard, language: language)
            #expect(dateTime.hasSuffix("19:52:00"))
            #expect(!L10n.date(evening, date: .abbreviated, time: .omitted, language: language).contains("19:52"))
        }
    }
    @Test func helperRequestsCarryTheCallingLanguage() throws {
        let request = PrivilegedRequest(action: .restore, userID: 501, recordID: UUID().uuidString.lowercased(), language: "en-US")
        let decoded = try JSONDecoder().decode(PrivilegedRequest.self, from: JSONEncoder().encode(request))
        #expect(decoded.language == "en")
        let old = Data(#"{"action":"restore","userID":501,"items":[],"recordID":"example"}"#.utf8)
        #expect(try JSONDecoder().decode(PrivilegedRequest.self, from: old).language == nil)
    }
    @Test func runtimeSourceStringsHaveCatalogEntries() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = try #require(L10n.resources.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en"))
        let catalog = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: String])
        for target in ["MacPrefApp", "MacPrefCore", "MacPrefHelper"] {
            let folder = project.appendingPathComponent("Sources/" + target)
            for source in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where source.pathExtension == "swift" {
                let scanner = SourceStrings(try String(contentsOf: source, encoding: .utf8))
                scanner.scan()
                for item in scanner.strings where item.key.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
                    #expect(item.localized, "Unlocalized text in \(source.lastPathComponent): \(item.key)")
                    #expect(catalog[item.key] != nil, "Missing translation: \(item.key)")
                }
            }
        }
    }
}

// This source audit also handles nested Swift interpolation, whose values must
// never be included in the resource key. Runtime IDs and paths remain untouched.
private final class SourceStrings {
    let text: [Character]
    var index = 0
    var strings: [(key: String, localized: Bool)] = []
    init(_ source: String) { text = Array(source) }
    func scan(untilClosingParenthesis: Bool = false) {
        var depth = 0
        while index < text.count {
            if text[index] == "\"" { literal(); continue }
            if index + 1 < text.count, text[index] == "/", text[index + 1] == "/" {
                while index < text.count && text[index] != "\n" { index += 1 }; continue
            }
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                if untilClosingParenthesis && depth == 0 { index += 1; return }
                depth -= 1
            }
            index += 1
        }
    }
    func literal() {
        let prefix = String(text[max(0, index - 32)..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
        index += 1
        var key = "", arguments = 0
        while index < text.count {
            if text[index] == "\"" { index += 1; break }
            if text[index] == "\\", index + 1 < text.count {
                let next = text[index + 1]; index += 2
                if next == "(" { arguments += 1; key += "%\(arguments)$@"; scan(untilClosingParenthesis: true) }
                else { key += ["n": "\n", "t": "\t", "r": "\r"][next] ?? String(next) }
                continue
            }
            key.append(text[index]); index += 1
        }
        strings.append((key, prefix.hasSuffix("L10n.tr(")))
    }
}
