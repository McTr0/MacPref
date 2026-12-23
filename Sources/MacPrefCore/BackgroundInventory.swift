import Foundation

public enum BackgroundPermission: String, CaseIterable {
    case allowed, blocked, mixed, unknown
    public var title: String {
        switch self {
        case .allowed: return L10n.tr("已允许")
        case .blocked: return L10n.tr("已禁止")
        case .mixed: return L10n.tr("登记许可不一致")
        case .unknown: return L10n.tr("未知")
        }
    }
    static func combining(_ values: [Self]) -> Self {
        let states = Set(values)
        if states.contains(.mixed) || (states.contains(.allowed) && states.contains(.blocked)) { return .mixed }
        // Missing evidence must not silently become an all-allowed result.
        if states.isEmpty || states.contains(.unknown) { return .unknown }
        return states.first ?? .unknown
    }
}

public enum BackgroundRuntime: Int {
    case running, stopped, notLoaded, notObserved, pathMismatch, unknown, noService

    static func combining(_ states: [Self]) -> Self {
        let priority: [Self] = [.running, .unknown, .pathMismatch, .stopped, .notLoaded]
        return priority.first(where: states.contains) ?? .noService
    }
}

public enum BackgroundResidue: Equatable {
    case files, registrationOnly

    public var title: String {
        switch self {
        case .files: return L10n.tr("待核对的残留文件")
        case .registrationOnly: return L10n.tr("仅剩 macOS 后台记录")
        }
    }
}

public enum BackgroundKind: Hashable {
    case app, developer, agent, daemon, helper, loginItem, activity, unknown

    public var title: String {
        switch self {
        case .app: return L10n.tr("应用")
        case .developer: return L10n.tr("开发者")
        case .agent: return L10n.tr("用户后台服务")
        case .daemon: return L10n.tr("系统后台服务")
        case .helper: return L10n.tr("辅助程序")
        case .loginItem: return L10n.tr("登录项")
        case .activity: return L10n.tr("后台任务")
        case .unknown: return L10n.tr("未知类型")
        }
    }
}

public struct Registration: Identifiable {
    public let id: String
    public let uid: Int?
    public let name: String
    public let path: String
    public let program: String
    public let status: String
    public let category: String
    public let identifier: String
    public let parentIdentifier: String
    public let embeddedItemIdentifiers: [String]
    public let bundleIdentifier: String
    public let developer: String
    public let lastUse: Date?

    public var recordUUID: String? {
        guard let separator = id.firstIndex(of: ":") else { return nil }
        let value = String(id[id.index(after: separator)...])
        return UUID(uuidString: value) == nil ? nil : value
    }

    public var displayTitle: String {
        if kind == "developer" {
            if !name.isEmpty, name != "Unknown Developer" { return name }
            if !developer.isEmpty, developer != "Unknown Developer" { return developer }
            return developerIdentifier ?? L10n.tr("未知开发者")
        }
        if !name.isEmpty { return name }
        for location in [path, program] where !location.isEmpty {
            let url = location.hasPrefix("file:") ? URL(string: location) : URL(fileURLWithPath: location)
            if let component = url?.lastPathComponent, !component.isEmpty { return component }
        }
        if !bundleIdentifier.isEmpty { return bundleIdentifier }
        return identifier.isEmpty ? L10n.tr("未命名项目") : identifier
    }

    var developerIdentifier: String? {
        guard kind == "developer", !identifier.isEmpty, identifier != "Unknown Developer" else { return nil }
        return identifier
    }

    public var disposition: Set<String> {
        guard let start = status.firstIndex(of: "["), let end = status[start...].firstIndex(of: "]") else { return [] }
        return Set(status[status.index(after: start)..<end].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    }
    public var permission: BackgroundPermission {
        let tokens = disposition
        if tokens.contains("allowed") == tokens.contains("disallowed") { return .unknown }
        return tokens.contains("allowed") ? .allowed : .blocked
    }
    public var registeredEnabled: Bool? {
        let tokens = disposition
        if tokens.contains("enabled") == tokens.contains("disabled") { return nil }
        return tokens.contains("enabled")
    }
    public var kind: String {
        category.components(separatedBy: " (").first?.lowercased().replacingOccurrences(of: "managed ", with: "").replacingOccurrences(of: "curated ", with: "") ?? ""
    }
    public var isContainer: Bool { kind == "app" || kind == "developer" }
    public var isBackground: Bool { ["agent", "daemon", "legacy agent", "legacy daemon", "login item", "background tasks", "background app refresh"].contains(kind) }
    var serviceKind: BackgroundKind {
        switch kind {
        case "agent", "legacy agent": return .agent
        case "daemon", "legacy daemon": return .daemon
        case "login item": return .loginItem
        case "background tasks", "background app refresh": return .activity
        case "app": return .app
        case "developer": return .developer
        default: return .unknown
        }
    }
    public var backgroundPermission: BackgroundPermission? {
        switch serviceKind {
        case .developer:
            // The developer row's switch follows its enabled flag. Its allowed
            // flag can still be set with that switch off.
            return registeredEnabled.map { $0 ? .allowed : .blocked } ?? BackgroundPermission.unknown
        case .app, .agent, .daemon, .activity: return permission
        case .helper, .loginItem, .unknown: return nil
        }
    }
    public var serviceLabel: String? {
        guard ["agent", "daemon", "legacy agent", "legacy daemon"].contains(kind),
              let dot = identifier.firstIndex(of: "."), Int(identifier[..<dot]) != nil else { return nil }
        return String(identifier[identifier.index(after: dot)...])
    }
    public var categoryTitle: String {
        switch kind {
        case "app": return L10n.tr("应用")
        case "developer": return L10n.tr("开发者")
        case "agent", "legacy agent": return BackgroundKind.agent.title
        case "daemon", "legacy daemon": return BackgroundKind.daemon.title
        case "login item": return L10n.tr("登录项")
        case "background tasks": return L10n.tr("后台任务")
        case "background app refresh": return L10n.tr("后台刷新")
        default: return category
        }
    }
    public var searchableText: [String] { [displayTitle, name, identifier, bundleIdentifier, path, program, developer, categoryTitle, recordUUID ?? ""] }
}

public struct BackgroundSystemSnapshot {
    public let registrations: [Registration]
    public let userJobs: [String: Bool]
    public let systemJobs: [String: Bool]
    public let capturedAt: Date

    public init(registrations: [Registration], userJobs: [String: Bool], systemJobs: [String: Bool] = [:], capturedAt: Date) {
        self.registrations = registrations
        self.userJobs = userJobs
        self.systemJobs = systemJobs
        self.capturedAt = capturedAt
    }
}

public struct BackgroundServiceEntry: Identifiable {
    public let id: String
    public let name: String
    public let kind: BackgroundKind
    public let system: Bool?
    public let files: [BackgroundItem]
    public let registrations: [Registration]
    public let permissionRecords: [Registration]
    public let lastActivityRecord: Registration?
    public let runtime: BackgroundRuntime
    public let missingRegistrationPaths: [String: [String]]
    public var permission: BackgroundPermission { .combining(permissionRecords.compactMap(\.backgroundPermission)) }
    public var lastActivity: Date? { lastActivityRecord?.lastUse }
    public var hasBackgroundPermissionRecords: Bool { !permissionRecords.isEmpty }
}

public struct BackgroundHelperProcess: Identifiable {
    public let executable: String
    public let registration: Registration
    public var id: String { executable }
}

public struct BackgroundApplication: Identifiable {
    public let id: String
    public let name: String
    public let systemSwitchLabel: String?
    public let application: String?
    public let developer: String
    public let services: [BackgroundServiceEntry]
    public let appRecords: [Registration]
    public let permission: BackgroundPermission
    public let permissionRecords: [Registration]
    public let lastActivityRecord: Registration?
    public let runtime: BackgroundRuntime
    public let mainExecutable: String?
    public let mainProcessState: BackgroundRuntime?
    public let runningLoginItems: [String]
    public let runningRegisteredHelpers: [BackgroundHelperProcess]
    public let missingApplicationPath: String?
    public let residue: BackgroundResidue?
    public var isApplicationRunning: Bool { mainProcessState == .running }
    public var lastActivity: Date? { lastActivityRecord?.lastUse }
    public var files: [BackgroundItem] { services.flatMap(\.files) }
    public var registrations: [Registration] { appRecords + services.flatMap(\.registrations) }
    public var hasEmptyConfiguration: Bool { files.count == 1 && files.first?.state == .emptyConfiguration }
    public var isDeveloperRecord: Bool {
        application == nil && !registrations.isEmpty && registrations.allSatisfy { $0.kind == "developer" }
    }
    public var hasBackgroundPermissionRecords: Bool { !permissionRecords.isEmpty }
    public var searchableText: [String] {
        [name, developer, application ?? ""] + registrations.flatMap(\.searchableText)
            + files.flatMap { [$0.name, $0.label, $0.path, $0.program ?? ""] }
            + runningRegisteredHelpers.flatMap { [$0.registration.displayTitle, $0.executable] }
    }

    public static func systemSwitch(label: String) -> Self {
        Self(id: "setting-switch:" + label, name: label, systemSwitchLabel: label, application: nil, developer: "",
             services: [], appRecords: [], permission: .unknown, permissionRecords: [], lastActivityRecord: nil,
             runtime: .noService, mainExecutable: nil, mainProcessState: nil, runningLoginItems: [],
             runningRegisteredHelpers: [], missingApplicationPath: nil, residue: nil)
    }
}

public struct BackgroundRecordTarget: Codable, Hashable {
    private struct Identifier: Codable, Hashable {
        let kind: String
        let value: String
        let parent: String

        init?(_ record: Registration) {
            guard !record.identifier.isEmpty, record.kind != "developer" else { return nil }
            kind = record.kind
            value = record.identifier
            parent = record.parentIdentifier
        }
    }

    public let name: String
    private let appPath: String?
    private let recordIDs: Set<String>
    private let identifiers: Set<Identifier>
    private let appIdentifiers: Set<String>
    private let bundleIdentifiers: Set<String>

    public init?(application: BackgroundApplication) {
        let records = application.registrations
        guard application.residue == .registrationOnly, !records.isEmpty else { return nil }
        let appRecords = records.filter { $0.kind == "app" }
        name = application.name
        appPath = application.application
        recordIDs = Set(records.map(\.id))
        identifiers = Set(records.compactMap(Identifier.init))
        appIdentifiers = Set(appRecords.map(\.identifier).filter { !$0.isEmpty })
        bundleIdentifiers = Set(appRecords.map(\.bundleIdentifier).filter { !$0.isEmpty })
    }

    public func records(in records: [Registration], uid: UInt32, home: URL) -> [Registration] {
        BackgroundInventory.relevant(records, uid: uid).filter { record in
            if recordIDs.contains(record.id) { return true }
            // macOS can assign new record UUIDs when it rebuilds its list.
            if let identifier = Identifier(record), identifiers.contains(identifier) { return true }
            guard record.kind == "app" || record.isBackground else { return false }
            if appIdentifiers.contains(record.parentIdentifier) || bundleIdentifiers.contains(record.bundleIdentifier) { return true }
            guard let appPath else { return false }
            return [record.path, record.program].contains { value in
                BackgroundInventory.localPath(value, recordUID: record.uid, uid: uid, home: home)
                    .flatMap(BackgroundInventory.enclosingApp) == appPath
            }
        }
    }
}

/// Read-only joining of system evidence and the strictly scoped file scanner.
/// None of these display paths are used to expand the quarantine allowlist.
public enum BackgroundInventory {
    public static func parse(_ text: String) -> [Registration] {
        var result: [Registration] = [], fields: [String: String] = [:]
        var embedded: [String] = []
        var readingEmbedded = false
        var uid: Int?, sequence = 0
        func flush() {
            defer { fields = [:]; embedded = []; readingEmbedded = false }
            guard !fields.isEmpty else { return }
            func field(_ key: String) -> String { let value = fields[key] ?? ""; return value == "(null)" ? "" : value }
            guard fields["Name"] != nil || fields["Identifier"] != nil else { return }
            sequence += 1
            let fallback = field("Identifier").isEmpty ? [field("Name"), field("URL"), String(sequence)] : [field("Identifier"), field("URL")]
            let identity = field("UUID").isEmpty ? fallback.joined(separator: "|") : field("UUID")
            result.append(Registration(id: "\(uid.map(String.init) ?? "unspecified"):\(identity)", uid: uid,
                                       name: field("Name"), path: field("URL"), program: field("Executable Path"),
                                       status: field("Disposition"), category: field("Type"), identifier: field("Identifier"),
                                       parentIdentifier: field("Parent Identifier"), embeddedItemIdentifiers: embedded,
                                       bundleIdentifier: field("Bundle Identifier"),
                                       developer: field("Developer Name"), lastUse: parseDate(field("Last Use"))))
        }
        let known = Set(["UUID", "Name", "URL", "Executable Path", "Disposition", "Type", "Identifier", "Parent Identifier", "Bundle Identifier", "Developer Name", "Last Use"])
        for line in text.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("Records for UID ") {
                flush(); uid = Int(value.dropFirst("Records for UID ".count).split(separator: " ").first ?? ""); continue
            }
            // Embedded Item Identifiers also have #N entries, but only real
            // record headers end in a colon with no identifier after it.
            if value.range(of: #"^#\d+:$"#, options: .regularExpression) != nil { flush(); continue }
            if value == "Embedded Item Identifiers:" { readingEmbedded = true; continue }
            guard let colon = value.firstIndex(of: ":") else { continue }
            let key = String(value[..<colon])
            let content = value[value.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if readingEmbedded, key.range(of: #"^#\d+$"#, options: .regularExpression) != nil, !content.isEmpty {
                embedded.append(content)
            } else {
                readingEmbedded = false
                if known.contains(key) { fields[key] = content }
            }
        }
        flush(); return result
    }

    public static func parseDate(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian); formatter.isLenient = false
        for format in ["yyyy-MM-dd HH:mm:ssZZZZZ", "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd HH:mm:ss.SSSZZZZZ", "yyyy-MM-dd'T'HH:mm:ssZZZZZ"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    public static func parseJobs(_ text: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for line in text.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            guard parts.count == 3, Int(parts[1]) != nil, parts[0] == "-" || (Int(parts[0]) ?? 0) > 0 else { continue }
            result[String(parts[2])] = parts[0] != "-"
        }
        return result
    }

    static func launchFileRuntime(_ result: ProcessResult, configurationPath: String, label: String) -> BackgroundRuntime? {
        // launchctl reports an absent service separately from an absent domain.
        if result.status == 113 {
            let missingService = "Could not find service \"\(label)\" in domain"
            if result.error.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix(missingService) }) {
                return .notLoaded
            }
        }
        guard result.status == 0 else { return nil }

        let lines = result.output.split(whereSeparator: \.isNewline)
        guard let path = launchJobField("path", in: lines) else { return nil }
        // A job with this label may have been loaded from another configuration.
        guard path == configurationPath else { return .pathMismatch }
        let state = launchJobField("state", in: lines)
        let pid = launchJobField("pid", in: lines).flatMap { Int($0) }
        if state == "running" || (pid ?? 0) > 0 { return .running }
        if state == "not running" || state == "spawn scheduled" { return .stopped }
        return nil
    }

    static func applicationJobLabels(_ output: String) -> [(pid: Int32, label: String)] {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let section = lines.firstIndex(of: "\tservices = {") else { return [] }
        return lines.dropFirst(section + 1).prefix(while: { $0 != "\t}" }).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int32(fields[0]), pid > 0,
                  fields[2].hasPrefix("application."), !fields[2].contains("/") else { return nil }
            return (pid, String(fields[2]))
        }
    }

    static func launchApplicationProgram(_ result: ProcessResult, pid: Int32) -> String? {
        guard result.status == 0, pid > 0 else { return nil }
        let lines = result.output.split(whereSeparator: \.isNewline)
        guard launchJobField("path", in: lines)?.hasPrefix("(submitted by runningboardd.") == true,
              launchJobField("type", in: lines) == "Submitted",
              launchJobField("pid", in: lines).flatMap({ Int32($0) }) == pid,
              let properties = launchJobField("properties", in: lines),
              properties.split(separator: "|").contains(where: { $0.trimmingCharacters(in: .whitespaces) == "app" }),
              let program = launchJobField("program", in: lines), program.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: String(program)).resolvingSymlinksInPath().path
    }

    private static func launchJobField(_ name: String, in lines: [Substring]) -> Substring? {
        let prefix = "\t\(name) = "
        return lines.first { $0.hasPrefix(prefix) }?.dropFirst(prefix.count)
    }

    static func jobStates(_ jobs: [[String: Any]]) -> [String: Bool] {
        var states: [String: Bool] = [:]
        for job in jobs {
            guard let label = job["Label"] as? String, !label.isEmpty else { continue }
            if let pid = job["PID"] as? Int, pid >= 0 {
                states[label] = pid > 0
            } else if job["PID"] == nil, job["LastExitStatus"] is Int {
                states[label] = false
            }
        }
        return states
    }

    public static func relevant(_ records: [Registration], uid: UInt32) -> [Registration] {
        records.filter { $0.uid == nil || $0.uid == Int(uid) || $0.uid == -2 || $0.uid == 0 }
    }

    /// macOS may redact a user's home to /Users/<numeric uid> in dumpbtm.
    /// Resolve only this user's scope; other users' paths must stay unrelated.
    public static func localPath(_ value: String, recordUID: Int?, uid: UInt32, home: URL, parent: String? = nil) -> String? {
        guard !value.isEmpty, value != "(null)" else { return nil }
        var path = value
        if value.hasPrefix("file:") {
            guard let url = URL(string: value), url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            path = url.path
        }
        guard !path.contains("\0"), !path.split(separator: "/").contains("..") else { return nil }
        let redacted = "/Users/\(uid)/"
        if recordUID == Int(uid), path.hasPrefix(redacted) { path = home.path + "/" + path.dropFirst(redacted.count) }
        if !path.hasPrefix("/") {
            guard path.hasPrefix("Contents/"), let parent, parent.hasSuffix(".app") else { return nil }
            path = parent + "/" + path
        }
        // Foundation's standardizedFileURL can rewrite existing /private paths
        // through filesystem aliases. Join lexically so scanner IDs stay exact.
        return "/" + path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
    }

    static func enclosingApp(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        if let boundary = path.range(of: ".app/", options: .caseInsensitive) {
            return String(path[..<boundary.lowerBound]) + String(path[boundary].dropLast())
        }
        return path.lowercased().hasSuffix(".app") ? path : nil
    }

    public static func applications(files: [BackgroundItem], snapshot: BackgroundSystemSnapshot?, uid: UInt32, home: URL,
                                    fileJobStates: [String: BackgroundRuntime] = [:],
                                    runningExecutablePaths: Set<String>? = nil) -> [BackgroundApplication] {
        let inventory = InventoryJoin(files: files, snapshot: snapshot, uid: uid, home: home,
                                      fileJobStates: fileJobStates, runningExecutablePaths: runningExecutablePaths)
        return inventory.applications()
    }
}
