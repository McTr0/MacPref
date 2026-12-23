import Darwin
import Foundation
import JavaScriptCore

public enum FeatureID: String, Codable, CaseIterable, Identifiable {
    case backgroundFiles, backgroundRecords, quarantine, backgroundReset
    case fileDefaults, changeDefault, iconRepair, associationLock
    case wifiInventory, wifiAutoJoin, wifiRemoval
    case learningStores, clearLearning, inputWords, inputPreferences, restartInput, candidateTest, fileComparison
    case createBackup
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .backgroundFiles: return L10n.tr("后台文件检查")
        case .backgroundRecords: return L10n.tr("macOS 后台记录")
        case .quarantine: return L10n.tr("后台文件隔离")
        case .backgroundReset: return L10n.tr("重置后台记录")
        case .fileDefaults: return L10n.tr("默认应用查询")
        case .changeDefault: return L10n.tr("更改默认应用")
        case .iconRepair: return L10n.tr("图标与预览修复")
        case .associationLock: return L10n.tr("文件关联锁定")
        case .wifiInventory: return L10n.tr("已存热点清单")
        case .wifiAutoJoin: return L10n.tr("自动加入与撤销")
        case .wifiRemoval: return L10n.tr("移除已存网络")
        case .learningStores: return L10n.tr("学习数据检查")
        case .clearLearning: return L10n.tr("备份并清理学习数据")
        case .inputWords: return L10n.tr("词条查询与复制")
        case .inputPreferences: return L10n.tr("词频与联想设置")
        case .restartInput: return L10n.tr("重新启动输入法")
        case .candidateTest: return L10n.tr("候选输入测试")
        case .fileComparison: return L10n.tr("学习文件对比")
        case .createBackup: return L10n.tr("创建学习数据备份")
        }
    }
    public var group: String {
        switch self {
        case .backgroundFiles, .backgroundRecords, .quarantine, .backgroundReset: return "background"
        case .fileDefaults, .changeDefault, .iconRepair, .associationLock: return "associations"
        case .wifiInventory, .wifiAutoJoin, .wifiRemoval: return "wifi"
        case .learningStores, .clearLearning, .inputWords, .inputPreferences, .restartInput, .candidateTest, .fileComparison, .createBackup: return "input"
        }
    }
    public var dependencies: Set<Self> {
        switch self {
        case .quarantine: return [.backgroundFiles]
        case .backgroundReset: return [.backgroundRecords]
        case .changeDefault: return [.fileDefaults]
        case .wifiAutoJoin, .wifiRemoval: return [.wifiInventory]
        case .clearLearning: return [.learningStores]
        default: return []
        }
    }
}

// The single atomic archive holds the installed programs themselves. Explicitly
// uninstalled modules stay uninstalled. Only the sealed catalog supplies code.
public struct FeatureStore {
    private struct Archive: Codable {
        static let currentFormat = 2
        var format = Archive.currentFormat
        var programs: [String: Data]
    }
    private let environment: MaintenanceEnvironment
    public init(_ environment: MaintenanceEnvironment) { self.environment = environment }
    var url: URL { environment.userData.appendingPathComponent("InstalledModules.plist") }

    static func source(_ id: FeatureID) throws -> Data {
        guard let url = L10n.resources.url(forResource: id.rawValue, withExtension: "js", subdirectory: "FeaturePackages") else {
            throw MaintenanceFailure(L10n.tr("模块安装源缺失，请重新安装 MacPref。"))
        }
        return try Data(contentsOf: url)
    }

    private func read() throws -> Archive? {
        try FileSafety.noLinks(url)
        do {
            let status = try FileSafety.info(url)
            guard status.st_mode & S_IFMT == S_IFREG, status.st_size <= 2_000_000 else { throw MaintenanceFailure(L10n.tr("模块安装记录无效。")) }
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return nil }
        let archive = try PropertyListDecoder().decode(Archive.self, from: Data(contentsOf: url))
        guard [1, Archive.currentFormat].contains(archive.format),
              archive.programs.keys.allSatisfy({ FeatureID(rawValue: $0) != nil }) else {
            throw MaintenanceFailure(L10n.tr("模块安装记录无效。"))
        }
        return archive
    }

    public static func affected(_ id: FeatureID, installing: Bool, installed: Set<FeatureID>) -> Set<FeatureID> {
        var affected: Set<FeatureID> = [id]
        while true {
            let additional: Set<FeatureID>
            if installing { additional = Set(affected.flatMap(\.dependencies)) }
            else { additional = installed.filter { !$0.dependencies.isDisjoint(with: affected) } }
            let next = affected.union(additional)
            if next == affected { break }
            affected = next
        }
        return installing ? affected.subtracting(installed) : affected.intersection(installed)
    }

    public func load() throws -> FeaturePrograms { try update(id: nil, installing: false, expected: nil) }
    public func change(_ id: FeatureID, installing: Bool, expected: Set<FeatureID>) throws -> FeaturePrograms {
        try update(id: id, installing: installing, expected: expected)
    }

    private func update(id: FeatureID?, installing: Bool, expected: Set<FeatureID>?) throws -> FeaturePrograms {
        let lease = try OperationLease(environment: environment, purpose: .modules)
        defer { withExtendedLifetime(lease) {} }
        let previous = try read()
        var installed = previous.map { Set($0.programs.keys.compactMap(FeatureID.init(rawValue:))) } ?? Set(FeatureID.allCases)
        if previous?.format == 1 && installed.contains(.wifiAutoJoin) {
            // Add removal once for existing installations that allow Wi-Fi edits.
            installed.insert(.wifiRemoval)
        }
        if let expected, installed != expected { throw MaintenanceFailure(L10n.tr("模块列表已变化，请刷新后重试。")) }
        if let id {
            let changes = Self.affected(id, installing: installing, installed: installed)
            if installing { installed.formUnion(changes) } else { installed.subtract(changes) }
        }
        guard installed.allSatisfy({ $0.dependencies.isSubset(of: installed) }) else { throw MaintenanceFailure(L10n.tr("模块安装记录无效。")) }
        var programs: [String: Data] = [:]
        for id in installed { programs[id.rawValue] = try Self.source(id) }
        // Reinstall updated code only for chosen modules. Rejecting arbitrary
        // user-supplied programs also keeps the interpreter a closed catalog.
        if let previous, previous.format == Archive.currentFormat, previous.programs == programs {
            return try FeaturePrograms(programs: previous.programs)
        } else {
            let loaded = try FeaturePrograms(programs: programs)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try FileSafety.atomicWrite(encoder.encode(Archive(programs: programs)), to: url)
            return loaded
        }
    }
}

public final class FeaturePrograms {
    private var handlers: [FeatureID: JSValue] = [:]
    public private(set) var installed = Set<FeatureID>()
    public init() {}
    fileprivate init(programs: [String: Data]) throws {
        guard let context = JSContext() else { throw MaintenanceFailure(L10n.tr("模块安装记录无效。")) }
        for (name, data) in programs {
            guard let id = FeatureID(rawValue: name), let source = String(data: data, encoding: .utf8),
                  let handler = context.evaluateScript(source), handler.isObject,
                  context.exception == nil else { throw MaintenanceFailure(L10n.tr("模块安装记录无效。")) }
            handlers[id] = handler
            installed.insert(id)
        }
    }
    public func plan(_ id: FeatureID, _ action: String, _ input: [String: Any] = [:]) -> [String] {
        guard let handler = handlers[id], handler.hasProperty(action),
              let steps = handler.invokeMethod(action, withArguments: [input]), steps.isArray else { return [] }
        return steps.toArray() as? [String] ?? []
    }
}
