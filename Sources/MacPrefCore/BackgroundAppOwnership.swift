import Foundation

struct BackgroundAppOwnership {
    let environment: MaintenanceEnvironment

    init(_ environment: MaintenanceEnvironment) { self.environment = environment }

    func assignLegacyOwners(to files: [BackgroundItem]) -> [BackgroundItem] {
        let helpers = Dictionary(grouping: files.filter {
            $0.kind == .helper && $0.system && $0.identity != nil
        }, by: { URL(fileURLWithPath: $0.path).lastPathComponent })
        guard !helpers.isEmpty else { return files }
        var owners: [String: Set<String>] = [:]
        for app in installedApps() {
            guard let bundle = Bundle(url: app), bundle.bundleIdentifier != nil,
                  let declared = bundle.object(forInfoDictionaryKey: "SMPrivilegedExecutables") as? [String: String] else { continue }
            for (label, requirement) in declared where !requirement.isEmpty {
                guard let candidates = helpers[label] else { continue }
                let embedded = app.appendingPathComponent("Contents/Library/LaunchServices").appendingPathComponent(label)
                guard let digest = try? FileSafety.digest(embedded) else { continue }
                for helper in candidates where helper.identity?.digest == digest {
                    owners[helper.path, default: []].insert(app.path)
                }
            }
        }
        return files.map { file in
            guard let matches = owners[file.path], matches.count == 1, let owner = matches.first else { return file }
            return BackgroundItem(path: file.path, name: file.name, label: file.label, category: file.category,
                                  system: file.system, program: file.program, application: owner, state: file.state,
                                  explanation: file.explanation, identity: file.identity)
        }
    }

    private func installedApps() -> [URL] {
        let roots = [
            environment.home.appendingPathComponent("Applications"),
            environment.fixture ? environment.library.deletingLastPathComponent().appendingPathComponent("Applications")
                                : URL(fileURLWithPath: "/Applications")
        ]
        let manager = FileManager.default
        return roots.flatMap { root -> [URL] in
            guard let contents = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
            var bundles: [URL] = []
            for case let url as URL in contents where url.pathExtension.lowercased() == "app" {
                contents.skipDescendants()
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                bundles.append(url)
            }
            return bundles
        }
    }

    static func displayName(at path: String) -> String? {
        guard let bundle = Bundle(url: URL(fileURLWithPath: path)), bundle.bundleIdentifier != nil else { return nil }
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = bundle.object(forInfoDictionaryKey: key) as? String, !value.isEmpty { return value }
        }
        return nil
    }

    static func runningLoginItems(in app: URL, executablePaths: Set<String>) -> [String] {
        let folder = app.resolvingSymlinksInPath().appendingPathComponent("Contents/Library/LoginItems", isDirectory: true)
        let prefix = folder.path + "/"
        return executablePaths.filter { path in
            guard path.hasPrefix(prefix),
                  let name = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first,
                  name.lowercased().hasSuffix(".app"),
                  let executable = Bundle(url: folder.appendingPathComponent(String(name)))?.executableURL else { return false }
            return executable.resolvingSymlinksInPath().path == path
        }.sorted()
    }
}
