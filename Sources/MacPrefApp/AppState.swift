import AppKit
import Carbon
import Combine
import CoreLocation
import Foundation
import MacPrefCore
import Security
import ServiceManagement
import SwiftUI

enum Area: String, CaseIterable, Identifiable {
    case background, associations, wifi, input, backups
    var id: String { rawValue }
    var title: String {
        switch self { case .background: return L10n.tr("后台项目"); case .associations: return L10n.tr("打开方式"); case .wifi: return L10n.tr("Wi-Fi 热点"); case .input: return L10n.tr("中文输入法"); case .backups: return L10n.tr("备份与恢复") }
    }
    var icon: String {
        switch self { case .background: return "switch.2"; case .associations: return "doc"; case .wifi: return "wifi"; case .input: return "character.cursor.ibeam"; case .backups: return "clock.arrow.circlepath" }
    }
    @MainActor var systemSettingsAction: (() -> Void)? {
        switch self {
        case .background: return openLoginItemsSettings
        case .wifi: return openWiFiSettings
        case .associations, .input, .backups: return nil
        }
    }
}
enum Route: Hashable {
    case advanced, learning, words, preferences, diagnostics, store(StoreID), record(String, Bool)
    var title: String {
        switch self { case .advanced: return L10n.tr("高级修复"); case .learning: return L10n.tr("学习数据"); case .words: return L10n.tr("词条浏览"); case .preferences: return L10n.tr("输入法设置"); case .diagnostics: return L10n.tr("检查与测试"); case .store(let id): return id.title; case .record: return L10n.tr("备份详情") }
    }
}
enum BackgroundInspection: Equatable {
    case application(String)
    case file(String)
    case verification(BackgroundRecordTarget)
    case unassociatedRecords
}
enum BackgroundListFilter: String, CaseIterable, Identifiable {
    case services, records, all
    var id: Self { self }
    var title: String {
        switch self {
        case .services: return L10n.tr("后台项目")
        case .records: return L10n.tr("登记与空配置")
        case .all: return L10n.tr("全部项目")
        }
    }

    func includes(_ item: BackgroundApplication, searching: Bool) -> Bool {
        let recordOrEmptyFile = item.isDeveloperRecord || item.hasEmptyConfiguration
        switch self {
        case .services: return searching || !recordOrEmptyFile
        case .records: return recordOrEmptyFile
        case .all: return true
        }
    }
}
struct ActionIssue {
    let title: String
    let detail: String
    var backups: [MaintenanceResult.Backup] = []
    var permission: PermissionIntro?
}
enum PermissionIntro: String {
    case backgroundAccessibility, learningData, wifiLocation

    // Ad-hoc builds may share a version and bundle identifier but have different signatures.
    // This token suppresses duplicate guidance only. Access always comes from the live check.
    static let runningSignature: String = {
        let flags = SecCSFlags(rawValue: 0)
        var running: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, flags, &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let values = info as? [String: Any],
              let identifier = values[kSecCodeInfoUnique as String] as? Data, !identifier.isEmpty else {
            // If unsigned, remember only until the process exits.
            return UUID().uuidString
        }
        return identifier.base64EncodedString()
    }()

    private var key: String { "permissionAcknowledged." + rawValue }
    func acknowledged(in defaults: UserDefaults = .standard, signature: String = runningSignature) -> Bool {
        defaults.string(forKey: key) == signature
    }
    func acknowledge(in defaults: UserDefaults = .standard, signature: String = runningSignature) {
        defaults.set(signature, forKey: key)
    }

    var issue: ActionIssue {
        switch self {
        case .backgroundAccessibility:
            return ActionIssue(title: L10n.tr("后台开关需要辅助功能权限"),
                               detail: L10n.tr("MacPref 通过系统设置读取和更改后台开关。查看运行状态无需授权。"),
                               permission: self)
        case .learningData:
            return ActionIssue(title: L10n.tr("学习数据访问受限"),
                               detail: L10n.tr("请在“完全磁盘访问权限”中允许 MacPref 读取受保护的词库和动态模型。"),
                               permission: self)
        case .wifiLocation:
            return ActionIssue(title: L10n.tr("已存网络名称需要定位服务"),
                               detail: L10n.tr("请在定位服务中允许当前版本的 MacPref 读取 Wi-Fi 名称。"),
                               permission: self)
        }
    }

    var needsReauthorizationHint: Bool {
        self != .wifiLocation && UserDefaults.standard.object(forKey: key) != nil && !acknowledged()
    }
}
enum BackgroundAuthorizationTarget {
    case workspace, readSwitches, settings
}

@MainActor
struct BackgroundAccessibility {
    let isTrusted: () -> Bool
    let request: () -> Void
    let defaults: UserDefaults

    static let system = BackgroundAccessibility(
        isTrusted: { SystemBackgroundSwitches.authorized },
        request: SystemBackgroundSwitches.requestAccess, defaults: .standard
    )
}
struct AppBackgroundSwitch: Identifiable {
    let reference: BackgroundSwitchReference?
    let label: String
    let isOn: Bool
    let canChange: Bool

    var id: String { reference?.id ?? label }
}
enum Confirmation: Identifiable {
    case quarantine([BackgroundItem]), clear(Set<StoreID>), restore(BackupRecord), recover(BackupRecord), association(AssociationInfo, URL), icons(Bool), locking(Bool), restart(String)
    case resetBackgroundRecords(followUp: BackgroundRecordTarget?)
    case removeWiFi([SavedWiFiNetwork])

    var id: String {
        switch self {
        case .quarantine: return "quarantine"
        case .resetBackgroundRecords: return "resetBackgroundRecords"
        case .clear: return "clear"
        case .restore(let record): return record.id
        case .recover(let record): return record.id + "recover"
        case .association: return "association"
        case .icons: return "icons"
        case .locking: return "lock"
        case .restart: return "restart"
        case .removeWiFi(let networks): return "removeWiFi:" + networks.map(\.id).joined(separator: ",")
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    let environment: MaintenanceEnvironment
    lazy var wifiLocationAccess = WiFiLocationAccess(fixture: environment.fixture)
    @Published var pendingModuleChange: ModuleChange?
    @Published private(set) var modules = FeaturePrograms()
    func has(_ id: FeatureID) -> Bool { modules.installed.contains(id) }
    func available(_ area: Area) -> Bool {
        area == .backups || modules.installed.contains { $0.group == area.rawValue }
    }
    func changeModule(_ id: FeatureID, installing: Bool, expected: Set<FeatureID>) {
        guard !busy, loading.isEmpty else { return }
        do {
            modules = try FeatureStore(environment).change(id, installing: installing, expected: expected)
            errors["modules"] = nil
            reconcileModules()
        } catch {
            reloadModules()
            errors["modules"] = error.localizedDescription
        }
    }
    func reloadModules() {
        guard !busy, loading.isEmpty else { return }
        do {
            modules = try FeatureStore(environment).load()
            errors["modules"] = nil
        } catch {
            modules = FeaturePrograms()
            errors["modules"] = error.localizedDescription
        }
        reconcileModules()
    }
    private func reconcileModules() {
        if selection.map(available) != true { selection = firstAvailableArea }
        paths = paths.mapValues { routes in Array(routes.prefix(while: allows)) }
        if !has(.wifiAutoJoin) { lastWiFiChanges.removeAll() }
        if !has(.wifiRemoval), case .removeWiFi = confirmation { confirmation = nil }
        if !has(.wifiInventory) { wifiSnapshot = nil }
        pruneWiFiSelection()
        if !has(.quarantine) { selectedBackground.removeAll() }
        if !has(.backgroundFiles) {
            background = []; errors["background"] = nil
            backgroundFileJobs = [:]
            if case .file = backgroundInspection { backgroundInspection = nil }
        }
        if !has(.backgroundRecords) {
            backgroundSnapshot = nil; registrationFailure = nil
            switch backgroundInspection {
            case .verification, .unassociatedRecords: backgroundInspection = nil
            default: break
            }
        }
        if !has(.backgroundFiles) && !has(.backgroundRecords) {
            runningExecutablePaths = nil; backgroundDate = nil
        }
        rebuildBackgroundApplications()
        if !has(.inputWords) { words = nil; selectedWords.removeAll() }
        if !has(.fileComparison) { clearComparison() }
        if !has(.candidateTest) { probe = "" }
        if !has(.inputPreferences) { preferences = nil }
        if !has(.fileDefaults) { openWith = AssociationBrowser(); association = nil; application = nil }
        if !has(.changeDefault), case .association = confirmation { confirmation = nil }
    }
    func allows(_ route: Route) -> Bool {
        switch route {
        case .advanced: return has(.iconRepair) || has(.associationLock)
        case .learning, .store: return has(.learningStores)
        case .words: return has(.inputWords)
        case .preferences: return has(.inputPreferences) || has(.restartInput)
        case .diagnostics: return has(.candidateTest) || has(.fileComparison)
        case .record: return true
        }
    }
    @Published private(set) var languagePreference: InterfaceLanguage
    private var languageRevision = UUID()
    private var readRequests: [String: UUID] = [:]
    @Published var selection: Area? { didSet { if let selection, !environment.fixture { UserDefaults.standard.set(selection.rawValue, forKey: "lastArea") } } }
    @Published var paths: [Area: [Route]] = [:]
    @Published var loading = Set<String>()
    @Published var errors: [String: String] = [:]
    @Published private(set) var maintenanceArea: Area?
    @Published private(set) var maintenanceResult: MaintenanceResult?
    @Published var actionIssue: ActionIssue?
    @Published var confirmation: Confirmation?
    @Published var composingBackup = false
    @Published var backupSelection: Set<StoreID> = [.simplifiedWords, .simplifiedModel]
    @Published var background: [BackgroundItem] = []
    @Published private(set) var backgroundApplications: [BackgroundApplication] = [] {
        didSet { assignBackgroundSwitches() }
    }
    private(set) var backgroundFileJobs: [String: BackgroundRuntime] = [:]
    private var runningExecutablePaths: Set<String>?
    @Published private(set) var backgroundSnapshot: BackgroundSystemSnapshot? {
        didSet {
            if backgroundSnapshot == nil {
                backgroundSwitchReferences = []
                backgroundSwitchObservations = nil
                passiveBackgroundSwitchRead = nil
            }
        }
    }
    @Published private(set) var registrationFailure: BackgroundReadFailure?
    @Published private(set) var backgroundSwitchObservations: [BackgroundSwitchObservation]? {
        didSet { assignBackgroundSwitches() }
    }
    @Published private var isChangingBackgroundSwitch = false
    private var backgroundSwitchReferences: [BackgroundSwitchReference] = []
    private var backgroundSwitchesByRowID: [String: [AppBackgroundSwitch]] = [:]
    private var settingsOnlyBackgroundRows: [BackgroundApplication] = []
    private var passiveBackgroundSwitchRead: UUID?
    private let accessibility: BackgroundAccessibility?
    @Published private(set) var backgroundAuthorizationTarget: BackgroundAuthorizationTarget?
    @Published private(set) var backgroundSwitchAccessGranted = false
    @Published private(set) var pendingRegistrationCheck: BackgroundRecordTarget?
    @Published var selectedBackground = Set<String>()
    @Published var backgroundQuery = ""
    @Published var backgroundListFilter = BackgroundListFilter.services
    @Published var showsOnlyBackgroundResidues = false
    @Published private(set) var backgroundInspection: BackgroundInspection?
    @Published var backgroundInspectorPresented = false
    @Published var backgroundSort = [KeyPathComparator(\BackgroundApplication.listTitle)]
    @Published var backgroundDate: Date?
    var registrations: [Registration] {
        BackgroundInventory.relevant(backgroundSnapshot?.registrations ?? [], uid: environment.uid)
    }
    var unassociatedBackgroundRecords: [Registration] {
        let associated = Set(backgroundApplications.flatMap { $0.registrations.map(\.id) })
        return registrations.filter { !associated.contains($0.id) }
    }
    var focusedBackgroundApplication: String? {
        guard case .application(let id) = backgroundInspection else { return nil }
        return id
    }
    var registrationTarget: BackgroundRecordTarget? {
        switch backgroundInspection {
        case .verification(let target): return target
        case .application(let id):
            guard let item = filteredBackground.first(where: { $0.id == id }) else { return nil }
            return BackgroundRecordTarget(application: item)
        default: return nil
        }
    }
    @Published var openWith = AssociationBrowser()
    @Published var associationView = AssociationViewMode.types {
        didSet {
            if !environment.fixture, oldValue != associationView { UserDefaults.standard.set(associationView.rawValue, forKey: "associationView") }
        }
    }
    @Published var fileExtension = "json" {
        didSet {
            guard fileExtension != oldValue else { return }
            association = nil
            application = nil
            errors["association"] = nil
            if case .association = confirmation { confirmation = nil }
        }
    }
    @Published private(set) var association: AssociationInfo?
    @Published var application: URL?
    @Published var advanced: AdvancedStatus?
    @Published var wifiSnapshot: WiFiSnapshot? { didSet { pruneWiFiSelection() } }
    @Published var wifiQuery = "" { didSet { pruneWiFiSelection() } }
    @Published var wifiFilter = "all" { didSet { pruneWiFiSelection() } }
    @Published var selectedWiFiIDs = Set<String>()
    @Published var focusedWiFiID: SavedWiFiNetwork.ID?
    @Published private(set) var changingWiFiIDs = Set<String>()
    @Published private(set) var lastWiFiChanges: [SavedWiFiNetwork] = []
    @Published var stores: [StoreStatus] = []
    @Published var selectedStores: Set<StoreID> = [.simplifiedWords, .simplifiedModel]
    @Published var wordStore: StoreID?
    @Published var wordQuery = ""
    @Published private(set) var appliedWordQuery = ""
    @Published private(set) var appliedWordStores: [StoreID] = []
    @Published var words: WordResults?
    @Published var selectedWords = Set<WordEntry.ID>()
    @Published var preferences: InputPreferences?
    private lazy var inputRuntime = InputRuntime(fixture: environment.fixture)
    private var inputLoad: Task<Void, Never>?
    @Published private(set) var keyboardID = ""
    @Published private(set) var keyboardSources: [KeyboardSource] = []
    @Published var restartFamily = "SCIM"
    @Published var probe = ""
    @Published private(set) var baseline: [FileComparison]?
    @Published private(set) var comparison: [FileComparison]?
    @Published private(set) var baselineDate: Date?
    @Published var records: [BackupRecord] = []
    @Published private(set) var hasUnreadableBackups = false
    @Published var recordFilter = "all"
    @Published var recordQuery = ""
    @Published var focusedBackupRecord: String?
    @Published var moduleQuery = ""
    @Published var moduleSearchPresented = false
    @Published var installedModuleFilter = "all"
    @Published var searchPresented = false
    @Published private(set) var searchFocusRequest = UUID()
    @Published var sidebarVisibility: NavigationSplitViewVisibility = .all
    @Published var previewScheme: ColorScheme?
    private var lastSearchID = UUID()
    private var scrollMemories: [String: ScrollMemory] = [:]
    private var tableColumnLayouts: [String: Any] = [:]
    func scrollMemory(_ key: String) -> ScrollMemory {
        if let memory = scrollMemories[key] { return memory }
        let memory = ScrollMemory(); scrollMemories[key] = memory; return memory
    }

    func tableColumnLayout<Row: Identifiable>(_: Row.Type, key: String) -> Binding<TableColumnCustomization<Row>> {
        let preferenceKey = "tableColumns." + key
        let defaults = environment.fixture ? nil : UserDefaults.standard
        return Binding {
            if let cached = self.tableColumnLayouts[key] as? TableColumnCustomization<Row> { return cached }
            let layout = defaults?.data(forKey: preferenceKey).flatMap {
                try? PropertyListDecoder().decode(TableColumnCustomization<Row>.self, from: $0)
            } ?? TableColumnCustomization<Row>()
            self.tableColumnLayouts[key] = layout
            return layout
        } set: { layout in
            if let cached = self.tableColumnLayouts[key] as? TableColumnCustomization<Row>, cached == layout { return }
            self.tableColumnLayouts[key] = layout
            if let defaults, let data = try? PropertyListEncoder().encode(layout) {
                defaults.set(data, forKey: preferenceKey)
            }
        }
    }

    init(previewEnvironment: MaintenanceEnvironment? = nil, previewAccessibility: BackgroundAccessibility? = nil) {
        let initialLanguage = InterfaceLanguage(storedValue: UserDefaults.standard.string(forKey: InterfaceLanguage.preferenceKey))
        languagePreference = initialLanguage
        L10n.configure(language: initialLanguage.override)
        let arguments = CommandLine.arguments
        do {
            if let previewEnvironment, previewEnvironment.fixture { environment = previewEnvironment }
            else if let index = arguments.firstIndex(of: "--fixture-root"), arguments.count == index + 2 {
                let home = URL(fileURLWithPath: arguments[index + 1])
                environment = try MaintenanceEnvironment(home: home, library: home.deletingLastPathComponent().appendingPathComponent("Library"), fixture: true)
            } else if arguments.contains("--fixture-root") { throw MaintenanceFailure(L10n.tr("测试环境参数无效。")) }
            else if let path = Bundle.main.infoDictionary?["MacPrefFixtureRoot"] as? String {
                let home = URL(fileURLWithPath: path)
                environment = try MaintenanceEnvironment(home: home, library: home.deletingLastPathComponent().appendingPathComponent("Library"), fixture: true)
            }
            else { environment = try MaintenanceEnvironment() }
        } catch { fatalError(L10n.tr("拒绝使用无效运行环境：") + error.localizedDescription) }
        accessibility = environment.fixture ? previewAccessibility : .system
        backgroundSwitchAccessGranted = accessibility?.isTrusted() ?? false
        if environment.fixture, let language = Bundle.main.object(forInfoDictionaryKey: "MacPrefPreviewLanguage") as? String {
            languagePreference = InterfaceLanguage(storedValue: language)
            L10n.configure(language: languagePreference.override)
        }
        selection = environment.fixture ? .background : Area(rawValue: UserDefaults.standard.string(forKey: "lastArea") ?? "background") ?? .background
        if !environment.fixture, let stored = UserDefaults.standard.string(forKey: "associationView") {
            associationView = AssociationViewMode(rawValue: stored) ?? .types
        }
        pendingRegistrationCheck = BackgroundService(environment).pendingRegistrationCheck()
        reloadModules()
        if area == .background, has(.backgroundRecords), let target = pendingRegistrationCheck {
            inspectBackground(.verification(target))
        }
        guard available(.input) else { return }
        updateKeyboard()
        if keyboardID.hasPrefix("com.apple.inputmethod.TCIM.") { selectedStores = [.traditionalWords, .traditionalModel]; backupSelection = selectedStores; restartFamily = "TCIM" }
    }
    private var firstAvailableArea: Area { Area.allCases.first(where: available) ?? .backups }
    var area: Area { selection ?? firstAvailableArea }
    var busy: Bool { maintenanceArea != nil || !changingWiFiIDs.isEmpty || isChangingBackgroundSwitch }
    var systemHelperAvailable: Bool { environment.fixture || PrivilegedClient.isAvailable }
    var route: Route? { paths[area]?.last }
    var canSearch: Bool {
        if let route { return route == .words && canBrowseSelectedWords }
        if area == .associations { return has(.fileDefaults) }
        return [.background, .wifi, .backups].contains(area)
    }
    var clearableStores: Set<StoreID> {
        Set(stores.filter { $0.state == .ready }.map(\.id))
    }
    var wordStores: [StoreStatus] {
        stores.filter { !$0.id.model }.sorted { !$0.id.isTraditional && $1.id.isTraditional }
    }
    var filteredWordStores: [StoreStatus] {
        guard let wordStore else { return wordStores }
        return wordStores.filter { $0.id == wordStore }
    }
    var browsingWordStores: [StoreID] {
        // A missing, restricted or unsupported selection must never fall back to all words.
        filteredWordStores.filter(\.canBrowseWords).map(\.id)
    }
    var canBrowseSelectedWords: Bool { !browsingWordStores.isEmpty }
    func presentSearch() {
        guard canSearch else { return }
        searchPresented = true
        searchFocusRequest = UUID()
    }
    var sidebarActionTitle: String {
        sidebarVisibility == .detailOnly ? L10n.tr("显示导航侧边栏") : L10n.tr("隐藏导航侧边栏")
    }
    func toggleSidebar() {
        sidebarVisibility = sidebarVisibility == .detailOnly ? .all : .detailOnly
    }
    var hasBackgroundFilter: Bool { backgroundListFilter != .services || showsOnlyBackgroundResidues }

    var filteredBackground: [BackgroundApplication] {
        let searching = !backgroundQuery.isEmpty
        return backgroundRows.filter { item in
            let includesSwitch = backgroundListFilter == .services && item.isDeveloperRecord
                && !backgroundSwitches(for: item).isEmpty
            return (!showsOnlyBackgroundResidues || item.residue != nil)
                && (includesSwitch || backgroundListFilter.includes(item, searching: searching))
                && (!searching || (item.searchableText + backgroundSwitches(for: item).map(\.label))
                    .contains { $0.localizedCaseInsensitiveContains(backgroundQuery) })
        }
    }

    private var backgroundRows: [BackgroundApplication] {
        backgroundApplications + settingsOnlyBackgroundRows
    }
    func canIsolate(_ item: BackgroundItem) -> Bool { item.manageable && (!item.system || systemHelperAvailable) }
    func quarantineTargets(forApplication id: String?) -> [BackgroundItem] {
        guard let id, let row = filteredBackground.first(where: { $0.id == id }) else { return [] }
        return row.files.filter { canIsolate($0) && (row.residue == nil || $0.state == .missing) }
    }
    func requiresFileSelection(_ app: BackgroundApplication) -> Bool {
        app.files.count > 1 || (app.residue != nil && app.files.first?.state != .missing)
    }
    var quarantineTargets: [BackgroundItem] {
        guard area == .background else { return [] }
        switch backgroundInspection {
        case .file(let path): return background.filter { $0.id == path && canIsolate($0) }
        case .application(let id):
            guard let app = filteredBackground.first(where: { $0.id == id }) else { return [] }
            let requiresSelection = requiresFileSelection(app)
            return app.files.filter { canIsolate($0) && (!requiresSelection || selectedBackground.contains($0.id)) }
        default: return []
        }
    }
    var canSelectQuarantine: Bool { has(.quarantine) && !busy && !loading.contains("background") }
    var canQuarantine: Bool { canSelectQuarantine && !quarantineTargets.isEmpty }
    func requestQuarantine(_ items: [BackgroundItem]? = nil) {
        let targets = items ?? quarantineTargets
        guard canSelectQuarantine, !targets.isEmpty, targets.allSatisfy({ canIsolate($0) }) else { return }
        confirmation = .quarantine(targets)
    }
    private func backgroundRow(_ id: String) -> BackgroundApplication? {
        backgroundApplications.first { $0.id == id }
            ?? backgroundApplications.first { $0.services.contains { $0.id == id } }
            ?? backgroundRows.first { $0.id == id }
    }
    func selectBackgroundApplication(_ id: String?) {
        if let id {
            inspectBackground(.application(id))
        } else if focusedBackgroundApplication != nil {
            backgroundInspection = nil
            selectedBackground.removeAll()
        }
    }
    func inspectBackground(_ inspection: BackgroundInspection) {
        switch inspection {
        case .application(let id):
            guard filteredBackground.contains(where: { $0.id == id }) else { return }
        case .file(let id):
            guard has(.backgroundFiles), background.contains(where: { $0.id == id }) else { return }
        case .verification, .unassociatedRecords:
            guard has(.backgroundRecords) else { return }
        }
        if backgroundInspection != inspection {
            backgroundInspection = inspection
            selectedBackground.removeAll()
        }
        backgroundInspectorPresented = true
    }
    func backgroundRecords(for target: BackgroundRecordTarget?) -> [Registration] {
        guard let target else { return registrations }
        return target.records(in: backgroundSnapshot?.registrations ?? [], uid: environment.uid, home: environment.home)
    }
    func backupDetail(_ id: String?) -> Route? {
        guard let record = filteredRecords.first(where: { $0.selectionID == id }) else { return nil }
        return .record(record.id, record.system)
    }
    var selectedDetail: Route? {
        guard route == nil, area == .backups else { return nil }
        return backupDetail(focusedBackupRecord)
    }
    var backupTarget: BackupRecord? {
        guard case .record(let id, let system) = route ?? selectedDetail else { return nil }
        return records.first { $0.id == id && $0.system == system }
    }
    func canRestore(_ record: BackupRecord) -> Bool {
        guard !busy, !loading.contains("records"), !record.system || systemHelperAvailable else { return false }
        return hasRestorableContents(record)
    }
    func hasRestorableContents(_ record: BackupRecord) -> Bool {
        switch record.kind {
        case .background: return BackupStore(environment).remaining(record) > 0
        case .inputMethod: return record.phase == .complete && !record.snapshots.isEmpty
        case .backgroundSwitches: return record.backgroundSwitches?.contains { $0.isOn != nil } == true
        }
    }
    func requestRestore(_ record: BackupRecord) {
        guard let current = records.first(where: { $0.id == record.id && $0.system == record.system }),
              canRestore(current) else { return }
        confirmation = .restore(current)
    }
    func canTrashBackup(_ record: BackupRecord) -> Bool {
        !busy && !loading.contains("records") && BackupStore(environment).canTrashPersonalBackup(record)
    }
    func trashBackup(_ record: BackupRecord) {
        guard let current = records.first(where: { $0.selectionID == record.selectionID }), canTrashBackup(current) else { return }
        let env = environment
        perform(L10n.tr("移到废纸篓"), updating: [.backups], onSuccess: { _ in
            self.paths[.backups]?.removeAll { $0 == .record(current.id, current.system) }
            if self.focusedBackupRecord == current.selectionID { self.focusedBackupRecord = nil }
        }) {
            try BackupStore(env).trashPersonalBackup(current.id)
            return MaintenanceOutcome()
        }
    }
    func beginBackup(_ stores: Set<StoreID>? = nil) {
        guard has(.createBackup), !busy else { return }
        backupSelection = stores ?? selectedStores
        composingBackup = true
    }
    var filteredWiFiNetworks: [SavedWiFiNetwork] {
        let networks = wifiSnapshot?.networks ?? []
        let rows: [[String: Any]] = networks.map { network in
            ["id": network.id, "state": network.autoJoin.map { $0 ? "on" : "off" } ?? "unknown",
             "matchesName": wifiQuery.isEmpty || network.name.localizedCaseInsensitiveContains(wifiQuery)]
        }
        let matches = Set(modules.plan(.wifiInventory, "filter", ["networks": rows, "state": wifiFilter]))
        return networks.filter { matches.contains($0.id) }
    }
    func canSelectWiFi(_ network: SavedWiFiNetwork) -> Bool {
        (has(.wifiAutoJoin) && network.canChangeAutoJoin) || (has(.wifiRemoval) && network.canRemoveFromList)
    }
    var editableWiFiNetworks: [SavedWiFiNetwork] { filteredWiFiNetworks.filter(canSelectWiFi) }
    var selectedWiFiNetworks: [SavedWiFiNetwork] { editableWiFiNetworks.filter { selectedWiFiIDs.contains($0.id) } }
    private func pruneWiFiSelection() {
        if let focusedWiFiID, !filteredWiFiNetworks.contains(where: { $0.id == focusedWiFiID }) { self.focusedWiFiID = nil }
        guard !selectedWiFiIDs.isEmpty else { return }
        selectedWiFiIDs.formIntersection(editableWiFiNetworks.map(\.id))
    }
    var filteredRecords: [BackupRecord] {
        records.filter { record in
            (recordFilter == "all" || record.kind.rawValue == recordFilter) && record.matchesSearch(recordQuery)
        }
    }
    func push(_ route: Route) { guard allows(route) else { return }; paths[area, default: []].append(route) }
    func go(_ area: Area, route: Route? = nil) { guard available(area), route.map(allows) ?? true else { return }; selection = area; paths[area] = route.map { [$0] } ?? [] }
    func openMaintenanceBackup(_ backup: MaintenanceResult.Backup) {
        recordQuery = ""
        recordFilter = "all"
        focusedBackupRecord = records.first { $0.id == backup.id && $0.system == backup.system }?.selectionID
        go(.backups, route: .record(backup.id, backup.system))
    }
    func updateKeyboard() {
        guard available(.input) else { return }
        let current = inputRuntime.current()
        var sources = inputRuntime.keyboardSources()
        if !sources.contains(where: { $0.id == current.id }) { sources.insert(current, at: 0) }
        if sources != keyboardSources { keyboardSources = sources }
        if current.id != keyboardID { keyboardID = current.id }
    }
    func selectKeyboard(_ id: String) {
        guard area == .input, available(.input), !busy, id != keyboardID,
              keyboardSources.contains(where: { $0.id == id }) else { return }
        let changed = inputRuntime.selectKeyboard(id)
        updateKeyboard()
        if !changed {
            actionIssue = ActionIssue(title: L10n.tr("无法切换输入源"), detail: L10n.tr("请结束当前组字，或在键盘设置中检查输入源。"))
        }
    }
    func setLanguage(_ value: InterfaceLanguage) {
        guard !busy, languagePreference != value else { return }
        L10n.configure(language: value.override)
        UserDefaults.standard.set(value.rawValue, forKey: InterfaceLanguage.preferenceKey)
        languageRevision = UUID()
        languagePreference = value
        actionIssue = nil; maintenanceResult = nil; errors.removeAll(); updateKeyboard()
        Task {
            await loadBackground(); await loadInput(); await loadRecords(); await loadAdvanced()
            if wifiSnapshot != nil || area == .wifi { await loadWiFi() }
            if area == .associations { await loadAssociations() }
        }
    }
    func read<T>(_ key: String, superseding: Bool = false, body: @escaping () throws -> T, receive: (T) -> Void) async {
        guard superseding || !loading.contains(key) else { return }
        let revision = languageRevision
        let request = UUID()
        readRequests[key] = request
        loading.insert(key); errors[key] = nil
        let result = await Task.detached(priority: .userInitiated, operation: body).result
        guard readRequests[key] == request else { return }
        readRequests[key] = nil
        loading.remove(key)
        guard revision == languageRevision else { await read(key, body: body, receive: receive); return }
        switch result {
        case .success(let value): receive(value)
        case .failure(let error): errors[key] = error.localizedDescription
        }
    }
    func loadBackground() async {
        let readsFiles = modules.plan(.backgroundFiles, "scan").first == "scanFiles"
        guard readsFiles || has(.backgroundRecords) else { return }
        let env = environment
        let snapshot = backgroundSnapshot
        await read("background", body: {
            let service = BackgroundService(env)
            let report = readsFiles ? service.scan() : nil
            let jobs = report.map { service.fileJobStates(for: $0.items) } ?? [:]
            return (report, jobs, snapshot.map { service.refreshingJobs(in: $0) }, service.runningExecutablePaths())
        }) { value in
            guard has(.backgroundFiles) || has(.backgroundRecords) else { return }
            let (report, jobs, refreshed, executables) = value
            if let report, has(.backgroundFiles) {
                background = report.items
                backgroundFileJobs = jobs
                selectedBackground.formIntersection(Set(background.filter(\.manageable).map(\.id)))
                if !report.warnings.isEmpty { errors["background"] = report.warnings.joined(separator: "\n") }
            }
            if let refreshed, backgroundSnapshot?.capturedAt == refreshed.capturedAt {
                backgroundSnapshot = refreshed
            }
            runningExecutablePaths = executables
            backgroundDate = Date()
            rebuildBackgroundApplications()
        }
    }
    func loadInput() async {
        // The home page, word browser and permission settings can appear during the same read.
        if let inputLoad { await inputLoad.value; return }
        let task = Task {
            defer { inputLoad = nil }
            await readInput()
        }
        inputLoad = task
        await task.value
    }
    private func readInput() async {
        updateKeyboard()
        let env = environment
        let inspect = modules.plan(.learningStores, "read").first == "inspectStores" || has(.inputWords) || has(.createBackup) || has(.fileComparison)
        let prefs = modules.plan(.inputPreferences, "read").first == "readPreferences"
        guard inspect || prefs else { stores = []; preferences = nil; return }
        await read("input", body: { let service = InputMethodService(env); return (inspect ? service.status() : [], prefs ? service.preferences() : nil) }) { value in
            stores = value.0
            preferences = value.1
            selectedStores.formIntersection(clearableStores)
        }
    }

    var canPresentPermission: Bool {
        !busy && actionIssue == nil && confirmation == nil && pendingModuleChange == nil
            && !composingBackup && backgroundAuthorizationTarget == nil
    }

    var needsLearningAccess: Bool {
        guard area == .input, !environment.fixture else { return false }
        switch route {
        case nil, .learning: return stores.contains { $0.state == .denied }
        case .store(let id): return stores.contains { $0.id == id && $0.state == .denied }
        case .words: return filteredWordStores.contains { $0.state == .denied }
        case .diagnostics: return has(.fileComparison) && stores.contains { $0.state == .denied }
        default: return false
        }
    }
    var pendingPermission: PermissionIntro? {
        guard canPresentPermission else { return nil }
        if showsAccessibilityButton,
           let defaults = accessibility?.defaults,
           !PermissionIntro.backgroundAccessibility.acknowledged(in: defaults) {
            return .backgroundAccessibility
        }
        guard !environment.fixture else { return nil }
        if needsLearningAccess, !loading.contains("input"), !PermissionIntro.learningData.acknowledged() { return .learningData }
        if area == .wifi, wifiLocationAccess.status == .denied,
           wifiNamesUnavailable(authorized: false), !PermissionIntro.wifiLocation.acknowledged() { return .wifiLocation }
        return nil
    }
    func offerPermission(_ permission: PermissionIntro) {
        if permission == .backgroundAccessibility { refreshBackgroundSwitchAccess() }
        guard pendingPermission == permission else { return }
        if permission == .backgroundAccessibility {
            // Present MacPref's authorization sheet as well as asking macOS, since
            // macOS suppresses its system prompt once the bundle ID exists in TCC.
            openBackgroundSwitchAuthorization(area == .background ? .readSwitches : .workspace)
        } else {
            actionIssue = permission.issue
        }
    }
    func respond(to permission: PermissionIntro, proceed: Bool) {
        guard !environment.fixture else { return }
        permission.acknowledge()
        guard proceed else { return }
        switch permission {
        case .backgroundAccessibility: openBackgroundSwitchAuthorization(area == .background ? .readSwitches : .workspace)
        case .learningData: openFullDiskAccessSettings()
        case .wifiLocation: openLocationServicesSettings()
        }
    }
    func loadRecords(superseding: Bool = false) async {
        let env = environment
        await read("records", superseding: superseding, body: { BackupStore(env).records() }) { value in
            records = value.records
            hasUnreadableBackups = value.unreadable > 0
        }
    }
    func loadAdvanced() async {
        let icons = has(.iconRepair), locks = has(.associationLock)
        guard icons || locks else { advanced = nil; return }
        let env = environment
        await read("advanced", body: { try AdvancedService(env).status(inspectLocks: locks, inspectCaches: icons) }) { advanced = $0 }
    }
    func loadWiFi() async {
        guard changingWiFiIDs.isEmpty else { return }
        await refreshWiFi()
    }
    private func refreshWiFi() async {
        guard modules.plan(.wifiInventory, "list").first == "readWiFi" else { return }
        let env = environment
        await read("wifi", body: { try WiFiService(env).snapshot() }) { wifiSnapshot = $0 }
        if errors["wifi"] != nil { wifiSnapshot = nil }
    }
    func setWiFiAutoJoin(_ networks: [SavedWiFiNetwork], enabled: Bool) {
        guard networks.allSatisfy(\.canChangeAutoJoin), networks.contains(where: { $0.autoJoin != enabled }) else { return }
        editWiFi(.set(networks, enabled: enabled))
    }
    func undoWiFiAutoJoin() { editWiFi(.undo) }

    func requestWiFiRemoval(_ networks: [SavedWiFiNetwork]) {
        guard !busy, confirmation == nil, !loading.contains("wifi"), canRemoveWiFi(networks) else { return }
        confirmation = .removeWiFi(networks)
    }
    private func canRemoveWiFi(_ networks: [SavedWiFiNetwork]) -> Bool {
        !networks.isEmpty && networks.allSatisfy(\.canRemoveFromList)
            && Set(networks.map(\.id)).count == networks.count
            && modules.plan(.wifiRemoval, "remove") == ["removeSavedNetwork"]
    }

    private enum WiFiAction {
        case set([SavedWiFiNetwork], enabled: Bool)
        case undo
        case remove([SavedWiFiNetwork])
    }
    private func editWiFi(_ action: WiFiAction) {
        guard !busy, !loading.contains("wifi") else { return }
        let networks: [SavedWiFiNetwork]
        switch action {
        case .undo:
            guard modules.plan(.wifiAutoJoin, "apply", ["undo": true]) == ["undoAutoJoin"] else { return }
            networks = lastWiFiChanges
        case .set(let targets, let enabled):
            let step = enabled ? "enableAutoJoin" : "disableAutoJoin"
            guard modules.plan(.wifiAutoJoin, "apply", ["enabled": enabled]) == [step] else { return }
            networks = targets
        case .remove(let targets):
            guard canRemoveWiFi(targets) else { return }
            networks = targets
        }
        guard !networks.isEmpty else { return }
        let env = environment
        changingWiFiIDs = Set(networks.map(\.id))
        actionIssue = nil
        maintenanceResult = nil
        Task {
            defer { changingWiFiIDs.removeAll() }
            let title = L10n.tr("Wi-Fi 设置未能更新")
            do {
                let edit = try await Task.detached(priority: .userInitiated) {
                    let service = WiFiService(env)
                    switch action {
                    case .set(let targets, let enabled): return try service.setAutoJoin(targets, enabled: enabled)
                    case .undo: return try service.undoAutoJoin(networks)
                    case .remove(let targets): return try service.removeSavedNetworks(targets)
                    }
                }.value
                if let snapshot = edit.snapshot {
                    wifiSnapshot = snapshot
                    errors["wifi"] = nil
                } else {
                    await refreshWiFi()
                }
                let confirmed = Set(edit.changed.map(\.id))
                switch action {
                case .set:
                    if !edit.changed.isEmpty { lastWiFiChanges = edit.changed }
                    selectedWiFiIDs.subtract(edit.warnings.isEmpty ? changingWiFiIDs : confirmed)
                case .undo:
                    lastWiFiChanges.removeAll { confirmed.contains($0.id) || edit.skippedUndoIDs.contains($0.id) }
                case .remove:
                    selectedWiFiIDs.subtract(edit.removedIDs)
                    lastWiFiChanges.removeAll { edit.removedIDs.contains($0.id) }
                }
                if !edit.warnings.isEmpty {
                    actionIssue = ActionIssue(title: title, detail: edit.warnings.joined(separator: "\n"))
                }
            } catch is CancellationError {
                // The authorization dialog is already dismissed.
            } catch {
                await refreshWiFi()
                actionIssue = ActionIssue(title: title, detail: error.localizedDescription)
            }
        }
    }
    var canReadRegistrations: Bool { has(.backgroundRecords) && !busy && !loading.contains("registrations") }
    var registrationReadTitle: String { backgroundSnapshot == nil ? L10n.tr("读取后台信息…") : L10n.tr("更新后台信息…") }
    var loadingBackgroundSwitches: Bool { loading.contains("backgroundSwitches") }
    var canReadBackgroundSwitches: Bool { canReadRegistrations && !loadingBackgroundSwitches }
    var showsBackgroundSwitchPermission: Bool {
        has(.backgroundRecords) || records.contains { $0.kind == .backgroundSwitches }
    }
    var backgroundSwitchReadTitle: String {
        if loadingBackgroundSwitches { return L10n.tr("读取中…") }
        return backgroundSwitchObservations == nil ? L10n.tr("读取后台开关") : L10n.tr("刷新后台开关")
    }
    var missingBackgroundSwitchTitle: String {
        if needsBackgroundSwitchAccess { return L10n.tr("需要辅助功能授权") }
        return backgroundSwitchObservations == nil ? L10n.tr("开关未读取") : L10n.tr("无匹配开关")
    }
    var needsBackgroundSwitchAccess: Bool { accessibility != nil && !backgroundSwitchAccessGranted }
    var showsAccessibilityButton: Bool {
        guard needsBackgroundSwitchAccess else { return false }
        return (area == .background && has(.backgroundRecords))
            || (area == .backups && backupTarget?.kind == .backgroundSwitches)
    }
    var showsBackgroundRecordColumns: Bool { has(.backgroundRecords) && backgroundSnapshot != nil }
    var hasBackgroundRecordActions: Bool {
        has(.backgroundRecords) && (pendingRegistrationCheck != nil || !unassociatedBackgroundRecords.isEmpty)
    }
    var backgroundRecordReadStatus: String? {
        if backgroundSnapshot != nil, !registrations.isEmpty { return nil }
        if let failure = registrationFailure, failure != .canceled { return failure.localizedDescription }
        return backgroundSnapshot == nil ? L10n.tr("后台记录未读取") : L10n.tr("没有可显示的后台记录")
    }
    var canResetRegistrations: Bool {
        has(.backgroundReset) && !busy && !loading.contains("registrations") && !loadingBackgroundSwitches
    }
    func requestRegistrationReset() {
        guard canResetRegistrations else { return }
        let followUp = registrationTarget.flatMap { target in
            backgroundRecords(for: target).isEmpty ? nil : target
        }
        confirmation = .resetBackgroundRecords(followUp: followUp)
    }
    func refreshBackgroundSwitchAccess() {
        guard let accessibility else { return }
        let granted = accessibility.isTrusted()
        if granted != backgroundSwitchAccessGranted { backgroundSwitchAccessGranted = granted }
        if !granted {
            passiveBackgroundSwitchRead = nil
            if backgroundSwitchObservations != nil { backgroundSwitchObservations = nil }
        }
    }
    var needsRegistrationRetry: Bool {
        has(.backgroundRecords) && (registrationFailure == .canceled || registrationFailure == .denied || registrationFailure == .interactionUnavailable)
    }
    func openBackgroundSwitchAuthorization(_ target: BackgroundAuthorizationTarget = .workspace) {
        guard accessibility != nil, backgroundAuthorizationTarget == nil, !busy else { return }
        refreshBackgroundSwitchAccess()
        guard needsBackgroundSwitchAccess else { return }
        backgroundAuthorizationTarget = target
    }
    func requestAccessibility() {
        guard let accessibility, !accessibility.isTrusted() else { return }
        PermissionIntro.backgroundAccessibility.acknowledge(in: accessibility.defaults)
        accessibility.request()
    }
    func finishBackgroundAuthorization(cancelled: Bool = false) {
        guard let target = backgroundAuthorizationTarget else { return }
        refreshBackgroundSwitchAccess()
        guard cancelled || backgroundSwitchAccessGranted else { return }
        if let defaults = accessibility?.defaults {
            PermissionIntro.backgroundAccessibility.acknowledge(in: defaults)
        }
        backgroundAuthorizationTarget = nil
        if !cancelled && target == .readSwitches && area == .background {
            requestBackgroundSwitches()
        }
    }
    func requestRegistrations() {
        guard canReadRegistrations, !loadingBackgroundSwitches else { return }
        Task {
            await loadRegistrations()
            await loadBackground()
            if let failure = registrationFailure, failure != .canceled {
                let detail = backgroundSnapshot == nil ? failure.localizedDescription
                    : [failure.localizedDescription, L10n.tr("本次更新失败，显示上次读取结果。")].joined(separator: "\n\n")
                actionIssue = ActionIssue(title: L10n.tr("无法读取后台信息"), detail: detail)
            }
        }
    }
    func loadRegistrations() async {
        // This read may present a system authorization dialog. It is initiated
        // only by an explicit action, and contains no rendered localized data.
        guard canReadRegistrations, modules.plan(.backgroundRecords, "read").first == "readRegistrations" else { return }
        let env = environment
        loading.insert("registrations")
        registrationFailure = nil
        defer { loading.remove("registrations") }
        do {
            let (snapshot, references) = try await Task.detached(priority: .userInitiated) {
                let snapshot = try BackgroundService(env).systemSnapshot()
                let references = BackgroundSwitchBackup.switchReferences(from: snapshot.registrations, environment: env)
                return (snapshot, references)
            }.value
            backgroundSwitchReferences = references
            backgroundSnapshot = snapshot
            rebuildBackgroundApplications()
            if let target = pendingRegistrationCheck, backgroundRecords(for: target).isEmpty {
                if (try? BackgroundService(env).rememberRegistrationCheck(nil)) != nil {
                    pendingRegistrationCheck = nil
                }
            }
        } catch {
            registrationFailure = error as? BackgroundReadFailure ?? .queryFailed
        }
    }

    func backgroundSwitches(for item: BackgroundApplication) -> [AppBackgroundSwitch] {
        backgroundSwitchesByRowID[item.id] ?? []
    }

    private func assignBackgroundSwitches() {
        backgroundSwitchesByRowID.removeAll()
        settingsOnlyBackgroundRows.removeAll()
        guard let observations = backgroundSwitchObservations else { return }

        var rowsByRecord: [String: Set<String>] = [:]
        for row in backgroundApplications {
            for record in row.registrations { rowsByRecord[record.id, default: []].insert(row.id) }
        }
        var referencesByLabel: [String: [BackgroundSwitchReference]] = [:]
        for reference in backgroundSwitchReferences {
            if let observation = reference.match(in: observations) {
                referencesByLabel[observation.label, default: []].append(reference)
            }
        }

        let controls = Dictionary(grouping: observations, by: \.label)
        for label in controls.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            guard let matches = controls[label], matches.count == 1, let observation = matches.first,
                  let isOn = observation.isOn else { continue }
            let references = referencesByLabel[label] ?? []
            let reference = references.count == 1 ? references.first : nil
            let owners = reference.flatMap { rowsByRecord[$0.id] } ?? []
            let rowID: String
            if owners.count == 1, let owner = owners.first {
                rowID = owner
            } else {
                let row = BackgroundApplication.systemSwitch(label: label)
                settingsOnlyBackgroundRows.append(row)
                rowID = row.id
            }
            let entry = AppBackgroundSwitch(reference: reference, label: label, isOn: isOn,
                                            canChange: reference?.canChange == true && observation.canChange)
            backgroundSwitchesByRowID[rowID, default: []].append(entry)
        }
    }

    func requestBackgroundSwitches() {
        guard canReadBackgroundSwitches, backgroundAuthorizationTarget == nil else { return }
        refreshBackgroundSwitchAccess()
        if needsBackgroundSwitchAccess {
            openBackgroundSwitchAuthorization(.readSwitches)
            return
        }
        Task { await loadBackgroundSwitches() }
    }

    func loadBackgroundSwitches() async {
        guard canReadBackgroundSwitches else { return }
        passiveBackgroundSwitchRead = nil
        loading.insert("backgroundSwitches")
        defer { loading.remove("backgroundSwitches") }
        if backgroundSnapshot == nil {
            await loadRegistrations()
        }
        let env = environment
        do {
            backgroundSwitchObservations = try await Task.detached(priority: .userInitiated) {
                if env.fixture { return try BackgroundService(env).fixtureBackgroundSwitches() }
                return try await SystemBackgroundSwitches.read()
            }.value
        } catch {
            backgroundSwitchObservations = nil
            refreshBackgroundSwitchAccess()
            if needsBackgroundSwitchAccess {
                openBackgroundSwitchAuthorization(.readSwitches)
            } else {
                actionIssue = ActionIssue(title: L10n.tr("无法读取后台开关"), detail: error.localizedDescription)
            }
        }
    }

    func refreshVisibleBackgroundSwitches() async {
        guard !environment.fixture, canReadBackgroundSwitches else { return }
        refreshBackgroundSwitchAccess()
        guard backgroundSwitchAccessGranted else { return }
        guard backgroundSnapshot != nil || backgroundSwitchObservations != nil,
              passiveBackgroundSwitchRead == nil else { return }
        let request = UUID()
        passiveBackgroundSwitchRead = request
        let visible = await Task.detached(priority: .utility) { SystemBackgroundSwitches.readVisible() }.value
        guard passiveBackgroundSwitchRead == request else { return }
        passiveBackgroundSwitchRead = nil
        if canReadBackgroundSwitches, let visible, visible != backgroundSwitchObservations {
            backgroundSwitchObservations = visible
        }
    }

    func setBackgroundSwitch(for applicationID: String, switchID: String, label: String, enabled: Bool) async {
        guard canReadBackgroundSwitches, let item = backgroundRow(applicationID),
              let entry = backgroundSwitches(for: item).first(where: { $0.id == switchID && $0.label == label }),
              let reference = entry.reference, entry.canChange, entry.isOn != enabled else { return }
        passiveBackgroundSwitchRead = nil
        isChangingBackgroundSwitch = true
        defer { isChangingBackgroundSwitch = false }
        let env = environment
        do {
            backgroundSwitchObservations = try await Task.detached(priority: .userInitiated) {
                let lease = try OperationLease(environment: env)
                defer { withExtendedLifetime(lease) {} }
                if env.fixture {
                    return try BackgroundService(env).setFixtureBackgroundSwitch(recordID: switchID, label: label, enabled: enabled)
                }
                return try await SystemBackgroundSwitches.set(enabled, reference: reference, label: label)
            }.value
            await loadBackground()
        } catch {
            backgroundSwitchObservations = nil
            actionIssue = ActionIssue(title: L10n.tr("无法更改后台开关"), detail: error.localizedDescription)
        }
    }

    private func rebuildBackgroundApplications() {
        let focusedID = focusedBackgroundApplication
        let previous = focusedID.flatMap(backgroundRow)
        backgroundApplications = BackgroundInventory.applications(
            files: background, snapshot: backgroundSnapshot, uid: environment.uid, home: environment.home,
            fileJobStates: backgroundFileJobs, runningExecutablePaths: runningExecutablePaths
        )
        if let focusedID {
            let selected = backgroundRow(focusedID) ?? previous.flatMap(replacementBackgroundRow)
            backgroundInspection = selected.map { .application($0.id) }
            selectedBackground.formIntersection(selected?.files.map(\.id) ?? [])
        }
    }

    private func replacementBackgroundRow(for previous: BackgroundApplication) -> BackgroundApplication? {
        let filePaths = Set(previous.files.map(\.path))
        let recordIDs = Set(previous.registrations.map(\.id))
        let matches = backgroundApplications.filter { item in
            item.files.contains { filePaths.contains($0.path) }
                || item.registrations.contains { recordIDs.contains($0.id) }
                || backgroundSwitches(for: item).contains { $0.label == previous.systemSwitchLabel }
        }
        return matches.count == 1 ? matches.first : nil
    }
    var visibleWordResults: WordResults? {
        appliedWordStores == browsingWordStores ? words : nil
    }
    func prepareWords() async {
        guard has(.inputWords) else { return }
        if stores.isEmpty || inputLoad != nil { await loadInput() }
        guard !Task.isCancelled, area == .input, route == .words else { return }
        await browse()
    }
    func browse(offset: Int = 0) async {
        guard modules.plan(.inputWords, "browse").first == "browseWords" else { return }
        let sources = browsingWordStores, query = wordQuery, env = environment, revision = languageRevision
        let id = UUID()
        lastSearchID = id
        selectedWords.removeAll()
        errors["words"] = nil
        if sources != appliedWordStores || sources.isEmpty { words = nil }
        guard !sources.isEmpty else { loading.remove("words"); return }
        loading.insert("words")
        let result = await Task.detached(priority: .userInitiated) {
            try InputMethodService(env).browse(sources, query: query, offset: offset)
        }.result
        guard id == lastSearchID else { return }
        loading.remove("words")
        guard sources == browsingWordStores, has(.inputWords) else { return }
        guard revision == languageRevision else { await browse(offset: offset); return }
        appliedWordStores = sources
        appliedWordQuery = query
        switch result {
        case .success(let page) where page.offset > 0 && page.entries.isEmpty:
            let pageSize = WordResults.pageSize
            let lastOffset = max(0, page.total - 1) / pageSize * pageSize
            await browse(offset: lastOffset)
        case .success(let page): words = page
        case .failure(let error): words = nil; errors["words"] = error.localizedDescription
        }
    }
    func snapshot(compare: Bool) async {
        guard !busy, !compare || baseline != nil,
              let mode = modules.plan(.fileComparison, "snapshot", ["compare": compare]).first else { return }
        let env = environment
        await read("snapshot", body: { InputMethodService(env).fingerprints() }) { values in
            if mode == "compare" { comparison = values }
            else { baseline = values; baselineDate = Date(); comparison = nil }
        }
    }
    func clearComparison() {
        guard !loading.contains("snapshot") else { return }
        baseline = nil
        baselineDate = nil
        comparison = nil
        errors["snapshot"] = nil
    }
    func queryAssociation(using query: ((String) throws -> AssociationInfo)? = nil) {
        guard modules.plan(.fileDefaults, "query").first == "queryDefault" else { return }
        do {
            let lookup = query ?? AssociationService.query
            selectAssociation(try lookup(fileExtension))
        } catch {
            association = nil
            application = nil
            errors["association"] = error.localizedDescription
        }
    }
    func selectAssociation(_ info: AssociationInfo) {
        fileExtension = info.fileExtension
        association = info
        application = info.current
        errors["association"] = nil
    }
    var canChangeDefaultApplication: Bool {
        guard !busy, has(.changeDefault), let info = association, let application else { return false }
        return AssociationService.normalize(fileExtension) == info.fileExtension && application.standardizedFileURL.path != info.current?.path
    }
    func requestAssociationChange() {
        guard canChangeDefaultApplication, let info = association, let application else { return }
        confirmation = .association(info, application)
    }
    func chooseApplication() {
        guard !busy, has(.changeDefault), association != nil else { return }
        let panel = NSOpenPanel(); panel.title = L10n.tr("选择默认打开应用"); panel.prompt = L10n.tr("选择")
        panel.allowedContentTypes = [.applicationBundle]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url, Bundle(url: url)?.bundleIdentifier != nil { application = url }
    }
    private func runMaintenance<T>(updating areas: Set<Area>, body: @escaping () async -> T, receive: @escaping (T) -> Void) {
        guard !busy else { return }
        maintenanceArea = area
        maintenanceResult = nil
        actionIssue = nil
        Task {
            defer { maintenanceArea = nil }
            let response = await Task.detached(priority: .userInitiated, operation: body).value
            if areas.contains(.background) { await loadBackground() }
            if areas.contains(.backups) { await loadRecords(superseding: true) }
            if areas.contains(.input) {
                words = nil
                selectedWords.removeAll()
                await loadInput()
                if area == .input && route == .words { await browse() }
            }
            if areas.contains(.associations) {
                if advanced != nil || route == .advanced || !has(.fileDefaults) { await loadAdvanced() }
                if openWith.catalog != nil && !environment.fixture { await loadAssociations(superseding: true) }
            }
            receive(response)
        }
    }

    private func perform(_ title: String, updating areas: Set<Area>, backupSystem: Bool = false,
                         onSuccess: ((MaintenanceOutcome) -> Void)? = nil, body: @escaping () async throws -> MaintenanceOutcome) {
        runMaintenance(updating: areas) {
            do { return .success(try await body()) }
            catch { return .failure(error) }
        } receive: { (response: Result<MaintenanceOutcome, Error>) in
            if case .success(let outcome) = response { onSuccess?(outcome) }
            self.reportMaintenanceResult(MaintenanceResult(title: title, steps: [.init(response, system: backupSystem)]))
        }
    }

    private func reportMaintenanceResult(_ result: MaintenanceResult) {
        maintenanceResult = result
        if result.needsAttention {
            actionIssue = ActionIssue(title: result.title, detail: result.detail, backups: result.backups)
        }
    }

    private func quarantineFiles(_ items: [BackgroundItem]) {
        guard canSelectQuarantine, !items.isEmpty, items.allSatisfy({ canIsolate($0) }) else { return }
        let system = items.filter(\.system), user = items.filter { !$0.system }
        let plan = modules.plan(.quarantine, "apply", ["system": !system.isEmpty, "user": !user.isEmpty])
        let batches = [(system: true, files: system, command: "quarantineSystem"),
                       (system: false, files: user, command: "quarantineUser")]
            .filter { !$0.files.isEmpty && plan.contains($0.command) }
        guard !batches.isEmpty else { return }
        let env = environment
        runMaintenance(updating: [.background, .backups]) {
            var results: [MaintenanceResult.Step] = []
            for batch in batches {
                let title = batch.system ? L10n.tr("系统文件") : L10n.tr("个人文件")
                if let previous = results.last, previous.status != .completed {
                    results.append(.init(title: title, status: .skipped))
                    continue
                }
                let outcome = Result {
                    if batch.system, !env.fixture {
                        return try PrivilegedClient.send(PrivilegedRequest(action: .quarantine, userID: env.uid, items: batch.files))
                    }
                    return try BackgroundService(env).quarantine(batch.files, system: batch.system)
                }
                results.append(.init(outcome, title: title, system: batch.system))
            }
            return results
        } receive: { steps in
            self.reportMaintenanceResult(MaintenanceResult(title: FeatureID.quarantine.title, steps: steps))
        }
    }

    private func resetBackgroundRecords(followUp: BackgroundRecordTarget?) {
        guard canResetRegistrations, modules.plan(.backgroundReset, "reset") == ["resetRegistrations"] else { return }
        let env = environment
        runMaintenance(updating: [.backups]) {
            var backupID: String?
            let service = BackgroundService(env)
            let response = Result {
                _ = try service.resetWithSwitchBackup(onBackup: { backupID = $0 }) {
                    try service.resetRegistrations()
                    return MaintenanceOutcome()
                }
                if let followUp {
                    do { try service.rememberRegistrationCheck(followUp) }
                    catch { return MaintenanceOutcome(warnings: [L10n.tr("无法保存重启后要核对的后台记录。")]) }
                }
                return MaintenanceOutcome()
            }
            return (response, backupID)
        } receive: { result in
            let (response, backupID) = result
            let backupTitle = L10n.tr("后台开关备份")
            let resetTitle = FeatureID.backgroundReset.title
            var steps: [MaintenanceResult.Step] = []
            if let backupID {
                steps.append(.init(title: backupTitle, status: .completed, backup: .init(id: backupID, system: false)))
                steps.append(.init(response, title: resetTitle))
            } else {
                steps.append(.init(response, title: backupTitle))
                steps.append(.init(title: resetTitle, status: .skipped))
            }
            var nextStep: String?
            if case .success = response {
                self.backgroundSnapshot = nil
                self.registrationFailure = nil
                if let followUp {
                    self.pendingRegistrationCheck = followUp
                    self.inspectBackground(.verification(followUp))
                }
                self.rebuildBackgroundApplications()
                nextStep = L10n.tr("重启 Mac 后重新读取后台记录，再通过这份备份恢复可匹配的开关。")
            }
            self.reportMaintenanceResult(MaintenanceResult(title: resetTitle, steps: steps, nextStep: nextStep))
        }
    }
    func execute(_ action: Confirmation) {
        confirmation = nil
        NSApp?.keyWindow?.makeFirstResponder(nil)
        let env = environment
        switch action {
        case .removeWiFi(let networks):
            editWiFi(.remove(networks))
        case .quarantine(let items):
            quarantineFiles(items)
        case .resetBackgroundRecords(let followUp):
            resetBackgroundRecords(followUp: followUp)
        case .clear(let ids):
            guard !ids.isEmpty, ids.isSubset(of: clearableStores),
                  modules.plan(.clearLearning, "clear").first == "backupAndClear" else { return }
            perform(FeatureID.clearLearning.title, updating: [.input, .backups]) { try InputMethodService(env).clear(ids) }
        case .restore(let record):
            guard canRestore(record) else { return }
            if record.kind == .backgroundSwitches {
                restoreBackgroundSwitches(record.id)
                return
            }
            let affected: Area = record.kind == .inputMethod ? .input : .background
            perform(L10n.tr("恢复"), updating: [.backups, affected], backupSystem: record.system) {
                if record.kind == .inputMethod { return try InputMethodService(env).restore(record.id) }
                if record.system && !env.fixture { return try PrivilegedClient.send(PrivilegedRequest(action: .restore, userID: env.uid, recordID: record.id)) }
                return try BackgroundService(env).restore(record.id, system: record.system)
            }
        case .recover(let record):
            perform(L10n.tr("恢复暂存原件"), updating: [.input, .backups]) { try InputMethodService(env).recoverInterrupted(record.id) }
        case .icons(let requested):
            guard let step = modules.plan(.iconRepair, "apply", ["rebuild": requested]).first else { return }
            let rebuild = step == "rebuildIcons"
            perform(rebuild ? L10n.tr("重建图标缓存") : L10n.tr("刷新图标与预览"), updating: [.associations]) {
                try AdvancedService(env).refreshIcons(rebuild: rebuild)
            }
        case .locking(let requested):
            guard let step = modules.plan(.associationLock, "apply", ["locked": requested]).first else { return }
            let locked = step == "lockAssociations"
            perform(FeatureID.associationLock.title, updating: [.associations]) {
                try AdvancedService(env).setLocked(locked)
                return MaintenanceOutcome()
            }
        case .restart(let selected):
            guard let family = modules.plan(.restartInput, "restart", ["family": selected]).first else { return }
            perform(FeatureID.restartInput.title, updating: [.input]) { try InputMethodService(env).restart(family: family) }
        case .association(let info, let app):
            guard canChangeDefaultApplication, association?.fileExtension == info.fileExtension,
                  association?.typeIdentifier == info.typeIdentifier, association?.current == info.current,
                  application == app, modules.plan(.changeDefault, "apply").first == "setDefault" else { return }
            perform(FeatureID.changeDefault.title, updating: [.associations]) {
                if !env.fixture { try await AssociationService.set(info, application: app) }
                return MaintenanceOutcome()
            }
            association = nil
            application = nil
        }
    }
    private func restoreBackgroundSwitches(_ id: String) {
        let env = environment
        if !env.fixture, !SystemBackgroundSwitches.authorized {
            openBackgroundSwitchAuthorization()
            return
        }
        perform(L10n.tr("恢复后台开关"), updating: [], onSuccess: { _ in
            self.backgroundSnapshot = nil
            self.registrationFailure = nil
            self.rebuildBackgroundApplications()
        }) {
            let lease = try OperationLease(environment: env)
            defer { withExtendedLifetime(lease) {} }
            let service = BackgroundService(env)
            let record = try BackupStore(env).load(id, system: false)
            guard let saved = record.backgroundSwitches else {
                throw MaintenanceFailure(L10n.tr("后台开关备份校验失败。"))
            }
            let plan = BackgroundSwitchBackup.restorePlan(saved: saved, records: try service.registrations(), environment: env)
            let notApplied: [String]
            if env.fixture {
                notApplied = try service.restoreFixtureSwitches(plan.targets)
            } else {
                notApplied = try await SystemBackgroundSwitches.restore(plan.targets)
            }
            let unavailable = Set(plan.unavailable + notApplied).sorted().joined(separator: ", ")
            return MaintenanceOutcome(warnings: unavailable.isEmpty ? [] : [L10n.tr("未恢复的后台开关：\(unavailable)")])
        }
    }
    func createBackup() {
        guard !busy, modules.plan(.createBackup, "create").first == "createInputBackup" else { return }
        let ids = backupSelection, env = environment
        composingBackup = false
        perform(L10n.tr("创建输入法备份"), updating: [.input, .backups], onSuccess: { outcome in
            guard self.area == .input, let id = outcome.recordID,
                  let record = self.records.first(where: { $0.id == id && !$0.system }) else { return }
            self.recordQuery = ""
            self.recordFilter = "all"
            self.go(.backups)
            self.focusedBackupRecord = record.selectionID
        }) { try InputMethodService(env).backup(ids) }
    }
    func setPreference(_ requested: String, _ enabled: Bool) {
        guard let key = modules.plan(.inputPreferences, "set", ["key": requested]).first else { return }
        let env = environment
        perform(FeatureID.inputPreferences.title, updating: [.input]) {
            try InputMethodService(env).setPreference(key, value: enabled)
            return MaintenanceOutcome()
        }
    }
    func canManage(_ ids: Set<StoreID>, clearing: Bool) -> Bool {
        guard !ids.isEmpty else { return false }
        let chosen = stores.filter { ids.contains($0.id) }
        guard chosen.count == ids.count else { return false }
        return modules.plan(clearing ? .clearLearning : .createBackup, "validate", ["states": chosen.map { $0.state.rawValue }]) == ["ready"]
    }
    func wordCopyText(_ selection: Set<WordEntry.ID>) -> String {
        guard appliedWordStores == browsingWordStores else { return "" }
        let rows = (words?.entries ?? []).filter { selection.contains($0.id) }.map { ["text": $0.text, "reading": $0.reading] }
        return modules.plan(.inputWords, "copy", ["entries": rows]).joined(separator: "\n")
    }
    func copyWords(_ selection: Set<WordEntry.ID>) {
        let value = wordCopyText(selection)
        guard !value.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
    var canReloadCurrentList: Bool {
        guard !busy else { return false }
        if route == .words { return !loading.contains("input") && !loading.contains("words") }
        guard route == nil else { return false }
        switch area {
        case .background: return (has(.backgroundFiles) || has(.backgroundRecords)) && !loading.contains("background")
        case .wifi: return !loading.contains("wifi")
        case .backups: return !loading.contains("records")
        case .associations: return has(.fileDefaults) && !loading.contains("associations")
        case .input: return false
        }
    }
    func reloadCurrentList() async {
        guard canReloadCurrentList else { return }
        if route == .words {
            await loadInput()
            await browse()
            return
        }
        switch area {
        case .background: await loadBackground()
        case .wifi: await loadWiFi()
        case .backups: await loadRecords()
        case .associations: await loadAssociations()
        case .input: break
        }
    }
}

enum PrivilegedClient {
    private static var executable: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MacPrefHelper") }
    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }
    static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func send(_ request: PrivilegedRequest) throws -> MaintenanceOutcome {
        guard isAvailable else { throw MaintenanceFailure(L10n.tr("系统维护组件缺失，请重新安装 MacPref。")) }
        let encoded = try JSONEncoder().encode(request).base64EncodedString()
        let command = shellQuote(executable.path) + " " + shellQuote(encoded)
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"" + quoted + "\" with administrator privileges"
        let result = try Command.run("/usr/bin/osascript", ["-e", source], timeout: 180)
        guard result.status == 0 else {
            if result.error.contains("(-128)") { throw CancellationError() }
            throw MaintenanceFailure(L10n.tr("管理员操作未完成：") + result.error)
        }
        guard let data = result.output.data(using: .utf8) else { throw MaintenanceFailure(L10n.tr("维护组件响应无效。")) }
        let response = try JSONDecoder().decode(PrivilegedResponse.self, from: data)
        guard let outcome = response.outcome else { throw MaintenanceFailure(response.error ?? L10n.tr("维护操作未完成。")) }
        return outcome
    }
}

@MainActor
func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
@MainActor
func openLoginItemsSettings() {
    SMAppService.openSystemSettingsLoginItems()
}
@MainActor
private func openWiFiSettings() {
    openSystemSettings("com.apple.wifi-settings-extension")
}
@MainActor
func openFullDiskAccessSettings() {
    openSystemSettings("com.apple.preference.security?Privacy_AllFiles")
}
@MainActor
func openLocationServicesSettings() {
    openSystemSettings("com.apple.preference.security?Privacy_LocationServices")
}
@MainActor
func openAccessibilitySettings() {
    openSystemSettings("com.apple.preference.security?Privacy_Accessibility")
}
@MainActor
private func openSystemSettings(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
}
