import Foundation

public struct MaintenanceFailure: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum RecordKind: String, Codable, CaseIterable {
    case background, backgroundSwitches, inputMethod

    public var title: String {
        switch self {
        case .background: return L10n.tr("后台文件")
        case .backgroundSwitches: return L10n.tr("后台开关")
        case .inputMethod: return L10n.tr("输入法数据")
        }
    }
    public var icon: String {
        switch self {
        case .background: return "archivebox"
        case .backgroundSwitches: return "switch.2"
        case .inputMethod: return "text.book.closed"
        }
    }
}
public enum RecordPhase: String, Codable { case prepared, complete, partial, restored, rolledBack }
public struct FileIdentity: Codable, Equatable {
    public let device: UInt64
    public let inode: UInt64
    public let bytes: Int64
    public let modified: Double
    public let digest: String
}
public struct SavedFile: Codable, Identifiable {
    public var id: String { original }
    public let original: String
    public let payload: String
    public let identity: FileIdentity
    public var moved: Bool
    public var restored: Bool
    public init(original: String, payload: String, identity: FileIdentity, moved: Bool = false, restored: Bool = false) {
        self.original = original; self.payload = payload; self.identity = identity; self.moved = moved; self.restored = restored
    }
}
public struct DataSnapshot: Codable, Identifiable {
    public let id: String
    public let payload: String
    public let files: [SnapshotFile]
}
public struct SnapshotFile: Codable {
    public let relative: String
    public let digest: String
    public let bytes: Int64
}
public struct BackupRecord: Codable, Identifiable {
    public var version = 1
    public let id: String
    public let created: Date
    public let owner: UInt32
    public let kind: RecordKind
    public let system: Bool
    public let reason: String
    public var phase: RecordPhase
    public var files: [SavedFile]
    public var snapshots: [DataSnapshot]
    public var journal: [SavedFile]
    public var issues: [String]
    public var backgroundSwitches: [BackgroundSwitchState]?
    public init(kind: RecordKind, system: Bool, owner: UInt32, reason: String) {
        self.id = UUID().uuidString.lowercased(); self.created = Date(); self.owner = owner
        self.kind = kind; self.system = system; self.reason = reason; self.phase = .prepared
        self.files = []; self.snapshots = []; self.journal = []; self.issues = []
    }
    public var title: String {
        if kind == .background { return L10n.tr("后台文件隔离") }
        if kind == .backgroundSwitches { return L10n.tr("后台开关备份") }
        switch reason { case "beforeClear": return L10n.tr("清理前备份"); case "beforeRestore": return snapshots.isEmpty ? L10n.tr("恢复操作记录") : L10n.tr("恢复前备份"); default: return L10n.tr("输入法备份") }
    }
    public var phaseTitle: String {
        switch phase { case .prepared: return L10n.tr("操作中断"); case .complete: return L10n.tr("已保存"); case .partial: return L10n.tr("需检查"); case .restored: return L10n.tr("已恢复"); case .rolledBack: return L10n.tr("已回滚") }
    }
}
public struct MaintenanceOutcome: Codable {
    public let recordID: String?
    public let warnings: [String]
    public init(recordID: String? = nil, warnings: [String] = []) {
        self.recordID = recordID
        self.warnings = warnings
    }
}
public struct BackgroundItem: Identifiable, Codable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let label: String
    public let category: String
    public let system: Bool
    public let program: String?
    public let application: String?
    public let state: BackgroundState
    public let explanation: String
    public let identity: FileIdentity?
    public var manageable: Bool { identity != nil }
    public var kind: BackgroundKind {
        switch URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent {
        case "PrivilegedHelperTools": return .helper
        case "LaunchDaemons": return .daemon
        default: return .agent
        }
    }
    var launchdLabel: String? {
        guard kind == .agent || kind == .daemon, !label.isEmpty,
              !label.contains("/"), !label.contains(where: \.isNewline), !label.utf8.contains(0) else { return nil }
        return label
    }
}
public enum BackgroundState: String, Codable, CaseIterable {
    case missing, present, review, inaccessible, emptyConfiguration
    public var title: String {
        switch self {
        case .missing: return L10n.tr("目标不存在")
        case .present: return L10n.tr("目标存在")
        case .review: return L10n.tr("待核对")
        case .inaccessible: return L10n.tr("无法检查")
        case .emptyConfiguration: return L10n.tr("空启动配置")
        }
    }
}
public struct ScanReport {
    public let items: [BackgroundItem]
    public let warnings: [String]
}
public enum StoreID: String, Codable, CaseIterable, Identifiable {
    case simplifiedWords, simplifiedModel, traditionalWords, traditionalModel, strokeWords
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .simplifiedWords: return L10n.tr("简体拼音词库")
        case .simplifiedModel: return L10n.tr("简体动态模型")
        case .traditionalWords: return L10n.tr("繁体拼音词库")
        case .traditionalModel: return L10n.tr("繁体动态模型")
        case .strokeWords: return L10n.tr("简体笔画词库")
        }
    }
    public var model: Bool { self == .simplifiedModel || self == .traditionalModel }
    public var isTraditional: Bool { self == .traditionalWords || self == .traditionalModel }
    public var family: String { isTraditional ? "TCIM" : "SCIM" }
    public var relativePath: String {
        switch self {
        case .simplifiedWords: return "Library/Dictionaries/DynamicPhraseLexicon_zh_Hans.db"
        case .traditionalWords: return "Library/Dictionaries/DynamicPhraseLexicon_zh_Hant_pinyin.db"
        case .strokeWords: return "Library/Dictionaries/DynamicPhraseLexicon_zh_Hans_Stroke.db"
        case .simplifiedModel: return "Library/Containers/com.apple.inputmethod.SCIM/Data/Library/LanguageModeling/zh_Hans-dynamic.lm"
        case .traditionalModel: return "Library/Containers/com.apple.inputmethod.TCIM/Data/Library/LanguageModeling/zh_Hant-dynamic.lm"
        }
    }
}
public enum StoreState: String, Codable { case ready, missing, denied, unsupported, locked
    public var title: String { switch self { case .ready: return L10n.tr("可管理"); case .missing: return L10n.tr("尚无数据"); case .denied: return L10n.tr("需要权限"); case .unsupported: return L10n.tr("格式未知"); case .locked: return L10n.tr("已锁定") } }
}
public struct StoreStatus: Identifiable {
    public let id: StoreID
    public let state: StoreState
    public let bytes: Int64
    public let count: Int?
    public let detail: String
    public let path: String
    public var canBrowseWords: Bool { !id.model && (state == .ready || state == .locked) }
}
public struct WordEntry: Identifiable {
    public struct ID: Hashable {
        public let store: StoreID?
        public let identifier: Int64
    }

    public let id: ID
    public let text: String
    public let reading: String
}
public struct WordResults {
    public static let pageSize = 200
    public let entries: [WordEntry]
    public let total: Int
    public let offset: Int
    public let undecodable: Int
    public let unreadableStores: [StoreID]

    init(entries: [WordEntry], total: Int, offset: Int, undecodable: Int, unreadableStores: [StoreID] = []) {
        self.entries = entries
        self.total = total
        self.offset = offset
        self.undecodable = undecodable
        self.unreadableStores = unreadableStores
    }
}
public struct InputPreferences {
    public let frequency: Bool
    public let association: Bool
    public let frequencyExplicit: Bool
    public let associationExplicit: Bool
}
public struct FileComparison: Identifiable {
    public let id: StoreID
    public let state: StoreState
    public let digest: String?
    public let count: Int?
    public let bytes: Int64
}
