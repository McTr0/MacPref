import AppKit
import MacPrefCore
import SwiftUI

private struct InputSourcePicker: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        Picker(L10n.tr("当前输入源"), selection: Binding(get: { model.keyboardID }, set: model.selectKeyboard)) {
            ForEach(model.keyboardSources) { source in
                Text(source.name).tag(source.id).disabled(source.id.isEmpty)
            }
        }
        .pickerStyle(.menu)
        .disabled(model.busy || model.keyboardSources.count < 2)
    }
}

struct InputHomePage: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        SettingsForm {
            Section { InputSourcePicker() }
            if let error = model.errors["input"] { ErrorSection(message: error, retry: { Task { await model.loadInput() } }) }
            Section {
                if model.allows(.learning) {
                    NavigationLink(value: Route.learning) { navigationRow(L10n.tr("学习数据"), detail: L10n.tr("词库与动态模型"), symbol: "externaldrive") }
                }
                if model.allows(.words) {
                    NavigationLink(value: Route.words) { navigationRow(L10n.tr("词条浏览"), detail: L10n.tr("查看与搜索已保存的词条"), symbol: "text.book.closed") }
                }
                if model.allows(.preferences) {
                    NavigationLink(value: Route.preferences) { navigationRow(L10n.tr("输入法设置"), detail: L10n.tr("词频、联想与进程重启"), symbol: "slider.horizontal.3") }
                }
                if model.allows(.diagnostics) {
                    NavigationLink(value: Route.diagnostics) { navigationRow(L10n.tr("检查与测试"), detail: L10n.tr("候选测试与学习文件对比"), symbol: "waveform.path") }
                }
            }
            if model.has(.createBackup) {
                Section {
                    Button(L10n.tr("创建输入法备份…")) { model.beginBackup() }.disabled(model.busy)
                }
            }
        }.task { await model.loadInput() }
    }
    private func navigationRow(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) { Text(title); Text(detail).font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 5)
    }
}
private struct LearningSelectionMenu: View {
    @Binding var selection: Set<StoreID>
    let eligible: Set<StoreID>

    var body: some View {
        Menu(L10n.tr("选择范围")) {
            Button(L10n.tr("全选")) { selection = eligible }
            Button(L10n.tr("取消全选")) { selection.removeAll() }.disabled(selection.isEmpty)
            Divider()
            choose(L10n.tr("全部词库"), matching: { !$0.model })
            choose(L10n.tr("全部动态模型"), matching: { $0.model })
            Divider()
            choose(L10n.tr("简体中文"), matching: { !$0.isTraditional })
            choose(L10n.tr("繁体中文"), matching: { $0.isTraditional })
        }
        .menuStyle(.button)
        .menuIndicator(.visible)
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(eligible.isEmpty)
    }

    private func choose(_ title: String, matching predicate: (StoreID) -> Bool) -> some View {
        let matches = eligible.filter(predicate)
        return Button(title) { selection = matches }.disabled(matches.isEmpty)
    }
}

struct LearningPage: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        SettingsForm {
            if let error = model.errors["input"] {
                ErrorSection(message: error, retry: { Task { await model.loadInput() } })
            } else if model.stores.isEmpty {
                ProgressView(L10n.tr("正在检查…"))
            } else {
                Section(L10n.tr("词库")) { storeRows(model.wordStores) }
                Section(L10n.tr("动态模型")) { storeRows(model.stores.filter { $0.id.model }) }
                if model.has(.clearLearning) {
                    Section {
                        HStack(spacing: 12) {
                            LearningSelectionMenu(selection: $model.selectedStores, eligible: model.clearableStores)
                            Text(model.clearableStores.isEmpty ? L10n.tr("没有可清理的数据") : L10n.count(.selected, model.selectedStores.count))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("备份并清理…")) { model.confirmation = .clear(model.selectedStores) }
                                .buttonStyle(.borderedProminent)
                                .disabled(!model.canManage(model.selectedStores, clearing: true))
                        }
                        .padding(.vertical, 4)
                        .disabled(model.busy || model.loading.contains("input"))
                    }
                }
            }
        }.task { if model.stores.isEmpty { await model.loadInput() } }
    }

    private func storeRows(_ stores: [StoreStatus]) -> some View {
        ForEach(stores) { store in
            HStack(spacing: 12) {
                if model.has(.clearLearning) {
                    Toggle(L10n.tr("选择\(store.id.title)"), isOn: Binding(
                        get: { model.selectedStores.contains(store.id) },
                        set: { checked in
                            if checked { model.selectedStores.insert(store.id) }
                            else { model.selectedStores.remove(store.id) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .disabled(model.busy || model.loading.contains("input") || store.state != .ready)
                }
                NavigationLink(value: Route.store(store.id)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.id.learningTitle)
                            if store.state == .ready || store.state == .locked {
                                Text(storeSummary(store)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if store.state != .ready {
                            StatusLabel(title: store.state.title, warning: store.state != .missing)
                        }
                    }
                    .frame(minHeight: 34)
                    .padding(.vertical, 3)
                }
            }
        }
    }
}

struct InputDiskAccessNotice: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(L10n.tr("学习数据访问受限")).font(.headline)
            } icon: {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
            }
            Button(L10n.tr("打开完全磁盘访问权限…"), action: openFullDiskAccessSettings)
                .buttonStyle(.borderedProminent)
                .disabled(model.environment.fixture)
        }.padding(.vertical, 5)
    }
}

func backupSelectionIssue(_ ids: Set<StoreID>, stores: [StoreStatus]) -> String? {
    if ids.isEmpty { return L10n.tr("请选择需要管理的数据源。") }
    let selected = stores.filter { ids.contains($0.id) }
    if selected.count != ids.count { return L10n.tr("正在检查所选数据源。") }
    if selected.contains(where: { $0.state == .denied }) { return L10n.tr("所选数据访问受限") }
    if selected.contains(where: { $0.state == .unsupported }) { return L10n.tr("所选数据格式未知") }
    if selected.allSatisfy({ $0.state == .missing }) { return L10n.tr("所选数据尚未生成") }
    return nil
}
private func storeSummary(_ store: StoreStatus) -> String {
    let bytes = ByteCountFormatter.string(fromByteCount: store.bytes, countStyle: .file)
    return store.count.map { L10n.count(.entries, $0) + " · " + bytes } ?? bytes
}
struct StoreDetailPage: View {
    @EnvironmentObject var model: AppState
    let id: StoreID
    var body: some View {
        if let store = model.stores.first(where: { $0.id == id }) {
            let canBrowse = model.has(.inputWords) && store.canBrowseWords
            let canBackUp = model.has(.createBackup) && model.canManage([id], clearing: false)
            let canClear = model.has(.clearLearning) && model.canManage([id], clearing: true)
            SettingsForm {
                Section { PageLead(title: id.title, subtitle: id.model ? L10n.tr("影响候选排序的动态语言模型。") : L10n.tr("系统输入法保存的学习词条。"), icon: id.model ? "waveform.path" : "text.book.closed") }
                if canBrowse || canBackUp || canClear {
                    Section {
                        HStack(spacing: 12) {
                            if canBrowse {
                                Button(L10n.tr("浏览词条")) { model.wordStore = id; model.push(.words) }
                            }
                            if canBackUp {
                                Button(L10n.tr("创建输入法备份…")) { model.beginBackup([id]) }
                            }
                            if canClear {
                                Button(L10n.tr("备份并清理…")) { model.confirmation = .clear([id]) }
                            }
                        }.buttonStyle(.bordered).disabled(model.busy)
                    }
                }
                Section {
                    LabeledContent(L10n.tr("状态")) { StatusLabel(title: store.state.title, warning: [.denied, .unsupported, .locked].contains(store.state)) }
                    if let count = store.count { LabeledContent(L10n.tr("词条数"), value: count.formatted()) }
                    LabeledContent(L10n.tr("数据大小"), value: ByteCountFormatter.string(fromByteCount: store.bytes, countStyle: .file))
                    PathRow(title: L10n.tr("数据位置"), path: store.path)
                    if store.state == .unsupported, !store.detail.isEmpty {
                        Text(store.detail).foregroundStyle(.secondary)
                    }
                }
            }
        } else { EmptyPage(title: L10n.tr("尚未读取数据"), icon: "externaldrive") }
    }
}
struct WordsPage: View {
    @EnvironmentObject var model: AppState

    private var result: WordResults? { model.visibleWordResults }

    var body: some View {
        ZStack {
            if let result, !result.entries.isEmpty {
                wordTable(result)
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.browsingWordStores) { await model.prepareWords() }
    }

    private func wordTable(_ page: WordResults) -> some View {
        let sources = model.browsingWordStores.map(\.rawValue).joined(separator: ",")
        let scrollKey = "words:\(sources):\(model.appliedWordQuery):\(page.offset)"
        return Table(page.entries, selection: $model.selectedWords, columnCustomization: model.tableColumnLayout(WordEntry.self, key: "words")) {
            TableColumn(L10n.tr("词条")) { entry in
                Text(entry.text).lineLimit(1).help(entry.text).frame(minHeight: 36)
            }.width(min: 130, ideal: 310).rememberWidth(as: "word")
            TableColumn(L10n.tr("输入编码")) { entry in
                Text(entry.reading).lineLimit(1).help(entry.reading)
            }.width(min: 130, ideal: 245).rememberWidth(as: "reading")
            TableColumn(L10n.tr("词库")) { entry in
                if let store = entry.id.store { Text(store.learningTitle).foregroundStyle(.secondary) }
            }.width(min: 100, ideal: 145).rememberWidth(as: "store")
        }
        .workspaceTable()
        .accessibilityLabel(L10n.tr("学习词条"))
        .contextMenu(forSelectionType: WordEntry.ID.self) { selection in
            if !selection.isEmpty {
                Button(L10n.tr("复制所选")) { model.copyWords(selection) }
            }
        }
        .onCopyCommand(perform: model.selectedWords.isEmpty ? nil : {
            let text = model.wordCopyText(model.selectedWords)
            return text.isEmpty ? [] : [NSItemProvider(object: text as NSString)]
        })
        .modifier(RememberScroll(memory: model.scrollMemory(scrollKey)))
    }

    @ViewBuilder private var emptyState: some View {
        let error = model.errors["input"] ?? (model.appliedWordStores == model.browsingWordStores ? model.errors["words"] : nil)
        if let error {
            ContentUnavailableView {
                Label(L10n.tr("无法读取词库"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button(L10n.tr("重试")) { Task { await model.reloadCurrentList() } }
            }
        } else if model.stores.isEmpty || model.loading.contains("words") || (model.canBrowseSelectedWords && result == nil) {
            ProgressView(L10n.tr("正在读取词条…"))
        } else if !model.canBrowseSelectedWords {
            let selected = model.wordStore.flatMap { id in model.wordStores.first { $0.id == id } }
            let denied = model.filteredWordStores.contains { $0.state == .denied }
            let unsupported = model.filteredWordStores.contains { $0.state == .unsupported }
            ContentUnavailableView {
                Label(selected?.id.title ?? L10n.tr("没有可浏览的词库"), systemImage: denied ? "lock" : "text.book.closed")
            } description: {
                if denied { Text(L10n.tr("词库访问受限")) }
                else if unsupported { Text(L10n.tr("所选数据格式未知")) }
                else { Text(L10n.tr("尚未生成或已经清理")) }
            } actions: {
                if denied {
                    Button(L10n.tr("打开完全磁盘访问权限…"), action: openFullDiskAccessSettings)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.environment.fixture)
                }
                if model.wordStore != nil {
                    Button(L10n.tr("显示全部词库")) { model.wordStore = nil }
                }
            }
        } else if model.appliedWordQuery.isEmpty {
            EmptyPage(title: L10n.tr("词库中还没有词条"), icon: "book.closed")
        } else {
            ContentUnavailableView {
                Label(L10n.tr("没有匹配的词条"), systemImage: "magnifyingglass")
            } actions: {
                Button(L10n.tr("清除搜索")) {
                    model.wordQuery = ""
                    model.searchPresented = false
                    Task { await model.browse() }
                }.disabled(model.busy)
            }
        }
    }
}

struct WordPagination: View {
    @EnvironmentObject var model: AppState
    let result: WordResults

    var body: some View {
        let pageSize = WordResults.pageSize
        HStack(spacing: 8) {
            Button(L10n.tr("上一页"), systemImage: "chevron.left") {
                Task { await model.browse(offset: max(0, result.offset - pageSize)) }
            }.disabled(result.offset == 0).help(L10n.tr("上一页"))
            Text("\(result.offset + 1)–\(result.offset + result.entries.count) / \(result.total.formatted())")
                .monospacedDigit().font(.callout)
            Button(L10n.tr("下一页"), systemImage: "chevron.right") {
                Task { await model.browse(offset: result.offset + pageSize) }
            }.disabled(result.offset + result.entries.count >= result.total).help(L10n.tr("下一页"))
        }
        .labelStyle(.iconOnly)
        .disabled(!model.canReloadCurrentList || model.appliedWordQuery != model.wordQuery)
    }
}

struct WordPageActions: View {
    let result: WordResults
    var body: some View {
        if !result.unreadableStores.isEmpty || result.undecodable > 0 {
            Section {
                Menu(L10n.tr("读取问题")) {
                    if !result.unreadableStores.isEmpty {
                        Section(L10n.tr("部分词库无法读取")) {
                            ForEach(result.unreadableStores) { Text($0.learningTitle) }
                        }
                    }
                    if result.undecodable > 0 { Text(L10n.count(.undecodableEntries, result.undecodable)) }
                }
            }
        }
    }
}

extension StoreStatus {
    var wordFilterTitle: String {
        let detail = canBrowseWords ? count.map { L10n.count(.entries, $0) } : nil
        return id.learningTitle + " · " + (detail ?? state.title)
    }
}

private extension StoreID {
    var learningTitle: String {
        switch self {
        case .simplifiedWords: return L10n.tr("简体拼音")
        case .traditionalWords: return L10n.tr("繁体拼音")
        case .strokeWords: return L10n.tr("简体笔画")
        case .simplifiedModel: return L10n.tr("简体中文")
        case .traditionalModel: return L10n.tr("繁体中文")
        }
    }
}
struct InputPreferencesPage: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        SettingsForm {
            if let error = model.errors["input"] { ErrorSection(message: error) }
            if model.has(.inputPreferences) {
                Section {
                    Toggle(L10n.tr("根据使用调整词频"), isOn: Binding(get: { model.preferences?.frequency ?? true }, set: { model.setPreference("adjustWordFrequency", $0) }))
                        .toggleStyle(.switch)
                        .disabled(model.busy || model.preferences == nil)
                    Toggle(L10n.tr("显示联想词语"), isOn: Binding(get: { model.preferences?.association ?? true }, set: { model.setPreference("showAssociatedWords", $0) }))
                        .toggleStyle(.switch)
                        .disabled(model.busy || model.preferences == nil)
                }
            }
            if model.has(.restartInput) {
                Section {
                    Picker(L10n.tr("输入法"), selection: $model.restartFamily) { Text(L10n.tr("简体中文")).tag("SCIM"); Text(L10n.tr("繁体中文")).tag("TCIM") }.disabled(model.busy)
                    HStack { Text(L10n.tr("重新启动输入法进程")); Spacer(); Button(L10n.tr("重启…")) { model.confirmation = .restart(model.restartFamily) }.disabled(model.busy) }
                } header: { Text(L10n.tr("重新启动")) }
            }
        }.task { if model.preferences == nil { await model.loadInput() } }
    }
}
struct DiagnosticsPage: View {
    @EnvironmentObject var model: AppState
    var body: some View {
        SettingsForm {
            if model.modules.plan(.candidateTest, "test") == ["candidateInput"] {
                Section {
                    InputSourcePicker()
                    TextField(L10n.tr("候选测试"), text: $model.probe, prompt: Text(L10n.tr("输入拼音或双拼，观察候选"))).labelsHidden().textFieldStyle(.roundedBorder).disabled(model.busy).accessibilityLabel(L10n.tr("候选测试输入框"))
                    Button(L10n.tr("清空")) { NSApp.keyWindow?.makeFirstResponder(nil); model.probe = "" }.disabled(model.probe.isEmpty)
                } header: { Text(L10n.tr("候选测试")) }
            }
            if model.has(.fileComparison) {
                Section {
                    ViewThatFits(in: .horizontal) {
                        HStack { comparisonTitle.fixedSize(); Spacer(); comparisonActions }
                        VStack(alignment: .leading, spacing: 10) { comparisonTitle; comparisonActions }
                    }.padding(.vertical, 4)
                    if let comparison = model.comparison {
                        ForEach(comparison) { value in
                            let before = model.baseline?.first { $0.id == value.id }
                            HStack { Text(value.id.title); Spacer(); Text(comparisonText(before: before, after: value)).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if let error = model.errors["snapshot"] { ErrorSection(message: error) }
        }
    }
    private var comparisonTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.tr("学习文件变化"))
            if let date = model.baselineDate {
                Text(L10n.tr("参照：\(L10n.date(date, date: .abbreviated, time: .shortened))"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var comparisonActions: some View {
        HStack {
            Button(model.baseline == nil ? L10n.tr("记录状态") : L10n.tr("重新记录")) {
                Task { await model.snapshot(compare: false) }
            }
            if model.baseline != nil {
                Button(L10n.tr("对比变化")) { Task { await model.snapshot(compare: true) } }
                Button(L10n.tr("清除记录"), action: model.clearComparison)
                    .help(L10n.tr("仅清除参照和对比结果"))
            }
        }
        .buttonStyle(.bordered)
        .disabled(model.busy || model.loading.contains("snapshot"))
        .fixedSize()
    }
    private func comparisonText(before: FileComparison?, after: FileComparison) -> String {
        let pair = ["before": before?.state.rawValue ?? "", "after": after.state.rawValue,
                    "oldDigest": before?.digest ?? "", "newDigest": after.digest ?? ""]
        switch model.modules.plan(.fileComparison, "compare", pair).first {
        case "noBaseline": return L10n.tr("参照不完整")
        case "absent": return L10n.tr("仍无数据")
        case "removed": return L10n.tr("已移除")
        case "created": return L10n.tr("新生成")
        case "unchanged": return L10n.tr("未变化")
        case "changed": return L10n.tr("内容已变化")
        default: return L10n.tr("无法比较")
        }
    }
}
