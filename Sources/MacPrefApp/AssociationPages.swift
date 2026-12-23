import AppKit
import MacPrefCore
import SwiftUI
import UniformTypeIdentifiers

struct AssociationsPage: View {
    @EnvironmentObject var model: AppState
    private var application: ApplicationOption? { model.associationDetail }

    var body: some View {
        // Keep one task owner while the picker replaces the table below it.
        ZStack {
            if let error = model.errors["associations"] {
                ContentUnavailableView {
                    Label(L10n.tr("无法读取打开方式"), systemImage: "doc.badge.ellipsis")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button(L10n.tr("重试")) { Task { await model.loadAssociations() } }
                }
            } else if model.openWith.catalog == nil {
                ProgressView(L10n.tr("正在读取打开方式…"))
            } else if application == nil && model.associationView == .applications {
                let rows = model.openWith.apps
                if rows.isEmpty { emptyResults }
                else { applicationTable(rows) }
            } else {
                let rows = model.openWith.types(for: application)
                if rows.isEmpty { emptyResults }
                else { typeTable(rows) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transaction(value: model.associationView) { $0.animation = nil }
        .transaction(value: application?.id) { $0.animation = nil }
        .task {
            if model.openWith.catalog == nil || (!model.environment.fixture && !model.busy) {
                await model.loadAssociations()
            }
        }
    }

    private var emptyResults: some View {
        ContentUnavailableView {
            Label(L10n.tr("没有匹配的项目"), systemImage: "magnifyingglass")
        } actions: {
            if application == nil, model.associationView == .types,
               let ext = AssociationService.normalize(model.openWith.typeQuery) {
                Button(L10n.tr("查询 .\(ext)")) { model.findFileType(ext) }
                    .disabled(!model.canReloadCurrentList)
            }
            Button(L10n.tr("清除搜索与筛选")) {
                if application != nil {
                    model.openWith.detailFilter = .all
                    model.openWith.detailQuery = ""
                } else if model.associationView == .applications {
                    model.openWith.appFilter = .all
                    model.openWith.appQuery = ""
                } else {
                    model.openWith.typeFilter = .all
                    model.openWith.typeQuery = ""
                }
            }
        }
    }

    private func applicationTable(_ rows: [ApplicationAssociations]) -> some View {
        let model = model
        return Table(rows, selection: $model.openWith.selectedApplication, sortOrder: $model.openWith.appSort,
                     columnCustomization: model.tableColumnLayout(ApplicationAssociations.self, key: "openWith.apps")) {
            TableColumn(L10n.tr("应用"), value: \.name) { row in
                Button { model.showTypes(for: row.application) } label: {
                    HStack(spacing: 9) {
                        AssociationAppIcon(url: row.application.url)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Text(row.application.bundleIdentifier ?? row.id)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help(row.id)
            }.width(min: 152, ideal: 275).rememberWidth(as: "application")
            TableColumn(L10n.tr("默认类型"), value: \.defaultCount) { row in
                Text(row.defaultCount, format: .number).monospacedDigit()
            }.width(min: 70, ideal: 86).rememberWidth(as: "defaults")
            TableColumn(L10n.tr("支持类型"), value: \.supportedCount) { row in
                Text(row.supportedCount, format: .number).monospacedDigit()
            }.width(min: 70, ideal: 86).rememberWidth(as: "supported")
            TableColumn(L10n.tr("默认扩展名")) { row in
                Button { model.showTypes(for: row.application) } label: {
                    HStack {
                        Text(row.defaultExtensions.isEmpty ? L10n.tr("无") : row.defaultExtensions).lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }.foregroundStyle(.secondary).frame(minHeight: 36).contentShape(Rectangle())
                }.buttonStyle(.plain).help(L10n.tr("查看文件类型"))
            }.width(min: 108, ideal: 280).rememberWidth(as: "extensions")
        }
        .workspaceTable()
        .onChange(of: model.openWith.selectedApplication) { _, id in
            guard let id, let row = rows.first(where: { $0.id == id }) else { return }
            model.showTypes(for: row.application)
        }
        .modifier(RememberScroll(memory: model.scrollMemory("openWith.apps")))
    }

    private func typeTable(_ rows: [AssociationInfo]) -> some View {
        let model = model
        let application = application
        let canEdit = model.has(.changeDefault)
        let sort = application == nil ? $model.openWith.typeSort : $model.openWith.detailSort
        let key = application == nil ? "openWith.types" : "openWith.detail"
        return Table(rows, sortOrder: sort, columnCustomization: model.tableColumnLayout(AssociationInfo.self, key: key)) {
            TableColumn(L10n.tr("扩展名"), value: \.fileExtension) { row in
                HStack(spacing: 9) {
                    if let icon = AssociationIcons.fileType(row.typeIdentifier) {
                        Image(nsImage: icon).resizable().frame(width: 26, height: 26)
                            .accessibilityHidden(true)
                    }
                    Text(row.extensionList).lineLimit(1).help(row.extensionList)
                }.frame(minHeight: 36)
            }.width(min: 110, ideal: 184).rememberWidth(as: "extensions")
            TableColumn(L10n.tr("文件类型"), value: \.typeName) { row in
                Text(row.typeName).lineLimit(1).truncationMode(.middle)
                    .help(row.typeName + "\n" + row.typeIdentifier)
            }.width(min: 100, ideal: 260).rememberWidth(as: "type")
            TableColumn(L10n.tr("默认应用"), value: \.defaultName) { row in
                if canEdit {
                    DefaultAppMenu(model: model, row: row, preferred: application).disabled(model.busy)
                } else {
                    ApplicationLabel(url: row.current, name: row.defaultName)
                }
            }.width(min: 140, ideal: 220).rememberWidth(as: "default")
        }
        .workspaceTable()
        .modifier(RememberScroll(memory: model.scrollMemory(key + (application?.id ?? ""))))
    }
}

private struct DefaultAppMenu: View {
    let model: AppState
    let row: AssociationInfo
    let preferred: ApplicationOption?

    var body: some View {
        Menu {
            let choices = row.menuApplications(preferred: preferred)
            let names = Dictionary(grouping: choices, by: \.name)
            ForEach(choices) { app in
                let isCurrent = app.id == row.current?.path
                let title = names[app.name]?.count == 1 ? app.name : app.id
                Button { model.proposeDefault(for: row, application: app.url) } label: {
                    if isCurrent { Label(title, systemImage: "checkmark") }
                    else { Text(title) }
                }.disabled(isCurrent)
            }
            Divider()
            Button(L10n.tr("其他…")) { model.proposeDefault(for: row, application: nil) }
        } label: {
            ApplicationLabel(url: row.current, name: row.defaultName)
        }
        .menuStyle(.borderlessButton)
        .help(row.current?.path ?? L10n.tr("选择应用"))
        .accessibilityLabel(L10n.tr("更改 .\(row.fileExtension) 的默认应用"))
    }
}

@MainActor
private enum AssociationIcons {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 192
        return cache
    }()

    static func fileType(_ identifier: String) -> NSImage? {
        if let image = images.object(forKey: identifier as NSString) { return image }
        guard let type = UTType(identifier) else { return nil }
        let image = NSWorkspace.shared.icon(for: type)
        images.setObject(image, forKey: identifier as NSString)
        return image
    }

    static func application(_ url: URL) -> NSImage {
        let key = url.path as NSString
        if let image = images.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(image, forKey: key)
        return image
    }
}

private struct AssociationAppIcon: View {
    let url: URL
    var body: some View {
        Image(nsImage: AssociationIcons.application(url)).resizable().frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }
}

struct ApplicationLabel: View {
    let url: URL?
    var name: String = ""
    var showsPath = false
    var body: some View {
        HStack(spacing: 8) {
            if let url {
                AssociationAppIcon(url: url)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? AssociationService.name(url) : name).lineLimit(1).truncationMode(.middle)
                    if showsPath {
                        Text(url.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text(L10n.tr("尚未设置")).foregroundStyle(.secondary)
            }
        }
    }
}

struct AdvancedPage: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        SettingsForm {
            if let error = model.errors["advanced"] { ErrorSection(message: error, retry: { Task { await model.loadAdvanced() } }) }
            if model.has(.iconRepair) {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) { Text(L10n.tr("刷新图标与预览")); Text(L10n.tr("重新加载图标服务和 Finder。")).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(L10n.tr("刷新…")) { model.confirmation = .icons(false) }.disabled(model.busy)
                    }.padding(.vertical, 4)
                    HStack {
                        VStack(alignment: .leading, spacing: 4) { Text(L10n.tr("重建图标缓存")); Text(L10n.tr("清除已识别的用户缓存，再重新生成。")).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Button(L10n.tr("重建…")) { model.confirmation = .icons(true) }.disabled(model.busy || model.advanced == nil)
                    }.padding(.vertical, 4)
                } header: { Text(L10n.tr("图标与预览")) }
            }
            if model.has(.associationLock) {
                Section {
                    LabeledContent(L10n.tr("关联设置")) { Text(model.advanced.map { $0.locked.isEmpty ? L10n.tr("未锁定") : L10n.tr("已锁定") } ?? L10n.tr("正在检查…")).foregroundStyle(.secondary) }
                    HStack {
                        Text(L10n.tr("锁定整份关联设置"))
                        Spacer()
                        if model.advanced?.locked.isEmpty == false {
                            Button(L10n.tr("解锁…")) { model.confirmation = .locking(false) }.disabled(model.busy)
                        } else {
                            Button(L10n.tr("锁定…")) { model.confirmation = .locking(true) }.disabled(model.busy || model.advanced?.secureExists != true)
                        }
                    }.frame(minHeight: 30)
                } header: { Text(L10n.tr("关联设置锁定")) }
            }
            if let advanced = model.advanced, !advanced.locked.isEmpty {
                Section(L10n.tr("已锁定的文件")) { ForEach(advanced.locked, id: \.self) { PathRow(title: URL(fileURLWithPath: $0).lastPathComponent, path: $0) } }
            }
            if let advanced = model.advanced, !advanced.cachePaths.isEmpty {
                Section {
                    DisclosureGroup(L10n.tr("将检查的缓存位置（\(advanced.cachePaths.count)）")) {
                        ForEach(advanced.cachePaths, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).padding(.vertical, 3) }
                    }
                }
            }
        }.task { await model.loadAdvanced() }
    }
}
