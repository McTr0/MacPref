import Foundation

public struct BackgroundSwitchState: Codable, Equatable, Identifiable {
    fileprivate struct Subject: Codable, Hashable {
        let kind: String
        let identifier: String
        let path: String?
    }
    fileprivate struct Identity: Codable, Hashable {
        let uid: Int
        let subject: Subject
    }

    public let id: String
    public let name: String
    public let isOn: Bool?
    fileprivate let identity: Identity?
    fileprivate let labels: Set<String>
    fileprivate let managed: Bool
    fileprivate let activity: Bool
}

public struct BackgroundSwitchRestorePlan {
    public struct Target {
        public let name: String
        public let labels: Set<String>
        public let isOn: Bool
        let recordID: String
        let useEnabledFlag: Bool
    }

    public let targets: [Target]
    public let unavailable: [String]
}

public struct BackgroundSwitchObservation: Equatable {
    public let label: String
    public let isOn: Bool?
    public let canChange: Bool

    public init(label: String, isOn: Bool?, canChange: Bool) {
        self.label = label
        self.isOn = isOn
        self.canChange = canChange
    }
}

public struct BackgroundSwitchReference: Identifiable {
    fileprivate let state: BackgroundSwitchState
    fileprivate let installedApplicationPath: String?
    public let labels: Set<String>
    public var id: String { state.id }
    public var canChange: Bool { !state.managed }
    public var isApplicationSwitch: Bool { installedApplicationPath != nil }

    public func representsApplication(at path: String) -> Bool {
        guard isApplicationSwitch else { return false }
        return installedApplicationPath == path || state.identity?.subject.path == path
    }

    public func match(in observations: [BackgroundSwitchObservation]) -> BackgroundSwitchObservation? {
        let matches = observations.filter { labels.contains($0.label) }
        guard matches.count == 1, let control = matches.first, control.isOn != nil else { return nil }
        return control
    }

    fileprivate var fixtureObservation: BackgroundSwitchObservation? {
        guard let label = labels.contains(state.name) ? state.name : labels.sorted().first else { return nil }
        return BackgroundSwitchObservation(label: label, isOn: state.isOn, canChange: canChange)
    }
}

public enum BackgroundSwitchBackup {
    public static func states(from records: [Registration], environment: MaintenanceEnvironment) -> [BackgroundSwitchState] {
        let records = BackgroundInventory.relevant(records, uid: environment.uid)
        let apps = Dictionary(grouping: records.filter { $0.kind == "app" && !$0.identifier.isEmpty }, by: \.identifier)
        return records.compactMap { record in
            guard let permission = record.backgroundPermission else { return nil }
            let isActivity = record.serviceKind == .activity
            let parents = isActivity ? (apps[record.parentIdentifier] ?? []).filter { $0.uid == record.uid } : []
            let owner = parents.count == 1 ? parents[0] : record
            let path = BackgroundInventory.localPath(owner.path, recordUID: owner.uid, uid: environment.uid, home: environment.home)
            let identifier = owner.identifier.isEmpty ? owner.bundleIdentifier : owner.identifier
            let name = owner.name.isEmpty ? identifier : owner.name
            var labels = Set([name].filter { !$0.isEmpty })
            if let path, path.lowercased().hasSuffix(".app") {
                let bundle = URL(fileURLWithPath: path)
                labels.insert(bundle.lastPathComponent)
                labels.insert(bundle.deletingPathExtension().lastPathComponent)
            }
            let identity: BackgroundSwitchState.Identity?
            if let uid = owner.uid, !identifier.isEmpty, identifier != "Unknown Developer",
               path != nil || owner.kind == "developer" {
                identity = .init(uid: uid, subject: .init(kind: owner.kind, identifier: identifier, path: path))
            } else {
                identity = nil
            }
            let isOn = permission == .unknown ? nil : permission == .allowed
            return BackgroundSwitchState(
                id: record.id, name: name.isEmpty ? record.categoryTitle : name, isOn: isOn, identity: identity,
                labels: labels, managed: [record, owner].contains { $0.category.lowercased().hasPrefix("managed ") },
                activity: isActivity
            )
        }.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func rows(in states: [BackgroundSwitchState]) -> [BackgroundSwitchState] {
        groups(states).flatMap { preferred($0) }.sorted {
            $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func switchReferences(from records: [Registration], environment: MaintenanceEnvironment) -> [BackgroundSwitchReference] {
        var appsByPath: [String: [BackgroundSwitchState]] = [:]
        var candidates: [(scoped: [BackgroundSwitchState], appPath: String?, labels: Set<String>)] = []
        for group in groups(states(from: records, environment: environment)) {
            let scoped = preferred(group)
            if let subject = scoped.first?.identity?.subject, subject.kind == "app",
               let path = installedAppPath(for: subject) {
                appsByPath[path, default: []].append(contentsOf: group)
            } else {
                candidates.append((scoped, nil, Set(scoped.flatMap(\.labels))))
            }
        }
        for (path, states) in appsByPath {
            // Registrations may name either the bundle or its enclosing installation folder.
            let scoped = preferred(states).sorted { $0.id < $1.id }
            let labels = applicationLabels(at: path, registered: Set(states.flatMap(\.labels)))
            candidates.append((scoped, path, labels))
        }
        var counts: [String: Int] = [:]
        for group in candidates {
            for label in group.labels { counts[label, default: 0] += 1 }
        }
        return candidates.compactMap { candidate in
            guard let state = candidate.scoped.first(where: \.managed) ?? candidate.scoped.first,
                  let identity = state.identity else { return nil }
            if identity.subject.kind == "app" {
                guard candidate.appPath != nil else { return nil }
            } else {
                guard candidate.scoped.count == 1,
                      identity.subject.path.map({ FileManager.default.fileExists(atPath: $0) }) != false else { return nil }
            }
            let labels = candidate.labels.filter { counts[$0] == 1 }
            return labels.isEmpty ? nil : BackgroundSwitchReference(state: state, installedApplicationPath: candidate.appPath, labels: labels)
        }
    }

    private static func installedAppPath(for subject: BackgroundSwitchState.Subject) -> String? {
        guard let path = subject.path else { return nil }
        let url = URL(fileURLWithPath: path)
        let manager = FileManager.default
        if url.pathExtension.lowercased() == "app", manager.fileExists(atPath: path) { return path }

        let parts = subject.identifier.split(separator: ".", maxSplits: 1)
        let bundleID = parts.count == 2 && Int(parts[0]) != nil ? String(parts[1]) : subject.identifier
        let folder = url.pathExtension.lowercased() == "app" ? url.deletingLastPathComponent() : url
        guard let children = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return nil }
        let apps = children.filter {
            $0.pathExtension.lowercased() == "app" && Bundle(url: $0)?.bundleIdentifier == bundleID
        }
        return apps.count == 1 ? apps.first?.path : nil
    }

    private static func applicationLabels(at path: String, registered: Set<String>) -> Set<String> {
        let url = URL(fileURLWithPath: path)
        let filename = url.deletingPathExtension().lastPathComponent
        var names = registered.union([filename])
        if let bundle = Bundle(url: url) {
            names.formUnion(["CFBundleDisplayName", "CFBundleName"].compactMap {
                bundle.object(forInfoDictionaryKey: $0) as? String
            })
        }
        // Some launch records use a versioned installation folder as the app name.
        let folder = url.deletingLastPathComponent().lastPathComponent
        let prefix = filename + " "
        if folder.hasPrefix(prefix) {
            let version = folder.dropFirst(prefix.count)
            if version.first?.isNumber == true, version.allSatisfy({ $0.isNumber || $0 == "." }) {
                names.insert(folder)
            }
        }
        var labels: Set<String> = []
        for name in names where !name.isEmpty {
            labels.insert(name)
            if name.lowercased().hasSuffix(".app") {
                labels.insert(String(name.dropLast(4)))
            } else {
                labels.insert(name + ".app")
            }
        }
        return labels
    }

    public static func restorePlan(
        saved: [BackgroundSwitchState], records: [Registration], environment: MaintenanceEnvironment
    ) -> BackgroundSwitchRestorePlan {
        let current = groups(states(from: records, environment: environment)).map(preferred)
        let byIdentity = Dictionary(uniqueKeysWithValues: current.compactMap { group in
            group.first?.identity.map { ($0, group) }
        })
        let labelCounts = labelCounts(in: current)
        var targets: [BackgroundSwitchRestorePlan.Target] = []
        var unavailable: [String] = []
        for group in groups(saved).map(preferred) {
            guard let original = group.first, group.count == 1, let isOn = original.isOn,
                  !original.managed, let identity = original.identity,
                  let matches = byIdentity[identity], matches.count == 1, let match = matches.first,
                  !match.managed, match.isOn != nil,
                  identity.subject.path.map({ FileManager.default.fileExists(atPath: $0) }) != false else {
                unavailable.append(contentsOf: group.map(\.name))
                continue
            }
            let labels = match.labels.filter { labelCounts[$0] == 1 }
            guard !labels.isEmpty else { unavailable.append(original.name); continue }
            targets.append(.init(name: match.name, labels: labels, isOn: isOn, recordID: match.id, useEnabledFlag: identity.subject.kind == "developer"))
        }
        return .init(targets: targets, unavailable: unavailable)
    }

    private static func labelCounts(in groups: [[BackgroundSwitchState]]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for group in groups {
            for label in Set(group.flatMap(\.labels)) { counts[label, default: 0] += 1 }
        }
        return counts
    }

    private static func groups(_ states: [BackgroundSwitchState]) -> [[BackgroundSwitchState]] {
        let identified = states.filter { $0.identity != nil }
        return Array(Dictionary(grouping: identified, by: { $0.identity?.subject }).values)
            + states.filter { $0.identity == nil }.map { [$0] }
    }

    private static func preferred(_ states: [BackgroundSwitchState]) -> [BackgroundSwitchState] {
        // Shared records can also appear under the signed-in user. Keep the user's switch.
        let scopes = states.compactMap { $0.identity?.uid }
        let preferredScope = scopes.first { $0 > 0 } ?? (scopes.contains(-2) ? -2 : scopes.first)
        let scoped = states.filter { $0.identity?.uid == preferredScope }
        let activity = scoped.filter(\.activity)
        return activity.isEmpty ? scoped : activity
    }
}

extension BackgroundService {
    public func fixtureBackgroundSwitches() throws -> [BackgroundSwitchObservation] {
        guard environment.fixture else { throw BackgroundReadFailure.queryFailed }
        return BackgroundSwitchBackup.switchReferences(from: try registrations(), environment: environment)
            .compactMap(\.fixtureObservation)
    }

    public func setFixtureBackgroundSwitch(recordID: String, label: String, enabled: Bool) throws -> [BackgroundSwitchObservation] {
        guard environment.fixture else { throw BackgroundReadFailure.queryFailed }
        let records = try registrations()
        let references = BackgroundSwitchBackup.switchReferences(from: records, environment: environment)
        guard let reference = references.first(where: { $0.id == recordID }), reference.canChange,
              let observation = reference.match(in: references.compactMap(\.fixtureObservation)), observation.label == label else {
            throw MaintenanceFailure(L10n.tr("无法确认对应的后台开关。"))
        }
        let target = BackgroundSwitchRestorePlan.Target(name: reference.state.name, labels: reference.labels, isOn: enabled,
                                                        recordID: reference.id, useEnabledFlag: reference.state.identity?.subject.kind == "developer")
        guard try restoreFixtureSwitches([target]).isEmpty else {
            throw MaintenanceFailure(L10n.tr("无法确认后台开关已更改。"))
        }
        let snapshot = try fixtureBackgroundSwitches()
        guard reference.match(in: snapshot)?.isOn == enabled else {
            throw MaintenanceFailure(L10n.tr("无法确认后台开关已更改。"))
        }
        return snapshot
    }

    public func resetWithSwitchBackup(onBackup: ((String) -> Void)? = nil,
                                      _ reset: () throws -> MaintenanceOutcome) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment)
        defer { withExtendedLifetime(lease) {} }
        let states = BackgroundSwitchBackup.states(from: try registrations(), environment: environment)
        var backup = BackupRecord(kind: .backgroundSwitches, system: false, owner: environment.uid, reason: "beforeBackgroundReset")
        backup.backgroundSwitches = states
        backup.phase = .complete
        let store = BackupStore(environment)
        _ = try store.create(backup)
        guard try store.load(backup.id, system: false).backgroundSwitches == states else {
            throw MaintenanceFailure(L10n.tr("后台开关备份校验失败。"))
        }
        onBackup?(backup.id)
        let outcome = try reset()
        return MaintenanceOutcome(recordID: backup.id, warnings: outcome.warnings)
    }

    public func restoreFixtureSwitches(_ targets: [BackgroundSwitchRestorePlan.Target]) throws -> [String] {
        guard environment.fixture else { throw MaintenanceFailure(L10n.tr("测试环境缺少有效标记。")) }
        guard !targets.isEmpty else { return [] }
        let byRecord = Dictionary(uniqueKeysWithValues: targets.map { ($0.recordID, $0) })
        let records = try registrations()
        var output = ""
        var verified = Set<String>()
        for (uid, entries) in Dictionary(grouping: records, by: \.uid) {
            output += "Records for UID \(uid.map(String.init) ?? "unspecified") : synthetic\nItems:\n"
            for (index, record) in entries.enumerated() {
                let rawID = record.id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? record.id
                var status = record.status
                if let target = byRecord[record.id] {
                    var flags = record.disposition
                    let pair = target.useEnabledFlag ? ("enabled", "disabled") : ("allowed", "disallowed")
                    flags.remove(pair.0)
                    flags.remove(pair.1)
                    flags.insert(target.isOn ? pair.0 : pair.1)
                    status = "[" + flags.sorted().joined(separator: ", ") + "]"
                    verified.insert(record.id)
                }
                output += """
                #\(index + 1):
                UUID: \(rawID)
                Name: \(record.name)
                Type: \(record.category)
                Disposition: \(status)
                Identifier: \(record.identifier)
                Parent Identifier: \(record.parentIdentifier)
                Bundle Identifier: \(record.bundleIdentifier)
                Developer Name: \(record.developer)
                URL: \(record.path)
                Executable Path: \(record.program)
                Last Use: \(record.lastUse?.ISO8601Format() ?? "")
                \n
                """
            }
        }
        try FileSafety.atomicWrite(Data(output.utf8), to: environment.home.appendingPathComponent("background-registrations.txt"))
        return targets.filter { !verified.contains($0.recordID) }.map(\.name)
    }
}
