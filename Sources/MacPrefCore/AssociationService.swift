import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

public struct ApplicationOption: Identifiable, Hashable {
    public let url: URL
    public let name: String
    public let bundleIdentifier: String?
    public var id: String { url.path }

    public init(url: URL, name: String, bundleIdentifier: String? = nil) {
        self.url = url.standardizedFileURL
        self.name = name
        self.bundleIdentifier = bundleIdentifier
    }
}
public struct AssociationInfo: Identifiable {
    public let fileExtension: String
    public let extensions: [String]
    public let typeIdentifier: String
    public let typeName: String
    public let current: URL?
    public let applications: [ApplicationOption]
    public var id: String { typeIdentifier }
    public var extensionList: String { extensions.map { "." + $0 }.joined(separator: ", ") }
    public let defaultName: String

    public init(fileExtension: String, typeIdentifier: String, current: URL?, applications: [ApplicationOption],
                aliases: [String] = [], typeName: String? = nil) {
        self.fileExtension = fileExtension
        extensions = [fileExtension] + Set(aliases).subtracting([fileExtension]).sorted()
        self.typeIdentifier = typeIdentifier
        self.typeName = typeName ?? typeIdentifier
        let current = current?.standardizedFileURL
        self.current = current
        var seen = Set<String>()
        self.applications = applications.filter { seen.insert($0.id).inserted }
        defaultName = applications.first { $0.id == current?.path }?.name ?? ""
    }
}
public enum AssociationService {
    public static func normalize(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix(".") { value.removeFirst() }
        guard !value.isEmpty, value.count <= 64, value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_+-")).contains($0) }) else { return nil }
        return value
    }
    public static func query(_ input: String) throws -> AssociationInfo {
        guard let ext = normalize(input), let type = UTType(filenameExtension: ext), !type.isDynamic else { throw MaintenanceFailure(L10n.tr("请输入系统识别的扩展名，如 json、pdf、md。")) }
        var lookup = AssociationLookup()
        return lookup.info(type, preferred: ext)
    }
    public static func name(_ url: URL) -> String {
        let display = FileManager.default.displayName(atPath: url.path)
        return display.hasSuffix(".app") ? String(display.dropLast(4)) : display
    }
    @MainActor public static func set(_ info: AssociationInfo, application: URL) async throws {
        guard let type = UTType(info.typeIdentifier), application.pathExtension == "app", Bundle(url: application)?.bundleIdentifier != nil else { throw MaintenanceFailure(L10n.tr("所选应用无效。")) }
        guard UTType(filenameExtension: info.fileExtension) == type else {
            throw MaintenanceFailure(L10n.tr("默认应用已更改，请重新选择。"))
        }
        try await changeDefault(from: info.current, to: application, read: {
            NSWorkspace.shared.urlForApplication(toOpen: type)
        }) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                NSWorkspace.shared.setDefaultApplication(at: application, toOpen: type) { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }

    @MainActor static func changeDefault(from expected: URL?, to target: URL,
                                         read: () -> URL?, write: () async throws -> Void) async throws {
        guard read()?.standardizedFileURL.path == expected?.standardizedFileURL.path else {
            throw MaintenanceFailure(L10n.tr("默认应用已更改，请重新选择。"))
        }
        try await write()
        guard read()?.standardizedFileURL.path == target.standardizedFileURL.path else {
            throw MaintenanceFailure(L10n.tr("系统已处理请求，但默认应用尚未与所选应用一致，请重新查询。"))
        }
    }
}

public struct AdvancedStatus {
    public let locked: [String]
    public let secureExists: Bool
    public let cachePaths: [String]
}
public struct AdvancedService {
    public let environment: MaintenanceEnvironment
    public init(_ environment: MaintenanceEnvironment) { self.environment = environment }
    private var preferences: [URL] { ["com.apple.launchservices.secure.plist", "com.apple.LaunchServices.plist", "com.apple.LaunchServices.SettingsStore.sql"].map { environment.home.appendingPathComponent("Library/Preferences/com.apple.LaunchServices/" + $0) } }
    public func status(inspectLocks: Bool = true, inspectCaches: Bool = true) throws -> AdvancedStatus {
        var locked: [String] = []
        for url in preferences where inspectLocks && FileSafety.exists(url) {
            try FileSafety.noLinks(url)
            if try FileSafety.info(url).st_flags & UInt32(UF_IMMUTABLE) != 0 { locked.append(url.path) }
        }
        return AdvancedStatus(locked: locked, secureExists: inspectLocks && FileSafety.exists(preferences[0]), cachePaths: inspectCaches ? try caches().map(\.path) : [])
    }
    public func setLocked(_ locked: Bool) throws {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        let targets = locked ? [preferences[0]] : preferences.filter(FileSafety.exists)
        guard !locked || FileSafety.exists(preferences[0]) else { throw MaintenanceFailure(L10n.tr("关联设置文件尚未生成，请先通过系统保存一个默认打开方式。")) }
        var changed: [String] = []
        do {
            for target in targets {
                try FileSafety.noLinks(target)
                let info = try FileSafety.info(target)
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == environment.uid else { throw MaintenanceFailure(L10n.tr("关联文件的类型或所有者不匹配。")) }
                let flags = locked ? info.st_flags | UInt32(UF_IMMUTABLE) : info.st_flags & ~UInt32(UF_IMMUTABLE)
                guard chflags(target.path, flags) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                changed.append(target.path)
            }
            let current = try status(inspectCaches: false)
            guard locked ? !current.locked.isEmpty : current.locked.isEmpty else { throw MaintenanceFailure(L10n.tr("锁定状态验证未通过。")) }
        } catch { throw MaintenanceFailure(error.localizedDescription + (changed.isEmpty ? "" : L10n.tr(" 部分文件已处理，请刷新锁定状态。"))) }
    }
    private func caches() throws -> [URL] {
        let fm = FileManager.default
        var roots = [environment.home.appendingPathComponent("Library/Caches")]
        if environment.fixture { roots.append(environment.home.appendingPathComponent("RuntimeCaches")) }
        else {
            let output = try Command.run("/usr/bin/getconf", ["DARWIN_USER_CACHE_DIR"])
            if output.status == 0 {
                let value = output.output.trimmingCharacters(in: .whitespacesAndNewlines)
                // Foundation rewrites existing /private/var paths to /var on
                // some SDKs. Expand only this known system alias, then inspect
                // each actual path component without resolving arbitrary links.
                let path = value.hasPrefix("/var/folders/") ? "/private" + value : value
                guard path.hasPrefix("/private/var/folders/") else { throw MaintenanceFailure(L10n.tr("系统缓存路径未识别。")) }
                roots.append(URL(fileURLWithPath: path))
            }
        }
        let names = ["com.apple.iconservices.store", "com.apple.iconservices", "com.apple.iconservicesagent", "com.apple.finder", "com.apple.dock.iconcache", "com.apple.QuickLook.thumbnailcache"]
        var paths: [URL] = []
        for root in roots {
            try FileSafety.noLinks(root)
            for name in names {
                let url = root.appendingPathComponent(name)
                if FileSafety.exists(url) { try FileSafety.noLinks(url); paths.append(url) }
            }
            if FileSafety.exists(root) {
                for child in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where child.lastPathComponent.hasPrefix("com.apple.quicklook") || child.lastPathComponent.hasPrefix("com.apple.QuickLook") {
                    try FileSafety.noLinks(child); if !paths.contains(child) { paths.append(child) }
                }
            }
        }
        return paths
    }
    public func refreshIcons(rebuild: Bool) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        var warnings: [String] = []
        if rebuild {
            for url in try caches() {
                do { _ = try FileSafety.regularFiles(url); try FileManager.default.removeItem(at: url) }
                catch { warnings.append(url.lastPathComponent + "：" + error.localizedDescription) }
            }
        }
        if !environment.fixture {
            // Every command is fixed; killall is restricted to this user's processes.
            for arg in ["-r", "-r cache"] {
                let args = arg == "-r" ? ["-r"] : ["-r", "cache"]
                let result = try Command.run("/usr/bin/qlmanage", args)
                if result.status != 0 { warnings.append(L10n.tr("部分预览缓存未能刷新。")) }
            }
            for name in ["iconservicesagent", "IconServicesAgent", "quicklookd", "QuickLookUIService", "Finder"] {
                let result = try Command.run("/usr/bin/killall", ["-u", String(environment.uid), name])
                if ![0, 1].contains(result.status) { warnings.append(name + L10n.tr(" 未能刷新。")) }
            }
        }
        return MaintenanceOutcome(warnings: warnings)
    }
}
