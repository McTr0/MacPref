import AppKit
import UniformTypeIdentifiers

public struct ApplicationAssociations: Identifiable {
    public let application: ApplicationOption
    public let types: [AssociationInfo]
    public let defaultCount: Int
    public let defaultExtensions: String
    public var id: String { application.id }
    public var name: String { application.name }
    public var supportedCount: Int { types.count }

    init(application: ApplicationOption, types: [AssociationInfo]) {
        self.application = application
        let defaults = types.filter { $0.current?.path == application.id }
        defaultCount = defaults.count
        defaultExtensions = defaults.map(\.extensionList).joined(separator: ", ")
        self.types = defaults + types.filter { $0.current?.path != application.id }
    }
}

public struct AssociationCatalog {
    public let types: [AssociationInfo]
    public let applications: [ApplicationAssociations]

    public init(types: [AssociationInfo]) {
        // Launch Services assigns a default to a content type, not to each of its suffixes.
        var seen = Set<String>()
        self.types = types.filter { seen.insert($0.id).inserted }
            .sorted { $0.fileExtension.localizedStandardCompare($1.fileExtension) == .orderedAscending }
        var options = [String: ApplicationOption]()
        var byPath = [String: [AssociationInfo]]()
        for type in self.types {
            for option in type.applications {
                options[option.id] = option
                byPath[option.id, default: []].append(type)
            }
        }
        applications = options.values.map { ApplicationAssociations(application: $0, types: byPath[$0.id] ?? []) }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    public func replacing(_ info: AssociationInfo) -> Self {
        Self(types: [info] + types)
    }
}

extension AssociationService {
    public static func catalog(including extra: Set<String> = []) throws -> AssociationCatalog {
        var lookup = AssociationLookup()
        var grouped = [UTType: Set<String>]()
        for ext in discoveredExtensions().union(extra) {
            guard let type = lookup.type(for: ext), !type.isDynamic, !type.conforms(to: .directory) else { continue }
            grouped[type, default: []].insert(ext)
        }
        guard !grouped.isEmpty else { throw MaintenanceFailure(L10n.tr("无法读取系统文件类型。")) }
        let rows = grouped.map { type, extensions in
            lookup.info(type, preferred: extensions.sorted()[0], discovered: extensions)
        }
        return AssociationCatalog(types: rows)
    }

    // Use bundle declarations only to discover names. Always ask macOS for the actual
    // handlers, including inherited handlers and apps outside the Applications folders.
    private static func discoveredExtensions() -> Set<String> {
        var found = Set("""
        txt text rtf rtfd md markdown log pdf epub pages numbers key doc docx odt xls xlsx ppt pptx csv tsv
        html htm css js ts jsx tsx json xml yaml yml toml plist sh py rb swift c cpp h java rs go sql
        jpg jpeg png heic gif tif tiff webp avif bmp ico svg psd ai raw dng
        mp3 m4a flac wav aac aiff ogg mp4 mov mkv m4v webm avi srt
        zip tar gz bz2 xz rar 7z dmg pkg iso ics vcf eml ttf otf
        """.split(whereSeparator: \.isWhitespace).map(String.init))
        let fm = FileManager.default
        let roots = fm.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask, .systemDomainMask])
        var visited = Set<String>()
        for root in roots {
            guard let files = fm.enumerator(at: root, includingPropertiesForKeys: [.isPackageKey, .isSymbolicLinkKey],
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files where url.pathExtension.lowercased() == "app" {
                files.skipDescendants()
                guard visited.insert(url.path).inserted,
                      (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                      let metadata = Bundle(url: url)?.infoDictionary else { continue }
                found.formUnion(declaredExtensions(in: metadata))
            }
        }
        return found
    }

    static func declaredExtensions(in metadata: [String: Any]) -> Set<String> {
        func strings(_ value: Any?) -> [String] {
            if let single = value as? String { return [single] }
            return value as? [String] ?? []
        }
        var extensions = [String]()
        for doc in metadata["CFBundleDocumentTypes"] as? [[String: Any]] ?? [] {
            extensions += strings(doc["CFBundleTypeExtensions"])
            for identifier in strings(doc["LSItemContentTypes"]) {
                extensions += UTType(identifier)?.tags[.filenameExtension] ?? []
            }
        }
        for key in ["UTExportedTypeDeclarations", "UTImportedTypeDeclarations"] {
            for type in metadata[key] as? [[String: Any]] ?? [] {
                let tags = type["UTTypeTagSpecification"] as? [String: Any]
                extensions += strings(tags?[UTTagClass.filenameExtension.rawValue])
            }
        }
        return Set(extensions.compactMap(normalize))
    }
}

struct AssociationLookup {
    private var resolved = [String: UTType]()
    private var options = [String: ApplicationOption]()

    mutating func type(for ext: String) -> UTType? {
        if let existing = resolved[ext] { return existing }
        let type = UTType(filenameExtension: ext)
        resolved[ext] = type
        return type
    }

    mutating func info(_ type: UTType, preferred: String, discovered: Set<String> = []) -> AssociationInfo {
        let workspace = NSWorkspace.shared
        let current = workspace.urlForApplication(toOpen: type)
        let urls = workspace.urlsForApplications(toOpen: type) + [current].compactMap { $0 }
        let apps = urls.map { url -> ApplicationOption in
            if let existing = options[url.path] { return existing }
            let option = ApplicationOption(url: url, name: AssociationService.name(url),
                                           bundleIdentifier: Bundle(url: url)?.bundleIdentifier)
            options[url.path] = option
            return option
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        // A tag can be declared by multiple types. Never claim it changes with this row
        // unless resolving that suffix independently produces the same content type.
        let tags = (type.tags[.filenameExtension] ?? []).compactMap(AssociationService.normalize)
        let aliases = discovered.union(tags.filter { self.type(for: $0) == type })
        let primary = discovered.isEmpty ? preferred : tags.first(where: aliases.contains) ?? preferred
        return AssociationInfo(fileExtension: primary, typeIdentifier: type.identifier, current: current,
                               applications: apps, aliases: Array(aliases), typeName: type.localizedDescription)
    }
}
