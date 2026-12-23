import AppKit
import MacPrefCore
import SwiftUI

struct BackgroundPage: View {
    @EnvironmentObject var model: AppState

    private var rows: [BackgroundApplication] { model.filteredBackground.sorted(using: model.backgroundSort) }

    var body: some View {
        let model = model
        Group {
            if model.has(.backgroundFiles), model.backgroundDate == nil, rows.isEmpty {
                Color.clear.accessibilityHidden(true)
            } else if rows.isEmpty {
                EmptyPage(title: emptyTitle, icon: "list.bullet")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                applicationTable
            }
        }
        .inspector(isPresented: Binding(
            get: { model.backgroundInspectorPresented },
            set: { model.backgroundInspectorPresented = $0 }
        )) {
            BackgroundInspector()
                .environmentObject(model)
                .inspectorColumnWidth(min: 252, ideal: 322, max: 470)
        }
        .task {
            model.refreshBackgroundSwitchAccess()
            await model.loadBackground()
            if model.environment.fixture && model.backgroundSnapshot == nil { await model.loadRegistrations() }
        }
    }

    private var emptyTitle: String {
        if !model.backgroundQuery.isEmpty { return L10n.tr("没有匹配的项目") }
        if model.showsOnlyBackgroundResidues { return L10n.tr("未找到疑似残留") }
        return L10n.tr("没有可显示的项目")
    }

    private var applicationTable: some View {
        let model = model
        let showsRecords = model.showsBackgroundRecordColumns
        return Table(rows, selection: Binding(
            get: { model.focusedBackgroundApplication },
            set: { model.selectBackgroundApplication($0) }
        ), sortOrder: $model.backgroundSort, columnCustomization: model.tableColumnLayout(BackgroundApplication.self, key: "background")) {
            TableColumn(L10n.tr("项目"), value: \.listTitle) { item in
                HStack(spacing: 9) {
                    BackgroundAppIcon(path: item.application, kind: item.displayKind, isSettingsItem: item.systemSwitchLabel != nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.listTitle).lineLimit(1).truncationMode(.middle).help(item.listTitle)
                        if let subtitle = item.evidenceSubtitle ?? item.rowSubtitle {
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 3)
                }.frame(minHeight: 36, alignment: .leading)
            }.width(min: 146, ideal: 320).rememberWidth(as: "item")
            if model.has(.backgroundRecords) {
                TableColumn(L10n.tr("允许在后台运行")) { item in
                    BackgroundSwitchCell(item: item, model: model)
                }.width(min: 108, ideal: 142).rememberWidth(as: "permission")
            }
            TableColumn(L10n.tr("运行状态"), value: \.displayedRuntime.rawValue) { item in
                BackgroundRuntimeStatus(runtime: item.displayedRuntime, title: item.runtimeTitle)
            }.width(min: 116, ideal: 160).rememberWidth(as: "runtime")
            if showsRecords {
                TableColumn(L10n.tr("最近活动"), value: \.activitySortDate) { item in
                    if let record = item.lastActivityRecord, let date = record.lastUse {
                        Text(L10n.relativeDate(date))
                            .help([L10n.date(date, date: .complete, time: .standard), record.displayTitle].joined(separator: "\n"))
                    } else {
                        Text(L10n.tr("无记录")).foregroundStyle(.secondary)
                    }
                }.width(min: 95, ideal: 130).rememberWidth(as: "activity")
            }
        }
        .workspaceTable()
        .contextMenu(forSelectionType: String.self) { selection in
            if let id = selection.first {
                Button(L10n.tr("查看详情")) { model.inspectBackground(.application(id)) }
                let targets = model.quarantineTargets(forApplication: id)
                if model.has(.quarantine), !targets.isEmpty {
                    Button(L10n.count(.quarantineAction, targets.count)) { model.requestQuarantine(targets) }
                        .disabled(!model.canSelectQuarantine)
                }
            }
        } primaryAction: { selection in
            if let id = selection.first { model.inspectBackground(.application(id)) }
        }
        .accessibilityLabel(L10n.tr("后台项目列表"))
        .modifier(RememberScroll(memory: model.scrollMemory("background-applications")))
        .onChange(of: showsRecords) { _, visible in
            guard !visible else { return }
            model.backgroundSort.removeAll { $0.keyPath == \BackgroundApplication.activitySortDate }
            if model.backgroundSort.isEmpty { model.backgroundSort = [KeyPathComparator(\BackgroundApplication.listTitle)] }
        }
    }

}

private struct BackgroundSwitchCell: View {
    let item: BackgroundApplication
    @ObservedObject var model: AppState

    var body: some View {
        let switches = model.backgroundSwitches(for: item)
        if switches.count == 1, let entry = switches.first {
            HStack(spacing: 7) {
                BackgroundSwitchToggle(entry: entry, applicationID: item.id, model: model)
                if item.isApplicationGroup, !item.ownsApplicationSwitch(entry) {
                    Text(L10n.tr("组件")).font(.caption).foregroundStyle(.secondary)
                        .help(entry.label)
                }
            }
        } else if !switches.isEmpty {
            Button(L10n.tr("开关…")) { model.inspectBackground(.application(item.id)) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        } else {
            let status = model.missingBackgroundSwitchTitle
            Text("—").foregroundStyle(.secondary)
                .help(status)
                .accessibilityLabel(status)
        }
    }
}

private struct BackgroundSwitchToggle: View {
    let entry: AppBackgroundSwitch
    let applicationID: String
    var showsLabel = false
    @ObservedObject var model: AppState

    var body: some View {
        Toggle(isOn: Binding(
            get: { entry.isOn },
            set: { enabled in
                Task {
                    await model.setBackgroundSwitch(for: applicationID, switchID: entry.id, label: entry.label, enabled: enabled)
                }
            }
        )) {
            if showsLabel { Text(entry.label).lineLimit(2).truncationMode(.middle) }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .disabled(!model.canReadBackgroundSwitches || !entry.canChange)
        .help([entry.label, entry.canChange ? L10n.tr("同步到系统设置") : L10n.tr("只读")].joined(separator: "\n"))
        .accessibilityLabel(L10n.tr("允许“\(entry.label)”在后台运行"))
    }
}

private extension BackgroundApplication {
    var activitySortDate: Date { lastActivity ?? .distantPast }
    var displayedRuntime: BackgroundRuntime { runtime == .running ? .running : mainProcessState ?? runtime }
    var runtimeTitle: String? {
        if systemSwitchLabel != nil { return L10n.tr("未关联进程") }
        if isApplicationRunning { return L10n.tr("主程序运行中") }
        if !runningLoginItems.isEmpty { return L10n.tr("助手运行中") }
        if !runningRegisteredHelpers.isEmpty || (runtime == .running && application != nil) {
            return L10n.tr("组件运行中")
        }
        if runtime == .running { return L10n.tr("服务运行中") }
        if hasEmptyConfiguration { return L10n.tr("空启动配置") }
        if displayKind == .developer { return L10n.tr("仅权限记录") }
        if mainProcessState == .notObserved { return L10n.tr("未发现主进程") }
        if mainProcessState == .unknown { return L10n.tr("主程序待核对") }
        return nil
    }
    var evidenceSubtitle: String? {
        if residue == .registrationOnly { return residue?.title }
        if files.contains(where: { $0.state == .missing }) { return L10n.tr("启动目标缺失") }
        if missingApplicationPath != nil { return L10n.tr("应用路径缺失") }
        if services.contains(where: { !$0.missingRegistrationPaths.isEmpty }) { return L10n.tr("登记引用路径缺失") }
        return nil
    }

    var displayKind: BackgroundKind {
        if isApplicationGroup { return .app }
        return services.first?.kind ?? (appRecords.contains { $0.kind == "developer" } ? .developer : .unknown)
    }
    var missingRegistrationTitle: String {
        services.first?.kind == .helper && services.count == 1
            ? L10n.tr("未关联到启动服务") : L10n.tr("未匹配到系统登记")
    }

    var rowSubtitle: String? {
        if systemSwitchLabel != nil { return L10n.tr("系统设置") }
        if let application {
            let bundleName = URL(fileURLWithPath: application).deletingPathExtension().lastPathComponent
            if bundleName.localizedCaseInsensitiveCompare(name) != .orderedSame { return bundleName }
        }
        if isDeveloperRecord { return L10n.tr("开发者") }
        if hasEmptyConfiguration { return L10n.tr("启动文件") }
        if !developer.isEmpty, developer != name { return developer }
        return application == nil ? services.first?.scopeTitle : nil
    }
}

private struct BackgroundComponentRow: View {
    @EnvironmentObject var model: AppState
    let component: BackgroundComponent
    let applicationID: String
    let showsTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsTitle {
                Text(component.title)
                    .font(.callout.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let role = component.role {
                Text(role).font(.caption).foregroundStyle(.secondary)
            }
            if component.runtime != nil || component.switches.count == 1 {
                HStack(spacing: 8) {
                    if let runtime = component.runtime {
                        BackgroundRuntimeStatus(runtime: runtime).font(.callout)
                    }
                    Spacer(minLength: 0)
                    if component.switches.count == 1, let entry = component.switches.first {
                        BackgroundSwitchToggle(entry: entry, applicationID: applicationID, model: model)
                    }
                }
            }
            if component.switches.count > 1 {
                ForEach(component.switches) { entry in
                    BackgroundSwitchToggle(entry: entry, applicationID: applicationID, showsLabel: true, model: model)
                }
            }
        }
        .padding(.vertical, 3)
        .contextMenu {
            if let executable = component.executable {
                Button(L10n.tr("在 Finder 中显示")) { reveal(executable) }
            }
        }
    }
}

private struct BackgroundRuntimeStatus: View {
    let runtime: BackgroundRuntime
    var title: String? = nil

    var body: some View {
        switch runtime {
        case .running: Text(title ?? L10n.tr("运行中"))
        case .stopped: Text(L10n.tr("未运行")).foregroundStyle(.secondary)
        case .notLoaded:
            Text(L10n.tr("启动项未加载")).foregroundStyle(.secondary)
                .help(L10n.tr("未找到 launchd 服务"))
        case .notObserved:
            Text(title ?? L10n.tr("未发现进程")).foregroundStyle(.secondary)
                .help(L10n.tr("当前用户下未发现此进程"))
        case .noService:
            Text(title ?? L10n.tr("无可查询服务")).foregroundStyle(.secondary)
        case .pathMismatch:
            Text(L10n.tr("路径需核对")).foregroundStyle(.secondary)
                .help(L10n.tr("系统路径与扫描路径不一致"))
        case .unknown:
            let note = L10n.tr("无法确认运行状态")
            Text(title ?? L10n.tr("无法确认")).foregroundStyle(.secondary).help(note)
        }
    }
}

struct BackgroundFilters: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        Section {
            Picker(L10n.tr("项目类型"), selection: $model.backgroundListFilter) {
                ForEach(BackgroundListFilter.allCases) { filter in Text(filter.title).tag(filter) }
            }.pickerStyle(.inline)
        }
        Section {
            Toggle(L10n.tr("仅看疑似残留"), isOn: $model.showsOnlyBackgroundResidues)
            if model.hasBackgroundFilter {
                Button(L10n.tr("重置筛选")) {
                    model.backgroundListFilter = .services
                    model.showsOnlyBackgroundResidues = false
                }
            }
        }
    }
}

struct BackgroundActions: View {
    @EnvironmentObject var model: AppState

    private var unreadableFiles: [BackgroundItem] { model.background.filter { $0.state == .inaccessible } }
    private var unreadableDirectories: [String] { model.errors["background"]?.components(separatedBy: "\n") ?? [] }

    var body: some View {
        Section {
            if model.has(.backgroundRecords) {
                Button(model.backgroundSwitchReadTitle) { model.requestBackgroundSwitches() }
                    .disabled(!model.canReadBackgroundSwitches)
                if !model.needsRegistrationRetry {
                    Button(model.registrationReadTitle) { model.requestRegistrations() }
                        .disabled(!model.canReadBackgroundSwitches)
                }
            }
        }
        if model.hasBackgroundRecordActions || !unreadableFiles.isEmpty || !unreadableDirectories.isEmpty {
            Section {
                if model.hasBackgroundRecordActions {
                    if let pending = model.pendingRegistrationCheck {
                        Button(L10n.tr("核对“\(pending.name)”…")) {
                            model.inspectBackground(.verification(pending))
                            model.requestRegistrations()
                        }.disabled(!model.canReadBackgroundSwitches)
                    }
                    if !model.unassociatedBackgroundRecords.isEmpty {
                        Button(L10n.tr("未归入项目的记录")) { model.inspectBackground(.unassociatedRecords) }
                    }
                }
                readIssues
            }
        }
        if model.has(.backgroundReset) {
            Section {
                Button(L10n.tr("重置全部后台记录…"), role: .destructive) { model.requestRegistrationReset() }
                    .disabled(!model.canResetRegistrations)
            }
        }
    }

    @ViewBuilder private var readIssues: some View {
        let files = unreadableFiles
        let directories = unreadableDirectories
        if !files.isEmpty || !directories.isEmpty {
            Menu(L10n.tr("读取问题")) {
                ForEach(directories, id: \.self) { Text($0) }
                if !directories.isEmpty && !files.isEmpty { Divider() }
                ForEach(files) { file in
                    Button(URL(fileURLWithPath: file.path).lastPathComponent) { model.inspectBackground(.file(file.id)) }
                }
            }
        }
    }
}

private struct BackgroundAppIcon: View {
    let path: String?
    let kind: BackgroundKind
    let isSettingsItem: Bool

    var body: some View {
        Group {
            if let path, FileManager.default.fileExists(atPath: path) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().scaledToFit()
            } else {
                Image(systemName: symbol).font(.system(size: 21)).foregroundStyle(.secondary)
            }
        }.frame(width: 30, height: 30).accessibilityHidden(true)
    }

    private var symbol: String {
        if isSettingsItem { return "switch.2" }
        switch kind {
        case .app: return "app.dashed"
        case .developer: return "person.crop.rectangle"
        case .agent, .loginItem: return "person.crop.circle"
        case .daemon: return "gearshape.2"
        case .helper: return "wrench.and.screwdriver"
        case .activity: return "clock"
        case .unknown: return "questionmark.app"
        }
    }
}

struct BackgroundInspector: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        switch model.backgroundInspection {
        case .application(let id):
            if let item = model.filteredBackground.first(where: { $0.id == id }) {
                application(item)
            } else {
                EmptyPage(title: L10n.tr("选择一个后台项目"), icon: "sidebar.right")
            }
        case .file(let id):
            if let file = model.background.first(where: { $0.id == id }) {
                SettingsForm(key: "background-file:" + id) {
                    Section {
                        PageLead(title: file.name, subtitle: file.category, icon: "doc")
                        BackgroundFileFacts(file: file)
                        if let owner = file.application { PathRow(title: L10n.tr("所属应用"), path: owner) }
                        if model.has(.quarantine) {
                            Button(L10n.tr("隔离文件…")) { model.requestQuarantine([file]) }
                                .disabled(!model.canQuarantine)
                        }
                    }
                }
            } else {
                EmptyPage(title: L10n.tr("项目已不在原位置"), icon: "doc")
            }
        case .verification(let target):
            verification(target)
        case .unassociatedRecords:
            unassociatedRecords
        case nil:
            EmptyPage(title: L10n.tr("选择一个后台项目"), icon: "sidebar.right")
        }
    }

    private func application(_ item: BackgroundApplication) -> some View {
        let records = item.registrations
        let components = item.components(with: model.backgroundSwitches(for: item))
        let selectable = model.requiresFileSelection(item)
        let missingPaths = item.services.reduce(into: [String: [String]]()) { result, service in
            result.merge(service.missingRegistrationPaths) { Array(Set($0 + $1)).sorted() }
        }
        return SettingsForm(key: "background-application:" + item.id) {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    BackgroundAppIcon(path: item.application, kind: item.displayKind, isSettingsItem: item.systemSwitchLabel != nil)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.listTitle).font(.title2.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let subtitle = item.isApplicationGroup ? item.rowSubtitle : item.evidenceSubtitle {
                            Text(subtitle).foregroundStyle(.secondary)
                        } else if !item.isApplicationGroup, !item.developer.isEmpty, item.developer != item.listTitle {
                            Text(item.developer).foregroundStyle(.secondary)
                        }
                    }
                }.padding(.vertical, 4)
                if let path = item.missingApplicationPath {
                    VStack(alignment: .leading, spacing: 6) {
                        StatusLabel(title: L10n.tr("应用路径缺失"), warning: true)
                        Text(path).font(.caption.monospaced()).textSelection(.enabled)
                    }.padding(.vertical, 4)
                } else if let path = item.application {
                    PathRow(title: L10n.tr("所属应用"), path: path)
                }
            }
            if model.has(.backgroundRecords), model.backgroundSwitchObservations == nil {
                Section {
                    Button(model.backgroundSwitchReadTitle) { model.requestBackgroundSwitches() }
                        .disabled(!model.canReadBackgroundSwitches)
                }
            }
            Section {
                if components.isEmpty {
                    BackgroundRuntimeStatus(runtime: item.displayedRuntime, title: item.runtimeTitle)
                }
                ForEach(components) { component in
                    BackgroundComponentRow(component: component, applicationID: item.id,
                                           showsTitle: components.count > 1 || component.title != item.listTitle)
                }
            } header: {
                Text(L10n.tr("后台组件"))
            } footer: {
                if let date = model.backgroundDate {
                    Text(L10n.tr("上次检查 \(L10n.date(date, date: .abbreviated, time: .shortened))"))
                }
            }
            if let record = item.lastActivityRecord, let date = record.lastUse {
                Section(L10n.tr("最近活动")) {
                    Text(L10n.date(date, date: .complete, time: .standard))
                        .help(record.displayTitle)
                }
            }
            if model.has(.backgroundRecords) {
                Section {
                    if let status = model.backgroundRecordReadStatus {
                        Text(status).foregroundStyle(.secondary)
                    } else if records.isEmpty {
                        Text(item.missingRegistrationTitle).foregroundStyle(.secondary)
                    } else {
                        BackgroundRegistrationList(records: records, uid: model.environment.uid, missingPaths: missingPaths)
                    }
                } header: {
                    Text(L10n.tr("后台登记"))
                } footer: {
                    if let snapshot = model.backgroundSnapshot {
                        Text(L10n.tr("读取于 \(L10n.date(snapshot.capturedAt, date: .abbreviated, time: .shortened))"))
                    }
                }
            }
            if !item.files.isEmpty {
                Section(L10n.tr("启动配置")) {
                    ForEach(item.files) { file in
                        BackgroundFileRow(file: file, selectable: selectable)
                    }
                    if model.has(.quarantine), item.files.contains(where: model.canIsolate) {
                        Button(selectable ? L10n.tr("隔离所选文件…") : L10n.tr("隔离文件…")) {
                            model.requestQuarantine()
                        }.disabled(!model.canQuarantine)
                    }
                }
            }
        }
    }

    private func verification(_ target: BackgroundRecordTarget) -> some View {
        let records = model.backgroundRecords(for: target)
        return SettingsForm(key: "background-verification") {
            Section {
                PageLead(title: target.name, subtitle: L10n.tr("macOS 后台记录"), icon: "clock.arrow.circlepath")
            }
            Section {
                if let status = model.backgroundRecordReadStatus {
                    Text(status).foregroundStyle(.secondary)
                } else if records.isEmpty {
                    Text(L10n.tr("此应用没有后台记录")).foregroundStyle(.secondary)
                } else {
                    BackgroundRegistrationList(records: records, uid: model.environment.uid)
                }
            }
        }
    }

    private var unassociatedRecords: some View {
        let query = model.backgroundQuery
        let records = model.unassociatedBackgroundRecords.filter { record in
            query.isEmpty || record.searchableText.contains { $0.localizedCaseInsensitiveContains(query) }
        }
        return SettingsForm(key: "unassociated-background-records") {
            Section(L10n.tr("未归入项目的记录")) {
                if records.isEmpty {
                    Text(L10n.tr("没有匹配的项目")).foregroundStyle(.secondary)
                } else {
                    BackgroundRegistrationList(records: records, uid: model.environment.uid)
                }
            }
        }
    }
}

private struct BackgroundFileRow: View {
    @EnvironmentObject var model: AppState
    let file: BackgroundItem
    let selectable: Bool

    var body: some View {
        let filename = URL(fileURLWithPath: file.path).lastPathComponent
        HStack(alignment: .top, spacing: 8) {
            if selectable, model.has(.quarantine) {
                Toggle(L10n.tr("选择 \(filename)"), isOn: Binding(
                    get: { model.selectedBackground.contains(file.id) },
                    set: {
                        if $0 { model.selectedBackground.insert(file.id) }
                        else { model.selectedBackground.remove(file.id) }
                    }
                )).labelsHidden().toggleStyle(.checkbox).disabled(!model.canIsolate(file) || model.busy)
            }
            DisclosureGroup {
                BackgroundFileFacts(file: file)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(filename).lineLimit(2).truncationMode(.middle)
                    Text("\(file.category) · \(file.state.title)").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.contextMenu {
            if model.has(.quarantine) {
                Button(L10n.tr("隔离文件…")) { model.requestQuarantine([file]) }
                    .disabled(!model.canSelectQuarantine || !model.canIsolate(file))
            }
        }
    }
}

private struct BackgroundFileFacts: View {
    @EnvironmentObject var model: AppState
    let file: BackgroundItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(L10n.tr("检查结果")) {
                StatusLabel(title: file.state.title, warning: file.state == .missing || file.state == .inaccessible)
            }
            if let runtime = model.backgroundFileJobs[file.path], runtime != .unknown {
                LabeledContent(L10n.tr("运行状态")) {
                    BackgroundRuntimeStatus(runtime: runtime)
                }
            }
            LabeledContent(L10n.tr("安装范围"), value: file.system ? L10n.tr("所有用户") : L10n.tr("当前用户"))
            if !file.label.isEmpty { LabeledContent(L10n.tr("项目标识")) { Text(file.label).textSelection(.enabled) } }
            if !file.explanation.isEmpty { Text(file.explanation).foregroundStyle(.secondary) }
            PathRow(title: file.kind == .helper ? L10n.tr("辅助程序") : L10n.tr("启动文件"), path: file.path)
            if let program = file.program, program != file.path { PathRow(title: L10n.tr("目标程序"), path: program) }
        }.padding(.vertical, 6)
    }
}
