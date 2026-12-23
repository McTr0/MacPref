import AppKit
import Carbon
import MacPrefCore
import SwiftUI

struct WorkspaceView: View {
    @EnvironmentObject var model: AppState
    @Environment(\.appearsActive) private var appearsActive
    private let sidebarAreas: [Area] = [.background, .wifi, .associations, .input, .backups]

    var body: some View {
        let area = model.area
        let hasBackupReadWarning = area == .backups && model.route == nil && !model.records.isEmpty && model.hasUnreadableBackups
        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            List(selection: $model.selection) {
                ForEach(sidebarAreas.filter(model.available), content: sidebarRow)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                SettingsLink {
                    Label(L10n.tr("设置…"), systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8).padding(.horizontal, 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6).padding(.bottom, 6)
                .help(L10n.tr("设置…") + "  ⌘,")
            }
            .navigationTitle(L10n.tr("MacPref"))
            .navigationSplitViewColumnWidth(min: 172, ideal: 202, max: 260)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            NavigationStack(path: Binding(get: { model.paths[area] ?? [] }, set: { if model.area == area { model.paths[area] = $0 } })) {
                rootPage
                    .navigationTitle(model.associationDetail?.name ?? area.title)
                    .navigationDestination(for: Route.self) { route in
                        destination(route)
                            .navigationTitle(route.title)
                    }
            }
            .id(area)
        }
        .navigationSplitViewStyle(.prominentDetail)
        .toolbarVisibility(.visible, for: .windowToolbar)
        .toolbar {
            if hasBackupReadWarning || model.environment.fixture {
                ToolbarItem(placement: .status) {
                    if hasBackupReadWarning {
                        let title = L10n.tr("部分备份无法读取")
                        Label(title, systemImage: "exclamationmark.triangle")
                            .labelStyle(.iconOnly).foregroundStyle(Color.orange).help(title)
                    } else {
                        Text(L10n.tr("测试数据")).foregroundStyle(.secondary)
                    }
                }
            }
            workspaceToolbar
        }
        .focusedSceneValue(\.macPrefWorkspace, true)
        .frame(minWidth: 780, minHeight: 530)
        .onChange(of: model.area) { model.searchPresented = false }
        .onChange(of: model.route) { model.searchPresented = false }
        .onChange(of: model.associationView) { model.searchPresented = false }
        .onChange(of: model.associationDetail) { model.searchPresented = false }
        .sheet(item: $model.confirmation) { ConfirmationView(action: $0) }
        .sheet(isPresented: $model.composingBackup) { BackupComposer() }
        .backgroundAuthorizationSheet()
        .task(id: appearsActive ? model.pendingPermission : nil) {
            guard appearsActive, let permission = model.pendingPermission else { return }
            try? await Task.sleep(for: .milliseconds(150))
            guard appearsActive, !Task.isCancelled else { return }
            model.offerPermission(permission)
        }
        .alert(model.actionIssue?.title ?? "", isPresented: Binding(
            get: { model.actionIssue != nil },
            set: { if !$0 { model.actionIssue = nil } }
        ), presenting: model.actionIssue) { issue in
            ForEach(issue.backups, id: \.self) { backup in
                Button(backup.actionTitle(multiple: issue.backups.count > 1)) { model.openMaintenanceBackup(backup) }
            }
            if let permission = issue.permission {
                Button(L10n.tr("打开系统设置…")) { model.respond(to: permission, proceed: true) }
                Button(L10n.tr("稍后"), role: .cancel) { model.respond(to: permission, proceed: false) }
            } else {
                Button(L10n.tr("好"), role: .cancel) {}
            }
        } message: { issue in
            if issue.permission?.needsReauthorizationHint == true {
                Text(issue.detail + "\n\n" + L10n.tr("若列表中已有旧版 MacPref，请移除旧项后重新添加当前应用。"))
            } else {
                Text(issue.detail)
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String))) { _ in model.updateKeyboard() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String))) { _ in model.updateKeyboard() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !model.busy else { return }
            Task {
                switch model.area {
                case .background:
                    await model.refreshVisibleBackgroundSwitches()
                    await model.loadBackground()
                case .wifi: await model.loadWiFi()
                case .input:
                    await model.loadInput()
                case .backups:
                    model.refreshBackgroundSwitchAccess()
                    await model.loadRecords()
                    if model.composingBackup { await model.loadInput() }
                case .associations:
                    if model.canReloadCurrentList, model.confirmation == nil { await model.loadAssociations() }
                }
            }
        }
    }
    private func sidebarRow(_ area: Area) -> some View {
        Label(area.title, systemImage: area.icon).tag(area)
    }
    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
        if model.area == .associations, model.canSearch {
            associationToolbar
        } else {
            pageToolbar
        }
        if let search = searchTarget {
            separatedItem {
                SearchControl(text: search.text, isPresented: $model.searchPresented, prompt: search.prompt,
                              focusRequest: model.searchFocusRequest, submit: submitSearch,
                              clearResults: clearSubmittedSearch)
            }
        }
        if model.area == .background && model.route == nil {
            separatedItem {
                let title = model.backgroundInspectorPresented ? L10n.tr("隐藏详情") : L10n.tr("显示详情")
                Button(title, systemImage: "sidebar.right") { model.backgroundInspectorPresented.toggle() }
                    .labelStyle(.iconOnly)
                    .help(title)
            }
        }
    }

    @ToolbarContentBuilder private var pageToolbar: some ToolbarContent {
        if model.showsAccessibilityButton {
            separatedItem {
                Button(L10n.tr("授权辅助功能…"), systemImage: "lock.open") {
                    model.openBackgroundSwitchAuthorization(model.area == .background ? .readSwitches : .workspace)
                }
                    .labelStyle(.titleAndIcon)
                    .help(L10n.tr("后台开关需要辅助功能权限"))
                    .disabled(model.busy)
            }
        }
        if model.needsLearningAccess && (model.route != .words || model.canBrowseSelectedWords) {
            separatedItem {
                Button(L10n.tr("授权学习数据…"), systemImage: "lock.open", action: openFullDiskAccessSettings)
                    .labelStyle(.titleAndIcon)
                    .help(L10n.tr("打开完全磁盘访问权限…"))
                    .disabled(model.busy)
            }
        }
        if model.route == .words {
            wordToolbar
        } else if model.route == nil {
            switch model.area {
            case .background: backgroundToolbar
            case .wifi: wifiToolbar
            case .backups: backupToolbar
            case .associations, .input: ToolbarSpacer(.flexible, placement: .primaryAction)
            }
        } else if model.area == .associations || model.area == .input {
            // Keep the unified toolbar height on pages without actions.
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
    }

    @ToolbarContentBuilder private var backgroundToolbar: some ToolbarContent {
        if model.needsRegistrationRetry {
            separatedItem {
                Button(model.registrationReadTitle, systemImage: "lock.open", action: model.requestRegistrations)
                    .labelStyle(.titleAndIcon)
                    .disabled(!model.canReadBackgroundSwitches)
            }
        }
        separatedItem {
            filterMenu(active: model.hasBackgroundFilter) { BackgroundFilters() }
        }
        separatedItem {
            actionsMenu { BackgroundActions() }
        }
    }

    @ToolbarContentBuilder private var wifiToolbar: some ToolbarContent {
        if model.wifiSnapshot?.networks.contains(where: { $0.ssid.isEmpty }) == true {
            separatedItem {
                WiFiNameAction(access: model.wifiLocationAccess).labelStyle(.titleAndIcon)
            }
        }
        separatedItem {
            filterMenu(active: model.wifiFilter != "all") {
                WiFiFilterPicker(selection: $model.wifiFilter).pickerStyle(.inline)
            }
        }
        separatedItem {
            actionsMenu { WiFiActions() }
        }
    }

    @ToolbarContentBuilder private var associationToolbar: some ToolbarContent {
        if model.associationDetail != nil {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.openWith.detailApplication = nil
                } label: {
                    Label(L10n.tr("返回应用列表"), systemImage: "chevron.backward").labelStyle(.iconOnly)
                }
                .keyboardShortcut("[", modifiers: .command)
                .help(L10n.tr("返回应用列表"))
            }
        } else {
            separatedItem {
                Picker(L10n.tr("查看方式"), selection: $model.associationView) {
                    Text(L10n.tr("按类型")).tag(AssociationViewMode.types)
                    Text(L10n.tr("按应用")).tag(AssociationViewMode.applications)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
        }
        let detail = model.associationDetail != nil
        let apps = model.associationView == .applications
        let filter = detail ? $model.openWith.detailFilter : (apps ? $model.openWith.appFilter : $model.openWith.typeFilter)
        separatedItem {
            filterMenu(active: filter.wrappedValue != .all) {
                Picker(L10n.tr("筛选"), selection: filter) {
                    Text(L10n.tr("全部")).tag(AssociationFilter.all)
                    if detail {
                        Text(L10n.tr("默认打开")).tag(AssociationFilter.assigned)
                        Text(L10n.tr("其他可打开类型")).tag(AssociationFilter.unassigned)
                    } else if apps {
                        Text(L10n.tr("有默认类型")).tag(AssociationFilter.assigned)
                        Text(L10n.tr("无默认类型")).tag(AssociationFilter.unassigned)
                    } else {
                        Text(L10n.tr("已设默认应用")).tag(AssociationFilter.assigned)
                        Text(L10n.tr("未设默认应用")).tag(AssociationFilter.unassigned)
                    }
                }.pickerStyle(.inline)
            }
        }
        separatedItem {
            actionsMenu {
                if let app = model.associationDetail {
                    Button(L10n.tr("在 Finder 中显示")) { reveal(app.id) }
                } else {
                    Button(L10n.tr("按文件查找…")) { model.chooseFileType() }.disabled(!model.canReloadCurrentList)
                    if model.allows(.advanced) {
                        Button(L10n.tr("高级修复")) { model.push(.advanced) }
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder private var backupToolbar: some ToolbarContent {
        separatedItem {
            filterMenu(active: model.recordFilter != "all") {
                BackupFilterPicker(selection: $model.recordFilter).pickerStyle(.inline)
            }
        }
        separatedItem {
            actionsMenu {
                Button(L10n.tr("查看详情")) {
                    if let route = model.selectedDetail { model.push(route) }
                }.disabled(model.selectedDetail == nil)
            }
        }
    }

    @ToolbarContentBuilder private var wordToolbar: some ToolbarContent {
        if let result = model.visibleWordResults, result.total > WordResults.pageSize {
            separatedItem { WordPagination(result: result) }
        }
        if !model.wordStores.isEmpty {
            separatedItem {
                filterMenu(active: model.wordStore != nil) {
                    Picker(L10n.tr("词库"), selection: $model.wordStore) {
                        Text(L10n.tr("全部词库")).tag(nil as StoreID?)
                        ForEach(model.wordStores) { store in
                            Text(store.wordFilterTitle).tag(Optional(store.id))
                        }
                    }.pickerStyle(.inline)
                }.disabled(model.busy)
            }
        }
        separatedItem {
            actionsMenu {
                if let result = model.visibleWordResults {
                    WordPageActions(result: result)
                }
            }
        }
    }

    private func filterMenu<Content: View>(active: Bool, @ViewBuilder content: () -> Content) -> some View {
        IconMenu(title: L10n.tr("筛选"), symbol: "line.3.horizontal.decrease", emphasized: active, content: content)
    }

    private func actionsMenu<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        IconMenu(title: L10n.tr("更多操作"), symbol: "ellipsis") {
            Section {
                if let action = model.area.systemSettingsAction {
                    Button(L10n.tr("在系统设置中打开"), action: action)
                        .disabled(model.environment.fixture)
                }
                Button(L10n.tr("刷新")) { Task { await model.reloadCurrentList() } }
                    .disabled(!model.canReloadCurrentList)
            }
            content()
        }
    }

    @ToolbarContentBuilder private func separatedItem<Content: View>(
        @ViewBuilder _ content: () -> Content
    ) -> some ToolbarContent {
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction, content: content)
    }

    private var searchTarget: (text: Binding<String>, prompt: String)? {
        guard model.canSearch else { return nil }
        if model.route == .words { return ($model.wordQuery, L10n.tr("搜索词条或编码")) }
        switch model.area {
        case .background: return ($model.backgroundQuery, L10n.tr("搜索应用、名称或路径"))
        case .wifi: return ($model.wifiQuery, L10n.tr("搜索已保存的热点"))
        case .backups: return ($model.recordQuery, L10n.tr("搜索备份"))
        case .associations:
            if model.associationDetail != nil { return ($model.openWith.detailQuery, L10n.tr("搜索扩展名、类型或默认应用")) }
            if model.associationView == .applications { return ($model.openWith.appQuery, L10n.tr("搜索应用、标识或路径")) }
            return ($model.openWith.typeQuery, L10n.tr("搜索扩展名、类型或默认应用"))
        case .input: return nil
        }
    }

    private func submitSearch() {
        if model.area == .associations, model.route == nil, model.associationView == .types {
            let text = model.openWith.typeQuery
            if let ext = AssociationService.normalize(text),
               text.hasPrefix(".") || model.openWith.catalog?.types.contains(where: { $0.extensions.contains(ext) }) == true
                || model.openWith.types(for: nil).isEmpty {
                model.findFileType(text)
            }
            return
        }
        guard model.route == .words, model.canBrowseSelectedWords, !model.busy else { return }
        Task { await model.browse() }
    }

    private func clearSubmittedSearch() {
        if model.route == .words, !model.appliedWordQuery.isEmpty { submitSearch() }
    }
    @ViewBuilder private var rootPage: some View {
        switch model.area {
        case .background: BackgroundPage()
        case .associations: if model.has(.fileDefaults) { AssociationsPage() } else { AdvancedPage() }
        case .wifi: WiFiPage(access: model.wifiLocationAccess)
        case .input: InputHomePage()
        case .backups: BackupsPage()
        }
    }
    @ViewBuilder private func destination(_ route: Route) -> some View {
        if model.allows(route) { switch route {
        case .advanced: AdvancedPage()
        case .learning: LearningPage()
        case .words: WordsPage()
        case .preferences: InputPreferencesPage()
        case .diagnostics: DiagnosticsPage()
        case .store(let id): StoreDetailPage(id: id)
        case .record(let id, let system): RecordDetailPage(id: id, system: system)
        } }
    }
}

struct IconMenu<Content: View>: View {
    let title: String
    let symbol: String
    var emphasized = false
    @ViewBuilder let content: Content

    var body: some View {
        Menu {
            content
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .foregroundStyle(emphasized ? Color.accentColor : Color.primary)
        }
        .menuIndicator(.hidden)
        .help(title)
    }
}

struct SearchControl: View {
    @Binding var text: String
    @Binding var isPresented: Bool
    let prompt: String
    var focusRequest: UUID? = nil
    var width: CGFloat = 190
    var submit: () -> Void = {}
    var clearResults: () -> Void = {}

    var body: some View {
        if isPresented || !text.isEmpty {
            ToolbarSearchField(
                text: $text, prompt: prompt, autofocus: isPresented, focusRequest: focusRequest,
                submit: submit, close: closeSearch, keepOpen: { isPresented = true },
                clearResults: clearResults, dismissIfEmpty: dismissEmptySearch
            ).frame(width: width)
        } else {
            Button { isPresented = true } label: {
                Label(L10n.tr("查找"), systemImage: "magnifyingglass").labelStyle(.iconOnly)
            }.help(L10n.tr("查找"))
        }
    }

    private func closeSearch() {
        if !text.isEmpty { text = "" }
        isPresented = false
        clearResults()
    }

    private func dismissEmptySearch() {
        if isPresented, text.isEmpty { isPresented = false }
    }
}

private struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let autofocus: Bool
    let focusRequest: UUID?
    let submit: () -> Void
    let close: () -> Void
    let keepOpen: () -> Void
    let clearResults: () -> Void
    let dismissIfEmpty: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        let coordinator = context.coordinator
        coordinator.field = field
        field.delegate = coordinator
        field.target = coordinator
        field.action = #selector(Coordinator.submitSearch(_:))
        field.sendsWholeSearchString = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.windowDidResignKey(_:)),
                                               name: NSWindow.didResignKeyNotification, object: nil)
        coordinator.observeOutsideClicks()
        return field
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator, name: NSWindow.didResignKeyNotification, object: nil)
        if let monitor = coordinator.mouseMonitor { NSEvent.removeMonitor(monitor) }
        field.wantsFocus = false
        field.delegate = nil
        field.target = nil
        coordinator.field = nil
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        if field.stringValue != text { field.stringValue = text }
        if autofocus && (!context.coordinator.didRequestFocus || focusRequest != context.coordinator.lastFocusRequest) {
            context.coordinator.didRequestFocus = true
            context.coordinator.lastFocusRequest = focusRequest
            field.wantsFocus = field.currentEditor() == nil
            field.focusIfNeeded()
        }
    }

    final class Field: NSSearchField {
        var wantsFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusIfNeeded()
        }

        func focusIfNeeded() {
            guard wantsFocus, window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.wantsFocus, self.window?.makeFirstResponder(self) == true else { return }
                self.wantsFocus = false
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ToolbarSearchField
        weak var field: Field?
        var didRequestFocus = false
        var lastFocusRequest: UUID?
        var mouseMonitor: Any?

        init(_ parent: ToolbarSearchField) { self.parent = parent }

        func observeOutsideClicks() {
            // An empty AppKit field may never begin editing. Clicking blank space
            // or a toolbar button may also leave its field editor as first responder.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let field, event.window === field.window, field.stringValue.isEmpty,
                      !field.bounds.contains(field.convert(event.locationInWindow, from: nil)) else { return event }
                scheduleEmptyDismissal(outside: true)
                return event
            }
        }

        @objc func submitSearch(_ sender: NSSearchField) {
            updateText(from: sender)
            if !sender.stringValue.isEmpty { parent.submit() }
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            updateText(from: field)
        }

        private func updateText(from field: NSSearchField) {
            guard parent.text != field.stringValue else { return }
            if !parent.autofocus { parent.keepOpen() }
            parent.text = field.stringValue
            if field.stringValue.isEmpty { parent.clearResults() }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            scheduleEmptyDismissal()
        }

        @objc func windowDidResignKey(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, field?.window === window else { return }
            scheduleEmptyDismissal()
        }

        private func scheduleEmptyDismissal(outside: Bool = false) {
            let request = parent.focusRequest
            DispatchQueue.main.async { [weak self] in
                guard let self, let field, let window = field.window, parent.focusRequest == request,
                      field.stringValue.isEmpty, outside || field.currentEditor() == nil || !window.isKeyWindow else { return }
                field.wantsFocus = false
                parent.dismissIfEmpty()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.close()
            default: return false
            }
            return true
        }
    }
}

struct SettingsForm<Content: View>: View {
    @EnvironmentObject var model: AppState
    let content: Content
    let key: String
    init(key: String? = nil, file: String = #fileID, line: Int = #line, @ViewBuilder content: () -> Content) {
        self.key = key ?? file + ":" + String(line); self.content = content()
    }
    var body: some View {
        Form { content }.formStyle(.grouped).modifier(RememberScroll(memory: model.scrollMemory(key)))
            .frame(maxWidth: 760).frame(maxWidth: .infinity)
    }
}

extension View {
    func workspaceTable() -> some View {
        tableStyle(.inset).alternatingRowBackgrounds(.enabled)
    }
}

extension TableColumnContent {
    @MainActor
    func rememberWidth(as id: String) -> some TableColumnContent<TableRowValue, TableColumnSortComparator> {
        customizationID(id).disabledCustomizationBehavior([.reorder, .visibility])
    }
}

final class ScrollMemory: ObservableObject {
    @Published var position = ScrollPosition(y: 0)
    var offset: CGFloat = 0
    var recording = false
}
struct RememberScroll: ViewModifier {
    @ObservedObject var memory: ScrollMemory
    func body(content: Content) -> some View {
        content.scrollPosition($memory.position)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, value in
                if memory.recording { memory.offset = max(0, value) }
            }
            .onAppear {
                memory.recording = false
                memory.position.scrollTo(y: memory.offset)
                DispatchQueue.main.async { memory.recording = true }
            }
            .onDisappear { memory.recording = false; memory.position.scrollTo(y: memory.offset) }
    }
}
struct PageLead: View {
    let title: String
    let subtitle: String
    let icon: String
    var body: some View {
        HStack(alignment: .center, spacing: 13) {
            Image(systemName: icon).font(.title2).foregroundStyle(.secondary).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}
struct StatusLabel: View {
    let title: String
    var warning = false
    var body: some View {
        HStack(spacing: 5) { if warning { Image(systemName: "exclamationmark.circle") }; Text(title) }.font(.callout).foregroundStyle(warning ? Color.orange : .secondary)
            .accessibilityElement(children: .ignore).accessibilityLabel(title)
    }
}
struct ErrorSection: View {
    let message: String
    var retry: (() -> Void)? = nil
    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
                if let retry { Button(L10n.tr("重试"), action: retry) }
            }.padding(.vertical, 4)
        }
    }
}
struct PathRow: View {
    let title: String
    let path: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title); Spacer(); Button { reveal(path) } label: { Image(systemName: "folder") }.buttonStyle(.borderless).help(L10n.tr("在 Finder 中显示")).accessibilityLabel(L10n.tr("在 Finder 中显示\(title)")) }
            Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }
}
struct EmptyPage: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var body: some View { ContentUnavailableView(title, systemImage: icon, description: subtitle.map { Text($0) }) }
}
