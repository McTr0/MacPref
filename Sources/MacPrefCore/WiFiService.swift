import CoreWLAN
import Foundation
import ObjectiveC
import Security
import SecurityFoundation

public struct SavedWiFiNetwork: Codable, Equatable, Identifiable {
    public let interfaceName: String
    public let ssid: Data
    public let name: String
    public let security: Int
    public var autoJoin: Bool?
    public let supportsAutoJoin: Bool
    public let managed: Bool?
    public let isCurrent: Bool
    // Profiles without an SSID remain visible, but cannot be submitted for edits.
    public let unidentifiedIndex: Int?
    public var id: String { interfaceName + ":" + ssid.base64EncodedString() + ":" + String(security) + (unidentifiedIndex.map { ":unknown-\($0)" } ?? "") }
    public var canRemoveFromList: Bool { managed == false && unidentifiedIndex == nil && (1...32).contains(ssid.count) }
    public var canChangeAutoJoin: Bool { canRemoveFromList && supportsAutoJoin && autoJoin != nil }
    public var securityTitle: String {
        guard let type = CWSecurity(rawValue: security) else { return L10n.tr("安全类型未知") }
        switch type {
        case .none: return L10n.tr("开放网络")
        case .WEP, .dynamicWEP: return "WEP"
        case .wpaPersonal: return "WPA Personal"
        case .wpaPersonalMixed: return "WPA/WPA2 Personal"
        case .wpa2Personal: return "WPA2 Personal"
        case .personal: return L10n.tr("个人网络")
        case .wpaEnterprise: return "WPA Enterprise"
        case .wpaEnterpriseMixed: return "WPA/WPA2 Enterprise"
        case .wpa2Enterprise: return "WPA2 Enterprise"
        case .enterprise: return L10n.tr("企业网络")
        case .wpa3Personal: return "WPA3 Personal"
        case .wpa3Enterprise: return "WPA3 Enterprise"
        case .wpa3Transition: return "WPA2/WPA3 Personal"
        case .OWE: return "OWE"
        case .oweTransition: return "OWE Transition"
        default: return L10n.tr("安全类型未知")
        }
    }
    public init(interfaceName: String, ssid: Data, name: String, security: Int, autoJoin: Bool?, supportsAutoJoin: Bool = true, managed: Bool? = false, isCurrent: Bool = false, unidentifiedIndex: Int? = nil) {
        self.interfaceName = interfaceName; self.ssid = ssid; self.name = name; self.security = security
        self.autoJoin = autoJoin; self.supportsAutoJoin = supportsAutoJoin; self.managed = managed; self.isCurrent = isCurrent; self.unidentifiedIndex = unidentifiedIndex
    }

    fileprivate static func removalIDs(_ targets: [Self], in networks: [Self]) throws -> Set<ID> {
        guard let first = targets.first, targets.allSatisfy({ $0.interfaceName == first.interfaceName }) else {
            throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。"))
        }
        let profiles = Dictionary(grouping: networks, by: \.id)
        var ids = Set<ID>()
        for target in targets {
            guard ids.insert(target.id).inserted, let matches = profiles[target.id], matches.count == 1,
                  let current = matches.first, target.isCurrent || !current.isCurrent else {
                throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。"))
            }
            guard target.canRemoveFromList, current.canRemoveFromList else {
                throw MaintenanceFailure(L10n.tr("此网络无法从列表移除。"))
            }
        }
        return ids
    }
}

public struct WiFiInterfaceStatus: Codable, Equatable {
    public let name: String
    public let powerOn: Bool
    public init(name: String, powerOn: Bool) { self.name = name; self.powerOn = powerOn }
}

public struct WiFiSnapshot: Codable, Equatable {
    public var networks: [SavedWiFiNetwork]
    public let interfaces: [WiFiInterfaceStatus]
    public var capturedAt: Date
    public var networkIdentitiesUnavailable: Bool { !networks.isEmpty && networks.allSatisfy { $0.ssid.isEmpty } }
    public init(networks: [SavedWiFiNetwork], interfaces: [WiFiInterfaceStatus], capturedAt: Date = Date()) {
        self.networks = networks; self.interfaces = interfaces; self.capturedAt = capturedAt
    }
}

struct WiFiAutoJoinChange {
    let network: SavedWiFiNetwork
    let enabled: Bool

    func target(in snapshot: WiFiSnapshot) throws -> SavedWiFiNetwork {
        let matches = snapshot.networks.filter { $0.id == network.id }
        guard matches.count == 1, let current = matches.first else { throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。")) }
        guard current.canChangeAutoJoin, network.canChangeAutoJoin else { throw MaintenanceFailure(L10n.tr("此网络的自动加入由系统或描述文件管理，请在 Wi-Fi 设置中查看。")) }
        guard current.autoJoin == network.autoJoin else { throw MaintenanceFailure(L10n.tr("此热点的自动加入设置已变化，请刷新后重试。")) }
        return current
    }
}

protocol WiFiBackend {
    func read() throws -> WiFiSnapshot
    // Obtain authorization once. Each invocation commits one interface's configuration.
    func authorizedWriter() throws -> ([WiFiAutoJoinChange]) throws -> Void
    func authorizedRemover() throws -> ([SavedWiFiNetwork]) throws -> Void
}

public struct WiFiEditResult {
    public fileprivate(set) var snapshot: WiFiSnapshot?
    // Only profiles verified after a successful commit can become an undo entry.
    public fileprivate(set) var changed: [SavedWiFiNetwork] = []
    public fileprivate(set) var removedIDs = Set<SavedWiFiNetwork.ID>()
    public fileprivate(set) var skippedUndoIDs: Set<String> = []
    public fileprivate(set) var warnings: [String] = []
}

public struct WiFiService {
    private let backend: any WiFiBackend
    public init(_ environment: MaintenanceEnvironment) {
        backend = environment.fixture ? FixtureWiFiBackend(environment: environment) : CoreWLANWiFiBackend()
    }
    init(backend: any WiFiBackend) { self.backend = backend }

    public func snapshot() throws -> WiFiSnapshot {
        var value = try backend.read()
        value.networks.sort {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        return value
    }

    public func setAutoJoin(_ networks: [SavedWiFiNetwork], enabled: Bool) throws -> WiFiEditResult {
        try edit(networks.map { WiFiAutoJoinChange(network: $0, enabled: enabled) }, undo: false)
    }

    public func undoAutoJoin(_ verified: [SavedWiFiNetwork]) throws -> WiFiEditResult {
        let changes = try verified.map { network in
            guard let previousWrite = network.autoJoin else { throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。")) }
            return WiFiAutoJoinChange(network: network, enabled: !previousWrite)
        }
        return try edit(changes, undo: true)
    }

    public func removeSavedNetwork(_ network: SavedWiFiNetwork) throws -> WiFiEditResult {
        try removeSavedNetworks([network])
    }

    public func removeSavedNetworks(_ targets: [SavedWiFiNetwork]) throws -> WiFiEditResult {
        let before = try snapshot()
        var result = WiFiEditResult(snapshot: before)
        guard !targets.isEmpty else { return result }
        let groups = Dictionary(grouping: targets, by: \.interfaceName)
        // Reject the full batch before requesting authorization or making any changes.
        for (name, group) in groups {
            guard before.interfaces.contains(where: { $0.name == name }) else {
                throw MaintenanceFailure(L10n.tr("Wi-Fi 接口已不可用，请刷新后重试。"))
            }
            _ = try SavedWiFiNetwork.removalIDs(group, in: before.networks)
        }
        let remove = try backend.authorizedRemover()
        for name in groups.keys.sorted() {
            guard let group = groups[name] else { continue }
            do {
                try remove(group)
                let after = try snapshot()
                result.snapshot = after
                var unverified = [String]()
                for target in group {
                    let redacted = { (profile: SavedWiFiNetwork) in
                        profile.interfaceName == name && profile.security == target.security && profile.ssid.isEmpty
                    }
                    if after.interfaces.contains(where: { $0.name == name }),
                       !after.networks.contains(where: { $0.id == target.id }),
                       after.networks.filter(redacted).count <= before.networks.filter(redacted).count {
                        result.removedIDs.insert(target.id)
                    } else { unverified.append(target.name) }
                }
                if !unverified.isEmpty {
                    throw MaintenanceFailure(L10n.tr("未能确认“\(unverified.joined(separator: ", "))”已移除。"))
                }
            } catch {
                guard !result.removedIDs.isEmpty else { throw error }
                result.snapshot = try? snapshot()
                result.warnings.append(L10n.tr("已确认移除 \(result.removedIDs.count) 个热点，共 \(targets.count) 个。"))
                result.warnings.append(name + " · " + error.localizedDescription)
                break
            }
        }
        return result
    }

    private func edit(_ changes: [WiFiAutoJoinChange], undo: Bool) throws -> WiFiEditResult {
        let initial = try snapshot()
        var result = WiFiEditResult(snapshot: initial)
        guard Set(changes.map { $0.network.id }).count == changes.count else {
            throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。"))
        }
        var pending: [WiFiAutoJoinChange] = []
        for change in changes {
            do {
                let current = try change.target(in: initial)
                if current.autoJoin != change.enabled { pending.append(change) }
            } catch {
                let detail = change.network.name + " · " + error.localizedDescription
                guard undo else { throw MaintenanceFailure(detail) }
                result.skippedUndoIDs.insert(change.network.id)
                result.warnings.append(detail)
            }
        }
        guard !pending.isEmpty else { return result }
        let write = try backend.authorizedWriter()
        let groups = Dictionary(grouping: pending, by: { $0.network.interfaceName })
        for name in groups.keys.sorted() {
            guard let group = groups[name] else { continue }
            do {
                try write(group)
            } catch {
                result.warnings.append(name + " · " + error.localizedDescription)
                result.snapshot = try? snapshot()
                break
            }
            do {
                let after = try snapshot()
                result.snapshot = after
                var unverified: [String] = []
                for change in group {
                    let matches = after.networks.filter { $0.id == change.network.id }
                    if matches.count == 1, let network = matches.first, network.autoJoin == change.enabled {
                        result.changed.append(network)
                    } else {
                        unverified.append(change.network.name)
                    }
                }
                if !unverified.isEmpty {
                    result.warnings.append(L10n.tr("未能确认以下热点的自动加入状态：\(unverified.joined(separator: ", "))"))
                    break
                }
            } catch {
                result.snapshot = nil
                result.warnings.append(L10n.tr("更改已提交，但尚未确认自动加入状态。请刷新列表核对。") + "\n" + error.localizedDescription)
                break
            }
        }
        return result
    }
}

// CoreWLAN exposes remembered profiles and authorized configuration commits,
// but not the per-profile auto-join flag in its public Swift interface. Keep
// these two runtime selectors isolated and check their ABI before calling them.
// Unsupported OS versions stay read-only; never rewrite Wi-Fi preference files.
enum WiFiProfileAccess {
    private static let getter = NSSelectorFromString("disabled")
    private static let setter = NSSelectorFromString("setDisabled:")
    private static func method(_ object: NSObject, _ selector: Selector, arguments: UInt32, result: Set<String>) -> Method? {
        guard object.responds(to: selector), let cls = object_getClass(object), let method = class_getInstanceMethod(cls, selector), method_getNumberOfArguments(method) == arguments else { return nil }
        let type = method_copyReturnType(method)
        defer { free(type) }
        return result.contains(String(cString: type)) ? method : nil
    }
    static func autoJoin(_ profile: CWNetworkProfile) -> Bool? {
        guard let method = method(profile, getter, arguments: 2, result: ["c", "B"]) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> ObjCBool
        return !unsafeBitCast(method_getImplementation(method), to: Getter.self)(profile, getter).boolValue
    }
    static func supportsChange(_ profile: CWNetworkProfile) -> Bool {
        guard autoJoin(profile) != nil, let copy = profile.mutableCopy() as? CWMutableNetworkProfile,
              let method = method(copy, setter, arguments: 3, result: ["v"]), let type = method_copyArgumentType(method, 2) else { return false }
        defer { free(type) }
        return ["c", "B"].contains(String(cString: type))
    }
    static func setAutoJoin(_ enabled: Bool, on profile: CWMutableNetworkProfile) throws {
        guard supportsChange(profile), let method = method(profile, setter, arguments: 3, result: ["v"]) else { throw MaintenanceFailure(L10n.tr("此系统暂不支持在应用内修改自动加入，请使用 Wi-Fi 设置。")) }
        typealias Setter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(profile, setter, ObjCBool(!enabled))
        guard autoJoin(profile) == enabled else { throw MaintenanceFailure(L10n.tr("无法准备自动加入设置，未提交更改。")) }
    }
    static func managed(_ profile: CWNetworkProfile) -> Bool? {
        let selector = NSSelectorFromString("payloadUUID")
        guard method(profile, selector, arguments: 2, result: ["@"]) != nil else { return nil }
        guard let value = profile.perform(selector)?.takeUnretainedValue() else { return false }
        guard let uuid = value as? String else { return nil }
        return !uuid.isEmpty
    }
    static func network(_ profile: CWNetworkProfile, interface: String, currentSSID: Data?, index: Int) -> SavedWiFiNetwork {
        let ssid = profile.ssidData ?? Data()
        return SavedWiFiNetwork(interfaceName: interface, ssid: ssid, name: profile.ssid ?? L10n.tr("未命名的已存网络"), security: profile.security.rawValue,
                                autoJoin: autoJoin(profile), supportsAutoJoin: supportsChange(profile), managed: managed(profile),
                                isCurrent: !ssid.isEmpty && currentSSID == ssid, unidentifiedIndex: ssid.isEmpty ? index : nil)
    }

    private static func profiles(in configuration: CWConfiguration) throws -> [CWNetworkProfile] {
        guard let profiles = configuration.networkProfiles.array as? [CWNetworkProfile] else {
            throw MaintenanceFailure(L10n.tr("系统的已存网络格式无法识别。"))
        }
        return profiles
    }

    static func editing(_ configuration: CWConfiguration, interface: String, changes: [WiFiAutoJoinChange]) throws -> CWMutableConfiguration {
        let originals = try profiles(in: configuration)
        let networks = originals.enumerated().map { network($0.element, interface: interface, currentSSID: nil, index: $0.offset) }
        let current = WiFiSnapshot(networks: networks, interfaces: [])
        var desired: [String: Bool] = [:]
        for change in changes {
            let target = try change.target(in: current)
            desired[target.id] = change.enabled
        }
        let profiles = try zip(originals, networks).map { profile, network -> CWNetworkProfile in
            guard let enabled = desired[network.id] else { return profile }
            guard let copy = profile.mutableCopy() as? CWMutableNetworkProfile else { throw MaintenanceFailure(L10n.tr("无法准备自动加入设置，未提交更改。")) }
            try setAutoJoin(enabled, on: copy)
            return copy
        }
        return try replacingProfiles(in: configuration, with: profiles)
    }

    static func removing(_ targets: [SavedWiFiNetwork], from configuration: CWConfiguration, currentSSID: Data? = nil) throws -> CWMutableConfiguration {
        guard let first = targets.first else { throw MaintenanceFailure(L10n.tr("此网络无法从列表移除。")) }
        let originals = try profiles(in: configuration)
        let networks = originals.enumerated().map {
            network($0.element, interface: first.interfaceName, currentSSID: currentSSID, index: $0.offset)
        }
        let ids = try SavedWiFiNetwork.removalIDs(targets, in: networks)
        let remaining = originals.indices.compactMap { ids.contains(networks[$0].id) ? nil : originals[$0] }
        return try replacingProfiles(in: configuration, with: remaining)
    }

    private static func replacingProfiles(in configuration: CWConfiguration, with profiles: [CWNetworkProfile]) throws -> CWMutableConfiguration {
        let updated = CWMutableConfiguration(configuration: configuration)
        updated.networkProfiles = NSOrderedSet(array: profiles)
        let updatedProfiles = try self.profiles(in: updated)
        guard updatedProfiles.count == profiles.count,
              zip(updatedProfiles, profiles).allSatisfy({ $0.ssidData == $1.ssidData && $0.security == $1.security }) else {
            throw MaintenanceFailure(L10n.tr("无法更新已存网络列表。"))
        }
        return updated
    }
}

private struct CoreWLANWiFiBackend: WiFiBackend {
    func read() throws -> WiFiSnapshot {
        var networks: [SavedWiFiNetwork] = [], statuses: [WiFiInterfaceStatus] = []
        for interface in CWWiFiClient.shared().interfaces() ?? [] {
            guard let name = interface.interfaceName, let configuration = interface.configuration() else { throw MaintenanceFailure(L10n.tr("未能读取已存 Wi-Fi 网络，请重试或在系统设置中检查权限。")) }
            statuses.append(WiFiInterfaceStatus(name: name, powerOn: interface.powerOn()))
            let currentSSID = interface.ssidData()
            for (index, value) in configuration.networkProfiles.enumerated() {
                guard let profile = value as? CWNetworkProfile else { throw MaintenanceFailure(L10n.tr("系统的已存网络格式无法识别。")) }
                networks.append(WiFiProfileAccess.network(profile, interface: name, currentSSID: currentSSID, index: index))
            }
        }
        return WiFiSnapshot(networks: networks, interfaces: statuses)
    }
    func authorizedWriter() throws -> ([WiFiAutoJoinChange]) throws -> Void {
        let authorization = try networkAuthorization()
        return { changes in
            guard let name = changes.first?.network.interfaceName else { return }
            try commit(on: name, authorization: authorization) {
                try WiFiProfileAccess.editing($0, interface: name, changes: changes)
            }
        }
    }

    func authorizedRemover() throws -> ([SavedWiFiNetwork]) throws -> Void {
        let authorization = try networkAuthorization()
        return { targets in
            guard let name = targets.first?.interfaceName else { return }
            try commit(on: name, authorization: authorization) { configuration in
                let current = CWWiFiClient.shared().interface(withName: name)?.ssidData()
                return try WiFiProfileAccess.removing(targets, from: configuration, currentSSID: current)
            }
        }
    }

    private func networkAuthorization() throws -> SFAuthorization {
        guard let authorization = SFAuthorization() else { throw MaintenanceFailure(L10n.tr("无法请求网络设置授权，请在 Wi-Fi 设置中管理。")) }
        do { try authorization.obtain(withRight: "system.preferences.network", flags: [.interactionAllowed, .extendRights]) }
        catch {
            let error = error as NSError
            if error.code == Int(errAuthorizationCanceled) { throw CancellationError() }
            throw error
        }
        return authorization
    }

    private func commit(on name: String, authorization: SFAuthorization, update: (CWConfiguration) throws -> CWMutableConfiguration) throws {
        guard let interface = CWWiFiClient.shared().interface(withName: name), let configuration = interface.configuration() else {
            throw MaintenanceFailure(L10n.tr("Wi-Fi 接口已不可用，请刷新后重试。"))
        }
        let updated = try update(configuration)
        try interface.commitConfiguration(updated, authorization: authorization)
    }
}

private struct FixtureWiFiBackend: WiFiBackend {
    let environment: MaintenanceEnvironment
    private var url: URL { environment.home.appendingPathComponent("wifi-networks.json") }
    func read() throws -> WiFiSnapshot {
        try FileSafety.noLinks(url)
        guard FileSafety.exists(url) else { return WiFiSnapshot(networks: [], interfaces: [WiFiInterfaceStatus(name: "en0", powerOn: true)]) }
        _ = try FileSafety.identity(url)
        var value = try JSONDecoder().decode(WiFiSnapshot.self, from: Data(contentsOf: url))
        value.capturedAt = Date()
        return value
    }
    func authorizedWriter() throws -> ([WiFiAutoJoinChange]) throws -> Void {
        return { changes in
            var value = try read()
            for change in changes {
                let target = try change.target(in: value)
                guard let index = value.networks.firstIndex(where: { $0.id == target.id }) else { throw MaintenanceFailure(L10n.tr("热点列表已变化，请刷新后重试。")) }
                value.networks[index].autoJoin = change.enabled
            }
            try FileSafety.atomicWrite(JSONEncoder().encode(value), to: url)
        }
    }

    func authorizedRemover() throws -> ([SavedWiFiNetwork]) throws -> Void {
        return { targets in
            var value = try read()
            let ids = try SavedWiFiNetwork.removalIDs(targets, in: value.networks)
            value.networks.removeAll { ids.contains($0.id) }
            try FileSafety.atomicWrite(JSONEncoder().encode(value), to: url)
        }
    }
}
