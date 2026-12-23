import AppKit
import MacPrefCore
import SwiftUI

struct BackupsPage: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        let rows = model.filteredRecords.map(BackupListItem.init)
        VStack(spacing: 0) {
            if let error = model.errors["records"] {
                SettingsForm { ErrorSection(message: error, retry: { Task { await model.loadRecords() } }) }
            } else if model.loading.contains("records") && model.records.isEmpty {
                ProgressView(L10n.tr("正在读取备份…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                emptyState
            } else {
                recordTable(rows)
            }
        }
        .task {
            model.refreshBackgroundSwitchAccess()
            await model.loadRecords()
        }
    }

    private var emptyState: some View {
        let unreadable = model.records.isEmpty && model.hasUnreadableBackups
        let title = unreadable ? L10n.tr("无法读取备份")
            : model.records.isEmpty ? L10n.tr("还没有备份记录") : L10n.tr("没有匹配的备份")
        return ContentUnavailableView {
            Label(title, systemImage: unreadable ? "exclamationmark.triangle" : "clock.arrow.circlepath")
        } actions: {
            if unreadable {
                Button(L10n.tr("重试")) { Task { await model.loadRecords() } }
            } else if !model.records.isEmpty, model.recordFilter != "all", model.recordQuery.isEmpty {
                Button(L10n.tr("显示全部备份")) { model.recordFilter = "all" }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func recordTable(_ rows: [BackupListItem]) -> some View {
        Table(rows, selection: $model.focusedBackupRecord, columnCustomization: model.tableColumnLayout(BackupListItem.self, key: "backups")) {
            TableColumn(L10n.tr("备份")) { row in
                HStack(spacing: 9) {
                    Image(systemName: row.record.kind.icon)
                        .frame(width: 19).foregroundStyle(.secondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.record.displayTitle).lineLimit(1).help(row.record.displayTitle)
                        if !row.summary.isEmpty {
                            Text(row.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(row.summary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if let status = row.record.visibleStatus {
                        StatusLabel(title: status.title, warning: status.warning).fixedSize()
                    }
                }.frame(minHeight: 36, alignment: .leading)
            }.width(min: 215, ideal: 390).rememberWidth(as: "backup")
            TableColumn(L10n.tr("创建时间")) { row in
                let created = createdText(row.record)
                Text(created).monospacedDigit().lineLimit(1).help(created)
            }.width(min: 96, ideal: createdColumnWidth).rememberWidth(as: "created")
        }
        .workspaceTable()
        .contextMenu(forSelectionType: String.self) { selection in
            if let id = selection.first {
                Button(L10n.tr("查看详情")) { open(id) }
                if let record = rows.first(where: { $0.id == id })?.record {
                    Button(L10n.tr("恢复所选…")) { model.requestRestore(record) }
                        .disabled(!model.canRestore(record))
                    if BackupStore(model.environment).canTrashPersonalBackup(record) {
                        Divider()
                        Button(L10n.tr("移到废纸篓"), role: .destructive) { model.trashBackup(record) }
                            .disabled(!model.canTrashBackup(record))
                    }
                }
            }
        } primaryAction: { selection in
            open(selection.first)
        }
        .modifier(RememberScroll(memory: model.scrollMemory("backup-list")))
    }

    private func createdText(_ record: BackupRecord) -> String {
        L10n.date(record.created, date: .abbreviated, time: .shortened)
    }

    private var createdColumnWidth: CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let labels = [L10n.tr("创建时间")] + model.records.map(createdText)
        let longest = labels.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return ceil(longest) + 22
    }

    private func open(_ id: String?) {
        if let route = model.backupDetail(id) { model.push(route) }
    }
}

struct BackupFilterPicker: View {
    @Binding var selection: String
    var body: some View {
        Picker(L10n.tr("备份类型"), selection: $selection) {
            Text(L10n.tr("全部")).tag("all")
            ForEach(RecordKind.allCases, id: \.rawValue) { kind in
                Text(kind.title).tag(kind.rawValue)
            }
        }
    }
}

extension BackupRecord {
    var selectionID: String { (system ? "system/" : "user/") + id }

    fileprivate var displayTitle: String {
        switch kind {
        case .background:
            return files.first.map { URL(fileURLWithPath: $0.original).lastPathComponent } ?? title
        case .backgroundSwitches:
            return title
        case .inputMethod:
            return snapshots.isEmpty ? title : inputSourceNames.joined(separator: " · ")
        }
    }

    fileprivate var inputSourceNames: [String] {
        snapshots.map { StoreID(rawValue: $0.id)?.title ?? L10n.tr("未知数据源") }
    }

    fileprivate var visibleStatus: (title: String, warning: Bool)? {
        if phase == .complete {
            return issues.isEmpty ? nil : (L10n.tr("需检查"), true)
        }
        return (phaseTitle, phase == .prepared || phase == .partial)
    }

    func matchesSearch(_ query: String) -> Bool {
        if query.isEmpty || [title, kind.title].contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        switch kind {
        case .background:
            return files.contains { $0.original.localizedCaseInsensitiveContains(query) }
        case .backgroundSwitches:
            return backgroundSwitches?.contains { $0.name.localizedCaseInsensitiveContains(query) } == true
        case .inputMethod:
            return inputSourceNames.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }
}

private struct BackupListItem: Identifiable {
    let record: BackupRecord
    var id: String { record.selectionID }

    var summary: String {
        switch record.kind {
        case .background:
            var parts = record.displayTitle == record.title ? [] : [record.title]
            if record.files.count > 1 { parts.append(L10n.count(.backgroundFiles, record.files.count)) }
            if record.system { parts.append(L10n.tr("所有用户")) }
            return parts.joined(separator: " · ")
        case .backgroundSwitches:
            let switches = BackgroundSwitchBackup.rows(in: record.backgroundSwitches ?? [])
            return L10n.count(.backgroundSwitches, switches.filter { $0.isOn != nil }.count)
        case .inputMethod:
            return record.snapshots.isEmpty ? "" : record.title
        }
    }
}
struct RecordDetailPage: View {
    @EnvironmentObject var model: AppState
    let id: String
    let system: Bool

    private var record: BackupRecord? { model.records.first { $0.id == id && $0.system == system } }

    var body: some View {
        if let record {
            SettingsForm(key: "backup-detail:" + record.selectionID) {
                overview(record)
                switch record.kind {
                case .background: backgroundFiles(record)
                case .backgroundSwitches: backgroundSwitches(record)
                case .inputMethod: inputData(record)
                }
                if !record.issues.isEmpty {
                    Section(L10n.tr("需要核对")) {
                        ForEach(Array(record.issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        } else {
            EmptyPage(title: L10n.tr("记录暂不可用"), icon: "archivebox")
        }
    }

    private func overview(_ record: BackupRecord) -> some View {
        let store = BackupStore(model.environment)
        let created = L10n.date(record.created, date: .long, time: .shortened)
        let subtitle = record.displayTitle == record.title ? created : record.title + " · " + created
        let hasRestore = model.hasRestorableContents(record)
        let canTrash = store.canTrashPersonalBackup(record)
        let canRecover = record.kind == .inputMethod && [.partial, .prepared].contains(record.phase)
            && !record.journal.isEmpty && !canTrash
        let settings = record.kind == .backgroundSwitches && !model.environment.fixture
        let folder = model.environment.fixture ? nil : (try? store.directory(record.id, system: record.system))
        return Section {
            PageLead(title: record.displayTitle, subtitle: subtitle, icon: record.kind.icon)
            if let status = record.visibleStatus {
                LabeledContent(L10n.tr("状态")) { StatusLabel(title: status.title, warning: status.warning) }
            }
            if record.system {
                LabeledContent(L10n.tr("作用范围"), value: L10n.tr("所有用户"))
            }
            if hasRestore || canRecover || canTrash || settings || folder != nil {
                VStack(alignment: .leading, spacing: 10) {
                    if hasRestore || canTrash || settings || folder != nil {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                actions(record, restore: hasRestore, settings: settings, folder: folder, trash: canTrash)
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 8) {
                                actions(record, restore: hasRestore, settings: settings, folder: folder, trash: canTrash)
                            }
                        }
                    }
                    if canRecover {
                        Button(L10n.tr("恢复中断操作的暂存原件…")) { model.confirmation = .recover(record) }
                            .disabled(model.busy)
                    }
                }.buttonStyle(.bordered).padding(.vertical, 3)
            }
        }
    }

    @ViewBuilder private func actions(_ record: BackupRecord, restore: Bool, settings: Bool, folder: URL?, trash: Bool) -> some View {
        if restore {
            Button(restoreTitle(record.kind)) { model.requestRestore(record) }
                .buttonStyle(.borderedProminent).disabled(!model.canRestore(record))
        }
        if settings {
            Button(L10n.tr("在系统设置中打开"), action: openLoginItemsSettings)
        }
        if let folder {
            Button(L10n.tr("在 Finder 中显示")) { reveal(folder.path) }
        }
        if trash {
            Button(L10n.tr("移到废纸篓"), role: .destructive) { model.trashBackup(record) }
                .disabled(!model.canTrashBackup(record))
        }
    }

    private func restoreTitle(_ kind: RecordKind) -> String {
        switch kind {
        case .background: return L10n.tr("恢复文件…")
        case .backgroundSwitches: return L10n.tr("恢复后台开关…")
        case .inputMethod: return L10n.tr("恢复数据…")
        }
    }

    private func backgroundFiles(_ record: BackupRecord) -> some View {
        Section(L10n.tr("包含的文件")) {
            ForEach(record.files) { file in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(URL(fileURLWithPath: file.original).lastPathComponent) {
                        Text(fileState(file, record: record)).font(.callout).foregroundStyle(.secondary)
                    }
                    Text(file.original).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }
        }
    }

    private func backgroundSwitches(_ record: BackupRecord) -> some View {
        Section(L10n.tr("后台开关")) {
            let states = BackgroundSwitchBackup.rows(in: record.backgroundSwitches ?? [])
            if states.isEmpty {
                Text(L10n.tr("备份中没有后台开关。")).foregroundStyle(.secondary)
            }
            ForEach(states) { state in
                let permission = state.isOn.map { $0 ? BackgroundPermission.allowed : .blocked } ?? .unknown
                LabeledContent(state.name, value: permission.title)
            }
        }
    }

    private func inputData(_ record: BackupRecord) -> some View {
        Section(L10n.tr("包含的数据")) {
            if record.snapshots.isEmpty {
                Text(L10n.tr("没有可恢复的学习数据")).foregroundStyle(.secondary)
            }
            ForEach(record.snapshots) { snapshot in
                let name = StoreID(rawValue: snapshot.id)?.title ?? L10n.tr("未知数据源")
                let size = ByteCountFormatter.string(fromByteCount: snapshot.files.reduce(0) { $0 + $1.bytes }, countStyle: .file)
                LabeledContent(name, value: size)
            }
        }
    }

    private func fileState(_ file: SavedFile, record: BackupRecord) -> String {
        if let url = try? BackupStore(model.environment).payload(file, record: record), FileSafety.exists(url) {
            return L10n.tr("可恢复")
        }
        return file.restored ? L10n.tr("已恢复") : L10n.tr("未隔离")
    }
}

struct BackupComposer: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L10n.tr("创建输入法备份")).font(.title2.weight(.semibold))
            let deniedSelection = model.stores.contains { model.backupSelection.contains($0.id) && $0.state == .denied }
            if deniedSelection { InputDiskAccessNotice() }
            VStack(spacing: 0) {
                ForEach(model.stores) { store in
                    HStack {
                        Toggle(store.id.title, isOn: Binding(get: { model.backupSelection.contains(store.id) }, set: { value in if value { model.backupSelection.insert(store.id) } else { model.backupSelection.remove(store.id) } })).toggleStyle(.checkbox)
                        Spacer()
                        Text(store.state.title).font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 10)
                }
            }
            if !deniedSelection, let issue = backupSelectionIssue(model.backupSelection, stores: model.stores) {
                Text(issue).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button(L10n.tr("取消")) { model.composingBackup = false }.keyboardShortcut(.cancelAction); Button(L10n.tr("创建备份")) { model.createBackup() }.buttonStyle(.borderedProminent).disabled(model.busy || !model.canManage(model.backupSelection, clearing: false)) }
        }.padding(24).frame(width: 490).task { if model.stores.isEmpty { await model.loadInput() } }
    }
}
