import Foundation
import MacPrefCore

struct BackgroundComponent: Identifiable {
    let id: String
    let title: String
    let role: String?
    let runtime: BackgroundRuntime?
    var executable: String? = nil
    var switches: [AppBackgroundSwitch] = []
}

extension BackgroundApplication {
    var isApplicationGroup: Bool { application != nil || registrations.contains { $0.kind == "app" } }

    var listTitle: String {
        guard !isApplicationGroup, !isDeveloperRecord, let service = services.first else { return name }
        return service.runtimeIdentifier ?? name
    }

    func ownsApplicationSwitch(_ entry: AppBackgroundSwitch) -> Bool {
        if let application { return entry.reference?.representsApplication(at: application) == true }
        return isApplicationGroup && entry.reference?.isApplicationSwitch == true
    }

    func components(with switches: [AppBackgroundSwitch]) -> [BackgroundComponent] {
        var components: [BackgroundComponent] = []
        var remaining = switches
        func takeSwitches(where matches: (AppBackgroundSwitch) -> Bool) -> [AppBackgroundSwitch] {
            let entries = remaining.filter(matches)
            remaining.removeAll(where: matches)
            return entries
        }

        let groupsApplication = isApplicationGroup
        if groupsApplication {
            components.append(BackgroundComponent(
                id: id + ":main", title: mainRuntimeIdentifier ?? name, role: L10n.tr("主程序"),
                runtime: mainProcessState, executable: mainExecutable, switches: takeSwitches(where: ownsApplicationSwitch)
            ))
        } else if isDeveloperRecord || systemSwitchLabel != nil {
            return [BackgroundComponent(id: id, title: listTitle,
                                        role: isDeveloperRecord ? L10n.tr("开发者") : L10n.tr("系统设置"),
                                        runtime: nil, switches: switches)]
        }

        let runningRegistrations = Dictionary(uniqueKeysWithValues: runningRegisteredHelpers.map { ($0.executable, $0.registration) })
        let loginExecutables = Set(runningLoginItems)
        var runningExecutables = loginExecutables.union(runningRegistrations.keys)
        for service in services where !hasEmptyConfiguration {
            guard !groupsApplication || [.agent, .daemon, .helper, .loginItem].contains(service.kind) else { continue }
            let recordIDs = Set(service.registrations.map(\.id))
            let executable = (service.files.compactMap(\.program) + service.registrations.map(\.program))
                .first(where: { $0.hasPrefix("/") })
            let running = runningExecutables.sorted().first { path in
                runningRegistrations[path].map { recordIDs.contains($0.id) } == true || path == executable
            }
            let runtime = service.runtime == .noService && running != nil ? .running : service.runtime
            if runtime == .running, let running { runningExecutables.remove(running) }
            let entries = takeSwitches { recordIDs.contains($0.id) }
            let title = service.runtimeIdentifier ?? service.name
            components.append(BackgroundComponent(
                id: service.id, title: title, role: service.scopeTitle,
                runtime: runtime == .noService ? nil : runtime, executable: running ?? executable, switches: entries
            ))
        }

        for path in runningExecutables.sorted() {
            let process = runtimeComponent(at: path)
            let record = runningRegistrations[path]
            let entries = record.map { record in takeSwitches { $0.reference?.id == record.id } } ?? []
            components.append(BackgroundComponent(
                id: "process:" + path, title: record?.runtimeIdentifier ?? process.identifier ?? process.name,
                role: loginExecutables.contains(path) ? L10n.tr("登录助手") : L10n.tr("辅助程序"),
                runtime: .running, executable: path, switches: entries
            ))
        }

        for entry in remaining {
            let record = registrations.first { $0.id == entry.reference?.id }
            components.append(BackgroundComponent(
                id: "switch:" + entry.id, title: record?.runtimeIdentifier ?? entry.label,
                role: record?.categoryTitle, runtime: nil, switches: [entry]
            ))
        }
        return components
    }

    private var mainRuntimeIdentifier: String? {
        if let application, let identifier = Bundle(path: application)?.bundleIdentifier { return identifier }
        let candidates = Set(registrations.filter { $0.kind == "app" }.compactMap(\.runtimeIdentifier))
        return candidates.count == 1 ? candidates.first : nil
    }
}

extension BackgroundServiceEntry {
    var runtimeIdentifier: String? {
        files.first(where: { !$0.label.isEmpty })?.label
            ?? registrations.compactMap(\.runtimeIdentifier).first
            ?? files.compactMap(\.program).lazy.filter { $0.hasPrefix("/") }
                .compactMap { runtimeComponent(at: $0).identifier }.first
    }

    var scopeTitle: String {
        let scope = system.map { $0 ? L10n.tr("所有用户") : L10n.tr("当前用户") }
        return [kind.title, scope].compactMap { $0 }.joined(separator: " · ")
    }
}

extension Registration {
    var runtimeIdentifier: String? {
        if let serviceLabel, !serviceLabel.isEmpty { return serviceLabel }
        if !bundleIdentifier.isEmpty { return bundleIdentifier }
        let parts = identifier.split(separator: ".", maxSplits: 1)
        let label = parts.count == 2 && Int(parts[0]) != nil ? String(parts[1]) : identifier
        return isServiceIdentifier(label) ? label : nil
    }
}

private func isServiceIdentifier(_ name: String) -> Bool {
    let parts = name.split(separator: ".")
    return parts.count >= 3 && parts.allSatisfy {
        $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

private func runtimeComponent(at path: String) -> (name: String, identifier: String?) {
    var url = URL(fileURLWithPath: path)
    let filename = url.lastPathComponent
    while url.path != "/" {
        if url.pathExtension.lowercased() == "app" {
            let bundle = Bundle(url: url)
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? url.deletingPathExtension().lastPathComponent
            return (name, bundle?.bundleIdentifier)
        }
        url.deleteLastPathComponent()
    }
    return (filename, isServiceIdentifier(filename) ? filename : nil)
}
