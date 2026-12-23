import AppKit
import MacPrefCore

enum AssociationViewMode: String {
    case types, applications
}

enum AssociationFilter {
    case all, assigned, unassigned

    func includes(_ assigned: Bool) -> Bool {
        self == .all || (self == .assigned) == assigned
    }
}

struct AssociationBrowser {
    var catalog: AssociationCatalog?
    var extraExtensions = Set<String>()
    var typeQuery = ""
    var appQuery = ""
    var detailQuery = ""
    var detailApplication: ApplicationOption?
    var selectedApplication: String?
    var typeFilter = AssociationFilter.all
    var appFilter = AssociationFilter.all
    var detailFilter = AssociationFilter.all
    // The catalog is already sorted on the scanning task.
    private static let initialTypeSort = [KeyPathComparator(\AssociationInfo.fileExtension)]
    private static let initialAppSort = [KeyPathComparator(\ApplicationAssociations.name)]
    var typeSort = Self.initialTypeSort
    var appSort = Self.initialAppSort
    var detailSort = [KeyPathComparator<AssociationInfo>]()

    var apps: [ApplicationAssociations] {
        let query = appQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = catalog?.applications ?? []
        let matches = query.isEmpty && appFilter == .all ? rows : rows.filter { row in
            appFilter.includes(row.defaultCount > 0) &&
            (query.isEmpty || row.name.localizedCaseInsensitiveContains(query)
                || row.id.localizedCaseInsensitiveContains(query)
                || row.application.bundleIdentifier?.localizedCaseInsensitiveContains(query) == true)
        }
        return appSort.isEmpty || appSort == Self.initialAppSort ? matches : matches.sorted(using: appSort)
    }

    func types(for app: ApplicationOption?) -> [AssociationInfo] {
        let rows: [AssociationInfo]
        if let app {
            rows = catalog?.applications.first { $0.id == app.id }?.types ?? []
        } else {
            rows = catalog?.types ?? []
        }
        let query = (app == nil ? typeQuery : detailQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        let ext = AssociationService.normalize(query)
        let filter = app == nil ? typeFilter : detailFilter
        let sort = app == nil ? typeSort : detailSort
        let matches = query.isEmpty && filter == .all ? rows : rows.filter { row in
            guard filter.includes(app.map { row.current?.path == $0.id } ?? (row.current != nil)) else { return false }
            if query.isEmpty { return true }
            if query.hasPrefix("."), let ext { return row.extensions.contains(ext) }
            return row.extensions.contains { $0.localizedCaseInsensitiveContains(query) }
                || row.typeName.localizedCaseInsensitiveContains(query)
                || row.typeIdentifier.localizedCaseInsensitiveContains(query)
                || row.defaultName.localizedCaseInsensitiveContains(query)
        }
        let ordered = sort.isEmpty || (app == nil && sort == Self.initialTypeSort)
        let sorted = ordered ? matches : matches.sorted(using: sort)
        guard let ext, let match = sorted.firstIndex(where: { $0.extensions.contains(ext) }), match != 0 else { return sorted }
        var result = sorted
        result.insert(result.remove(at: match), at: 0)
        return result
    }
}

extension AssociationInfo {
    func menuApplications(preferred: ApplicationOption?) -> [ApplicationOption] {
        guard let preferred, applications.first?.id != preferred.id else { return applications }
        return [preferred] + applications.filter { $0.id != preferred.id }
    }
}

extension AppState {
    var associationDetail: ApplicationOption? {
        guard area == .associations, route == nil, associationView == .applications else { return nil }
        return openWith.detailApplication
    }

    func showTypes(for app: ApplicationOption) {
        guard area == .associations, route == nil, has(.fileDefaults) else { return }
        var browser = openWith
        browser.selectedApplication = nil
        browser.detailFilter = .all
        browser.detailQuery = ""
        browser.detailSort = []
        browser.detailApplication = app
        if associationView != .applications { associationView = .applications }
        openWith = browser
    }

    func loadAssociations(superseding: Bool = false, using scan: ((Set<String>) throws -> AssociationCatalog)? = nil) async {
        guard modules.plan(.fileDefaults, "query").first == "queryDefault" else { return }
        let extra = openWith.extraExtensions
        await read("associations", superseding: superseding, body: { try (scan ?? AssociationService.catalog)(extra) }) { catalog in
            guard has(.fileDefaults) else { return }
            openWith.catalog = catalog
        }
    }

    func findFileType(_ input: String) {
        guard has(.fileDefaults), !busy, !loading.contains("associations") else { return }
        guard let ext = AssociationService.normalize(input) else {
            actionIssue = ActionIssue(title: L10n.tr("无法识别文件类型"), detail: L10n.tr("请输入系统识别的扩展名，如 json、pdf、md。"))
            return
        }
        if openWith.catalog?.types.contains(where: { $0.extensions.contains(ext) }) != true {
            fileExtension = ext
            queryAssociation()
            guard let info = association else {
                actionIssue = ActionIssue(title: L10n.tr("无法识别文件类型"), detail: errors["association"] ?? "")
                return
            }
            openWith.extraExtensions.insert(ext)
            openWith.catalog = (openWith.catalog ?? AssociationCatalog(types: [])).replacing(info)
        }
        associationView = .types
        openWith.typeFilter = .all
        openWith.typeQuery = "." + ext
    }

    func chooseFileType() {
        guard area == .associations, route == nil, associationDetail == nil, canReloadCurrentList else { return }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("按文件查找…")
        panel.prompt = L10n.tr("选择")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let file = panel.url { findFileType(file.pathExtension) }
    }

    func proposeDefault(for row: AssociationInfo, application target: URL?) {
        guard !busy, has(.changeDefault), confirmation == nil else { return }
        selectAssociation(row)
        if let target { application = target }
        else { chooseApplication() }
        requestAssociationChange()
    }
}
