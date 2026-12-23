import Foundation

public enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case system, english = "en", simplifiedChinese = "zh-Hans"
    public var id: String { rawValue }
    public static let preferenceKey = "interfaceLanguage"
    public init(storedValue: String?) { self = storedValue.flatMap(Self.init(rawValue:)) ?? .system }
    public var override: String? { self == .system ? nil : rawValue }
    public var title: String {
        switch self {
        case .system: return L10n.tr("跟随系统")
        case .english: return "English"
        case .simplifiedChinese: return L10n.tr("简体中文", language: "zh-Hans")
        }
    }
}

/// Source-language keys stay readable; interpolated values never become lookup keys.
public struct LocalizedMessage: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    let key: String
    let arguments: [String]
    public init(stringLiteral value: String) { key = value; arguments = [] }
    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key; arguments = stringInterpolation.arguments
    }
    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) { arguments.reserveCapacity(interpolationCount) }
        public mutating func appendLiteral(_ literal: String) { key += literal.replacingOccurrences(of: "%", with: "%%") }
        public mutating func appendInterpolation<T>(_ value: T) {
            arguments.append(String(describing: value))
            key += "%\(arguments.count)$@"
        }
    }
}

public enum L10n {
    public static let supportedLanguages = ["en", "zh-Hans"]
    private static let lock = NSLock()
    private static var override: String?
    static let resources: Bundle = {
        // Both the app and the one-shot helper must remain relocatable after packaging.
        let name = "MacPref_MacPrefCore.bundle"
        let executableFolder = Bundle.main.executableURL?.deletingLastPathComponent()
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent(name),
            Bundle.main.bundleURL.appendingPathComponent(name),
            executableFolder?.deletingLastPathComponent().appendingPathComponent("Resources/" + name)
        ]
        for case let url? in candidates { if let bundle = Bundle(url: url) { return bundle } }
        return Bundle.module
    }()

    public static func resolve(_ preferences: [String]) -> String {
        for preference in preferences {
            let code = preference.replacingOccurrences(of: "_", with: "-").lowercased()
            if code == "en" || code.hasPrefix("en-") { return "en" }
            if code == "zh" || code.hasPrefix("zh-") { return "zh-Hans" }
        }
        return "en"
    }
    public static var language: String {
        lock.lock(); let value = override; lock.unlock()
        return value ?? resolve(UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
    }
    /// App preferences are independent of macOS AppleLanguages. Nil follows macOS.
    public static func configure(language: String?) {
        lock.lock(); override = language.map { resolve([$0]) }; lock.unlock()
    }
    public static var locale: Locale { locale(for: language) }
    static func locale(for language: String) -> Locale {
        let identifier = resolve([language]) + "-" + (Locale.current.region?.identifier ?? "US")
        var components = Locale.Components(identifier: identifier)
        components.hourCycle = .zeroToTwentyThree
        return Locale(components: components)
    }
    static func bundle(for language: String) -> Bundle {
        resources.url(forResource: resolve([language]), withExtension: "lproj").flatMap(Bundle.init(url:)) ?? resources
    }
    public static func tr(_ message: LocalizedMessage, language: String? = nil) -> String {
        let code = language.map { resolve([$0]) } ?? self.language
        let template = bundle(for: code).localizedString(forKey: message.key, value: message.key, table: "Localizable")
        guard !message.arguments.isEmpty else { return template }
        return String(format: template, locale: locale(for: code), arguments: message.arguments.map { $0 as CVarArg })
    }
    public enum Count: String, CaseIterable {
        case selected, quarantineAction, backgroundFiles, backgroundSwitches, dataSources, wifiNetworks
        case quarantineQuestion, restoreFilesDescription, undecodableEntries, entries
    }
    public static func count(_ key: Count, _ value: Int, language: String? = nil) -> String {
        let code = language.map { resolve([$0]) } ?? self.language
        let template = bundle(for: code).localizedString(forKey: "count." + key.rawValue, value: nil, table: "Localizable")
        return String(format: template, locale: locale(for: code), arguments: [value])
    }
    public static func date(_ value: Date, date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle, language: String? = nil) -> String {
        var format = Date.FormatStyle(date: date, time: time, locale: language.map { locale(for: $0) } ?? locale)
        if time != .omitted { format = format.hour(.twoDigits(amPM: .omitted)) }
        return value.formatted(format)
    }
    public static func relativeDate(_ value: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale; formatter.unitsStyle = .full
        return formatter.localizedString(for: value, relativeTo: now)
    }
}
