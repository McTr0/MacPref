import AppKit
import Darwin
import Foundation

struct InventoryJoin {
    let files: [BackgroundItem]
    let snapshot: BackgroundSystemSnapshot?
    let uid: UInt32
    let home: URL
    let fileJobStates: [String: BackgroundRuntime]
    let runningExecutablePaths: Set<String>?

    private struct RegisteredEntry {
        let record: Registration
        let app: Registration?
        let appPath: String?
        let location: String?
        let executable: String?

        var serviceKey: ServiceKey {
            if let location, URL(fileURLWithPath: location).pathExtension == "plist",
               let label = record.serviceLabel, !label.isEmpty {
                let user = record.serviceKind == .daemon ? nil : record.uid
                return .configuration(location, label, record.serviceKind, user, appPath ?? app?.id)
            }
            return .registration(record.id)
        }
    }

    private enum ServiceKey: Hashable {
        case configuration(String, String, BackgroundKind, Int?, String?)
        case registration(String)
    }

    private struct ApplicationReference: Hashable {
        let id: String
        let path: String?

        init(path: String) {
            id = "app:" + path
            self.path = path
        }

        init(id: String) {
            self.id = id
            path = nil
        }
    }

    private struct ResolvedService {
        let service: BackgroundServiceEntry
        let appPath: String?
        let appRecords: [Registration]

        var application: ApplicationReference {
            if let appPath { return .init(path: appPath) }
            if let app = appRecords.first { return .init(id: "system:" + app.id) }
            if let identifier = service.registrations.first?.developerIdentifier { return .init(id: "developer:" + identifier) }
            return .init(id: service.id)
        }
    }

    func applications() -> [BackgroundApplication] {
        let records = BackgroundInventory.relevant(snapshot?.registrations ?? [], uid: uid)
        let byIdentifier = Dictionary(grouping: records.filter { !$0.identifier.isEmpty }, by: \.identifier)
        let fileGroups = filesByService()
        let registered = Dictionary(grouping: registeredEntries(records, byIdentifier: byIdentifier), by: \.serviceKey).values
            .map { $0.sorted { $0.record.id < $1.record.id } }
        let byPath = Dictionary(uniqueKeysWithValues: fileGroups.indices.map { (fileGroups[$0][0].path, $0) })
        var candidates: [Int: [Int]] = [:]
        for (index, entries) in registered.enumerated() {
            if let match = matchingFile(for: entries[0], fileGroups: fileGroups, byPath: byPath) {
                candidates[match, default: []].append(index)
            }
        }

        var resolved: [ResolvedService] = []
        var attached = Set<Int>()
        for (index, group) in fileGroups.enumerated() {
            // Several distinct registrations naming one file are ambiguous.
            // Keep the file and those registrations independently visible.
            if let matches = candidates[index], matches.count == 1 {
                attached.insert(matches[0])
                resolved.append(service(files: group, entries: registered[matches[0]]))
            } else {
                resolved.append(service(files: group, entries: []))
            }
        }
        for (index, entries) in registered.enumerated() where !attached.contains(index) {
            resolved.append(service(files: [], entries: entries))
        }
        let additional = applicationRecords(records, byIdentifier: byIdentifier, services: resolved)
        let runningHelpers = runningRegisteredHelpers(records, byIdentifier: byIdentifier)
        let groups = Dictionary(grouping: resolved, by: \.application)
        return Set(groups.keys).union(additional.keys).map { reference in
            summarize(id: reference.id, path: reference.path, group: groups[reference] ?? [],
                      additionalRecords: additional[reference] ?? [], runningHelpers: runningHelpers[reference] ?? [])
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private func filesByService() -> [[BackgroundItem]] {
        let configurations = files.filter { $0.kind != .helper }
        let helpers = files.filter { $0.kind == .helper }
        let helpersByPath = Dictionary(uniqueKeysWithValues: helpers.map { ($0.path, $0) })
        let helperReferences = configurations.compactMap { configuration -> (String, BackgroundItem)? in
            guard let executable = filePath(configuration.program ?? ""),
                  let helper = helper(forExecutable: executable, in: helpersByPath) else { return nil }
            return (configuration.path, helper)
        }
        let helperByConfiguration = Dictionary(uniqueKeysWithValues: helperReferences)
        let referencesByHelper = Dictionary(grouping: helperByConfiguration.values, by: \.path)
        var paired = Set<String>()
        var groups = configurations.map { configuration -> [BackgroundItem] in
            guard let helper = helperByConfiguration[configuration.path],
                  referencesByHelper[helper.path]?.count == 1 else { return [configuration] }
            paired.insert(helper.path)
            return [configuration, helper]
        }
        groups.append(contentsOf: helpers.filter { !paired.contains($0.path) }.map { [$0] })
        return groups
    }

    private func helper(forExecutable executable: String, in helpers: [String: BackgroundItem]) -> BackgroundItem? {
        if let helper = helpers[executable] { return helper }
        let executableDirectory = URL(fileURLWithPath: executable).deletingLastPathComponent()
        let contents = executableDirectory.deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard executableDirectory.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              bundle.pathExtension.lowercased() == "bundle",
              let helper = helpers[bundle.path],
              let info = try? FileSafety.info(bundle), info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return helper
    }

    private func registeredEntries(_ records: [Registration], byIdentifier: [String: [Registration]]) -> [RegisteredEntry] {
        func bundlePath(_ app: Registration) -> String? {
            filePath(app.path, recordUID: app.uid).flatMap(BackgroundInventory.enclosingApp)
        }
        func localAppRecord(_ app: Registration) -> Registration {
            guard app.uid != Int(uid), !app.identifier.isEmpty else { return app }
            let local = (byIdentifier[app.identifier] ?? []).filter { $0.kind == "app" && $0.uid == Int(uid) }
            guard local.count == 1, let currentPath = bundlePath(local[0]) else { return app }
            if let sharedPath = bundlePath(app), sharedPath != currentPath { return app }
            return local[0]
        }
        let registeredParents = Set(records.filter(\.isBackground).map(\.parentIdentifier))
        let visible = records.filter { record in
            if record.isBackground { return true }
            if record.kind == "app" {
                if record.registeredEnabled == true { return true }
                guard record.uid == Int(uid) else { return false }
                if record.permission == .blocked { return true }
                return !registeredParents.contains(record.identifier)
                    && bundlePath(record).map(isMissingLocalPath) == true
            }
            return record.kind == "developer" && record.uid == Int(uid) && !record.name.isEmpty
                && record.name != "Unknown Developer" && record.identifier != "Unknown Developer"
        }
        return visible.map { record in
            var container = record
            var seen = Set([record.id])
            while container.kind != "app", let next = parent(of: container, in: byIdentifier, containersOnly: true),
                  seen.insert(next.id).inserted {
                container = next
            }
            let app = container.kind == "app" ? localAppRecord(container) : nil
            let parentPath = app.flatMap(bundlePath)
            let location = filePath(record.path, recordUID: record.uid, parent: parentPath)
            let executable = filePath(record.program, recordUID: record.uid, parent: parentPath)
            let path = parentPath ?? location.flatMap(BackgroundInventory.enclosingApp) ?? executable.flatMap(BackgroundInventory.enclosingApp)
            return RegisteredEntry(record: record, app: app, appPath: path, location: location, executable: executable)
        }
    }

    private func parent(of record: Registration, in byIdentifier: [String: [Registration]], containersOnly: Bool) -> Registration? {
        let candidates = (byIdentifier[record.parentIdentifier] ?? []).filter {
            $0.identifier != "Unknown Developer" && (!containersOnly || $0.isContainer)
        }
        return scopedRecord(candidates, preferring: record.uid)
    }

    private func runningRegisteredHelpers(
        _ records: [Registration], byIdentifier: [String: [Registration]]
    ) -> [ApplicationReference: [BackgroundHelperProcess]] {
        guard let runningExecutablePaths, !runningExecutablePaths.isEmpty else { return [:] }
        var helpers: [ApplicationReference: [String: BackgroundHelperProcess]] = [:]
        var embeddedOwners: [String: [Registration]] = [:]
        for app in records where app.kind == "app" {
            for identifier in Set(app.embeddedItemIdentifiers) { embeddedOwners[identifier, default: []].append(app) }
        }
        func declaredParent(of record: Registration) -> Registration? {
            if record.parentIdentifier.isEmpty {
                guard byIdentifier[record.identifier]?.filter({ $0.uid == record.uid }).count == 1 else { return nil }
                return scopedRecord(embeddedOwners[record.identifier] ?? [], preferring: record.uid)
            }
            return parent(of: record, in: byIdentifier, containersOnly: false)
        }
        let candidates = records.filter { $0.isBackground || $0.kind == "app" }.sorted {
            if ($0.uid == Int(uid)) != ($1.uid == Int(uid)) { return $0.uid == Int(uid) }
            return $0.id < $1.id
        }
        for record in candidates {
            var seen = Set([record.id])
            var child = record
            while let owner = declaredParent(of: child),
                  owner.kind != "developer", seen.insert(owner.id).inserted {
                if owner.kind != "app" {
                    child = owner
                    continue
                }
                guard let appPath = filePath(owner.path, recordUID: owner.uid).flatMap(BackgroundInventory.enclosingApp),
                      Bundle(path: appPath)?.bundleIdentifier != nil,
                      let executable = registeredHelperExecutable(record, ownerPath: appPath),
                      runningExecutablePaths.contains(executable) else { break }
                let app = ApplicationReference(path: appPath)
                if helpers[app, default: [:]][executable] == nil {
                    helpers[app, default: [:]][executable] = BackgroundHelperProcess(executable: executable, registration: record)
                }
                break
            }
        }
        return helpers.mapValues { $0.values.sorted { $0.executable < $1.executable } }
    }

    private func registeredHelperExecutable(_ record: Registration, ownerPath: String) -> String? {
        let owner = URL(fileURLWithPath: ownerPath).resolvingSymlinksInPath().path
        let paths = [record.program, record.path].compactMap { value -> (app: String, location: String)? in
            guard let source = filePath(value, recordUID: record.uid, parent: ownerPath) else { return nil }
            let path = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
            return BackgroundInventory.enclosingApp(path).map { ($0, path) }
        }
        let applications = Set(paths.map(\.app))
        guard applications.count == 1, let app = applications.first, app != owner,
              let bundle = Bundle(path: app),
              let executable = bundle.executableURL?.resolvingSymlinksInPath().path,
              paths.contains(where: { $0.location == app || $0.location == executable }) else { return nil }
        if record.kind == "app", !record.bundleIdentifier.isEmpty, record.bundleIdentifier != bundle.bundleIdentifier { return nil }
        return executable
    }

    private func scopedRecord(_ candidates: [Registration], preferring preferred: Int?) -> Registration? {
        // Shared entries can have both a system and a current-user parent.
        for scope in [preferred, Int(uid), -2, 0, nil] {
            let scoped = candidates.filter { $0.uid == scope }
            if !scoped.isEmpty { return scoped.count == 1 ? scoped[0] : nil }
        }
        return nil
    }

    private func applicationRecords(
        _ records: [Registration], byIdentifier: [String: [Registration]], services: [ResolvedService]
    ) -> [ApplicationReference: [Registration]] {
        var applicationsByRecord: [String: Set<ApplicationReference>] = [:]
        for service in services {
            for record in service.appRecords + service.service.registrations {
                applicationsByRecord[record.id, default: []].insert(service.application)
            }
        }
        let remaining = records.filter { applicationsByRecord[$0.id] == nil }
        guard !remaining.isEmpty else { return [:] }

        var bundlePaths: [String: Set<String>] = [:]
        for record in records where record.kind == "app" {
            guard let identifier = bundleIdentifier(for: record) else { continue }
            bundlePaths[identifier, default: []].formUnion(applicationPaths(in: record))
        }
        for path in Set(services.compactMap(\.appPath)) {
            if let identifier = Bundle(url: URL(fileURLWithPath: path))?.bundleIdentifier {
                bundlePaths[identifier, default: []].insert(path)
            }
        }

        var installedPaths: [String: Set<String>] = [:]
        func uniqueBundlePath(for record: Registration) -> String? {
            guard let identifier = bundleIdentifier(for: record) else { return nil }
            if installedPaths[identifier] == nil {
                installedPaths[identifier] = Set(NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier).compactMap { url in
                    guard Bundle(url: url)?.bundleIdentifier == identifier else { return nil }
                    return BackgroundInventory.enclosingApp(url.path)
                })
            }
            let paths = bundlePaths[identifier, default: []].union(installedPaths[identifier, default: []])
            return paths.count == 1 ? paths.first : nil
        }

        func application(for record: Registration) -> ApplicationReference? {
            if record.kind == "developer" {
                return record.developerIdentifier.map { .init(id: "developer:" + $0) }
            }
            var owner: Registration? = record
            var seen = Set<String>()
            while let candidate = owner, candidate.kind != "developer", seen.insert(candidate.id).inserted {
                let paths = applicationPaths(in: candidate)
                if !paths.isEmpty {
                    return paths.count == 1 ? paths.first.map(ApplicationReference.init(path:)) : nil
                }
                if let references = applicationsByRecord[candidate.id] {
                    return references.count == 1 ? references.first : nil
                }
                if candidate.kind == "app", let declared = uniqueBundlePath(for: candidate) {
                    return .init(path: declared)
                }
                owner = parent(of: candidate, in: byIdentifier, containersOnly: false)
            }
            return uniqueBundlePath(for: record).map(ApplicationReference.init(path:))
        }

        var result: [ApplicationReference: [Registration]] = [:]
        for record in remaining {
            if let reference = application(for: record) {
                result[reference, default: []].append(record)
            }
        }
        return result
    }

    private func applicationPaths(in record: Registration) -> Set<String> {
        Set([record.path, record.program].compactMap {
            filePath($0, recordUID: record.uid).flatMap(BackgroundInventory.enclosingApp)
        })
    }

    private func bundleIdentifier(for record: Registration) -> String? {
        if !record.bundleIdentifier.isEmpty { return record.bundleIdentifier }
        guard record.kind == "app", !record.identifier.isEmpty else { return nil }
        let components = record.identifier.split(separator: ".", maxSplits: 1)
        return components.count == 2 && Int(components[0]) != nil ? String(components[1]) : record.identifier
    }

    private func matchingFile(for entry: RegisteredEntry, fileGroups: [[BackgroundItem]], byPath: [String: Int]) -> Int? {
        let kind = entry.record.serviceKind
        guard kind == .agent || kind == .daemon else { return nil }
        func compatible(_ file: BackgroundItem) -> Bool {
            guard file.kind == kind else { return false }
            return file.system || entry.record.uid == nil || entry.record.uid == Int(uid)
        }
        if let location = entry.location, let index = byPath[location], compatible(fileGroups[index][0]) {
            return index
        }
        // When the registration names a different configuration, a shared
        // executable or label does not identify the file.
        if let location = entry.location, URL(fileURLWithPath: location).pathExtension == "plist" { return nil }
        guard let executable = entry.executable ?? entry.location, let label = entry.record.serviceLabel else { return nil }
        let matches = fileGroups.indices.filter { index in
            let primary = fileGroups[index][0]
            if kind == .daemon, primary.kind == .helper {
                return primary.path == executable && URL(fileURLWithPath: primary.path).lastPathComponent == label
            }
            return compatible(primary) && primary.label == label && filePath(primary.program ?? "") == executable
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func service(files: [BackgroundItem], entries: [RegisteredEntry]) -> ResolvedService {
        let file = files.first
        let registered = entries.first
        let records = entries.map(\.record)
        let kind = registered?.record.serviceKind ?? file?.kind ?? .unknown
        let name = file.map(serviceName) ?? records.first?.displayTitle
        let domainJobs = kind == .daemon ? snapshot?.systemJobs : snapshot?.userJobs
        let jobs = records.compactMap(\.serviceLabel).map { label -> BackgroundRuntime in
            guard let running = domainJobs?[label] else { return .unknown }
            return running ? .running : .stopped
        }
        let fallbackRuntime: BackgroundRuntime
        if jobs.isEmpty, let file, file.kind != .helper, file.state != .emptyConfiguration {
            fallbackRuntime = .unknown
        } else {
            fallbackRuntime = .combining(jobs)
        }
        // An app record can include foreground use. A login item can open a
        // foreground app, too. Neither date represents background activity.
        let activity = kind == .app || kind == .loginItem ? nil : mostRecentActivity(in: records)
        let id = file.map { "files:" + $0.path } ?? "system:" + (registered?.record.id ?? "")
        var missingPaths: [String: Set<String>] = [:]
        for entry in entries {
            let paths = [entry.location, entry.executable].compactMap { $0 }.filter(isMissingLocalPath)
            if !paths.isEmpty { missingPaths[entry.record.id, default: []].formUnion(paths) }
        }
        let permissionRecords = records.filter { $0.backgroundPermission != nil }
        let localPermissions = permissionRecords.filter { $0.uid == Int(uid) }
        let permissions = localPermissions.isEmpty ? permissionRecords : localPermissions
        let row = BackgroundServiceEntry(
            id: id, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.tr("未命名项目"), kind: kind,
            system: file?.system ?? (kind == .daemon ? true : registered?.record.uid.map { $0 == -2 || $0 == 0 }),
            files: files, registrations: records, permissionRecords: permissions,
            lastActivityRecord: activity,
            runtime: file.flatMap { fileJobStates[$0.path] } ?? fallbackRuntime,
            missingRegistrationPaths: missingPaths.mapValues { $0.sorted() }
        )
        let owner = registered?.appPath ?? files.compactMap(\.application).first.flatMap(BackgroundInventory.enclosingApp)
        return ResolvedService(service: row, appPath: owner, appRecords: entries.compactMap(\.app))
    }

    private func serviceName(_ file: BackgroundItem) -> String {
        guard let program = file.program, program.hasPrefix("/") else { return file.name }
        return URL(fileURLWithPath: program).lastPathComponent
    }

    private func mostRecentActivity(in records: [Registration]) -> Registration? {
        guard let limit = snapshot?.capturedAt.addingTimeInterval(300) else { return nil }
        return records.compactMap { record -> (Date, Registration)? in
            guard let date = record.lastUse, date <= limit else { return nil }
            return (date, record)
        }.max { ($0.0, $0.1.id) < ($1.0, $1.1.id) }?.1
    }

    private func summarize(
        id: String, path: String?, group: [ResolvedService], additionalRecords: [Registration],
        runningHelpers: [BackgroundHelperProcess]
    ) -> BackgroundApplication {
        var seen = Set<String>()
        let containers = (group.flatMap(\.appRecords) + additionalRecords).sorted { lhs, rhs in
            if (lhs.uid == Int(uid)) != (rhs.uid == Int(uid)) { return lhs.uid == Int(uid) }
            return lhs.id < rhs.id
        }.filter { seen.insert($0.id).inserted }
        let services = group.map(\.service).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let background = services.filter(\.hasBackgroundPermissionRecords)
        let registeredIDs = Set(services.flatMap(\.registrations).map(\.id))
        let developerRecord = services.lazy.flatMap(\.registrations).first { $0.kind == "developer" }
            ?? containers.first { $0.kind == "developer" }
        let name = path.flatMap(BackgroundAppOwnership.displayName)
            ?? containers.first(where: { $0.kind == "app" && !$0.name.isEmpty })?.name
            ?? path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
            ?? developerRecord?.displayTitle
            ?? services.first?.name ?? L10n.tr("未命名项目")
        let missingApplicationPath = path.flatMap { isMissingLocalPath($0) ? $0 : nil }
        let missing = missingApplicationPath != nil
            || services.contains { !$0.missingRegistrationPaths.isEmpty }
            || services.contains { $0.files.contains { $0.state == .missing } }
        let residue: BackgroundResidue? = missing
            ? (services.allSatisfy { $0.files.isEmpty } ? .registrationOnly : .files)
            : nil
        let appURL = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let mainExecutable = appURL.flatMap { Bundle(url: $0)?.executableURL?.resolvingSymlinksInPath().path }
        let mainProcessState: BackgroundRuntime? = appURL.map { _ in
            guard let mainExecutable, let runningExecutablePaths else { return .unknown }
            return runningExecutablePaths.contains(mainExecutable) ? .running : .notObserved
        }
        let runningLoginItems: [String]
        if let appURL, let runningExecutablePaths {
            runningLoginItems = BackgroundAppOwnership.runningLoginItems(in: appURL, executablePaths: runningExecutablePaths)
        } else {
            runningLoginItems = []
        }
        var runtime = BackgroundRuntime.combining(services.map(\.runtime))
        if mainProcessState == .running || !runningLoginItems.isEmpty || !runningHelpers.isEmpty {
            runtime = .running
        } else if runtime == .noService, mainExecutable != nil, let mainProcessState {
            runtime = mainProcessState
        }

        // Current-user settings take precedence for the same app registration.
        let currentAppIdentifiers = Set(background.flatMap(\.registrations).filter {
            $0.kind == "app" && $0.uid == Int(uid) && !$0.identifier.isEmpty
        }.map(\.identifier))
        let permissions = background.filter { service in
            service.kind != .app || !service.registrations.allSatisfy {
                $0.uid != Int(uid) && currentAppIdentifiers.contains($0.identifier)
            }
        }.flatMap(\.permissionRecords)
        return BackgroundApplication(
            id: id, name: name, systemSwitchLabel: nil, application: path,
            developer: (containers + services.flatMap(\.registrations)).first(where: { !$0.developer.isEmpty })?.developer ?? "",
            services: services, appRecords: containers.filter { !registeredIDs.contains($0.id) },
            permission: .combining(permissions.compactMap(\.backgroundPermission)), permissionRecords: permissions,
            lastActivityRecord: mostRecentActivity(in: services.compactMap(\.lastActivityRecord)),
            runtime: runtime,
            mainExecutable: mainExecutable, mainProcessState: mainProcessState,
            runningLoginItems: runningLoginItems,
            runningRegisteredHelpers: runningHelpers,
            missingApplicationPath: missingApplicationPath, residue: residue
        )
    }

    private func isMissingLocalPath(_ path: String) -> Bool {
        guard path.hasPrefix("/Applications/") || path.hasPrefix("/Library/") || path.hasPrefix(home.path + "/") else { return false }
        do {
            _ = try FileSafety.info(URL(fileURLWithPath: path))
            return false
        } catch let error as NSError {
            return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
        }
    }

    private func filePath(_ value: String, recordUID: Int? = nil, parent: String? = nil) -> String? {
        BackgroundInventory.localPath(value, recordUID: recordUID, uid: uid, home: home, parent: parent)
    }
}
