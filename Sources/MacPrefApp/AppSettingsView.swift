import AppKit
import MacPrefCore
import SwiftUI

struct AppSettingsView: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        TabView {
            Tab(L10n.tr("通用"), systemImage: "gearshape") {
                Form {
                    Section {
                        Picker(L10n.tr("界面语言"), selection: Binding(get: { model.languagePreference }, set: { model.setLanguage($0) })) {
                            ForEach(InterfaceLanguage.allCases) { Text($0.title).tag($0) }
                        }.disabled(model.busy)
                    }
                    Section {
                        LabeledContent("MacPref", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L10n.tr("开发版"))
                        LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                    }
                }.formStyle(.grouped)
            }
            Tab(L10n.tr("权限"), systemImage: "lock.shield") {
                PermissionsSettingsView(wifiAccess: model.wifiLocationAccess)
            }
            Tab(L10n.tr("功能模块"), systemImage: "square.grid.2x2") {
                ModulePage()
            }
            Tab(L10n.tr("存储"), systemImage: "internaldrive") {
                Form {
                    Section(L10n.tr("个人数据")) {
                        PathRow(title: L10n.tr("MacPref 目录"), path: model.environment.userData.path)
                    }
                    Section(L10n.tr("系统文件备份")) {
                        PathRow(title: L10n.tr("MacPref 目录"), path: model.environment.backupRoot(system: true).path)
                    }
                }.formStyle(.grouped)
            }
        }
        .frame(width: 600, height: 446)
    }
}

private struct PermissionsSettingsView: View {
    @EnvironmentObject var model: AppState
    @ObservedObject var wifiAccess: WiFiLocationAccess

    private var checksInputData: Bool {
        model.has(.learningStores) || model.has(.inputWords) || model.has(.createBackup) || model.has(.fileComparison)
    }
    private var inputAccessLimited: Bool { model.stores.contains { $0.state == .denied } }
    private var administratorActions: [String] {
        var names: [String] = []
        if model.has(.backgroundRecords) { names.append(L10n.tr("读取后台信息")) }
        if model.has(.backgroundReset) { names.append(FeatureID.backgroundReset.title) }
        if model.has(.quarantine) || model.records.contains(where: \.system) {
            names.append(L10n.tr("系统后台文件隔离与恢复"))
        }
        return names
    }
    private var changesNetworks: Bool { model.has(.wifiAutoJoin) || model.has(.wifiRemoval) }

    var body: some View {
        Form {
            if model.showsBackgroundSwitchPermission || model.has(.wifiInventory) || checksInputData {
                Section(L10n.tr("隐私权限")) {
                    if model.showsBackgroundSwitchPermission {
                        let allowed = model.backgroundSwitchAccessGranted
                        permission(L10n.tr("辅助功能"), icon: "accessibility",
                                   purpose: model.has(.backgroundRecords) ? L10n.tr("读取、更改和恢复后台开关") : L10n.tr("恢复后台开关"),
                                   status: allowed ? L10n.tr("已授权") : L10n.tr("尚未授权"),
                                   needsAction: !allowed, request: !allowed) {
                            if allowed { openAccessibilitySettings() }
                            else { model.openBackgroundSwitchAuthorization(.settings) }
                        }
                    }
                    if model.has(.wifiInventory) {
                        permission(L10n.tr("定位服务"), icon: "location",
                                   purpose: L10n.tr("读取已存 Wi-Fi 名称"),
                                   status: wifiAccess.statusTitle, needsAction: !wifiAccess.isAuthorized,
                                   request: wifiAccess.status == .notDetermined) {
                            if wifiAccess.status == .notDetermined { wifiAccess.request() }
                            else { openLocationServicesSettings() }
                        }
                    }
                    if checksInputData {
                        permission(L10n.tr("完全磁盘访问权限"), icon: "internaldrive",
                                   purpose: L10n.tr("访问输入法词库和动态模型"),
                                   status: inputStatus, needsAction: inputAccessLimited,
                                   action: openFullDiskAccessSettings)
                    }
                }
            }
            if !administratorActions.isEmpty || changesNetworks {
                Section {
                    if !administratorActions.isEmpty {
                        row(L10n.tr("管理员授权"), icon: "person.badge.key",
                            purpose: administratorActions.joined(separator: " · "))
                        if !model.systemHelperAvailable && model.has(.quarantine) {
                            Label(L10n.tr("辅助程序缺失"), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                    if changesNetworks {
                        row(L10n.tr("网络设置"), icon: "wifi", purpose: L10n.tr("更改已存网络"))
                    }
                } header: { Text(L10n.tr("按需授权")) }
            }
        }
        .formStyle(.grouped)
        .overlay {
            if !model.showsBackgroundSwitchPermission && !model.has(.wifiInventory) && !checksInputData
                && administratorActions.isEmpty && !changesNetworks {
                EmptyPage(title: L10n.tr("当前功能无需额外授权"), icon: "lock.open")
            }
        }
        .backgroundAuthorizationSheet(inSettings: true)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private func refresh() async {
        guard !model.busy else { return }
        model.refreshBackgroundSwitchAccess()
        if checksInputData { await model.loadInput() }
    }

    private func row(_ title: String, icon: String, purpose: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary)
                .frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(purpose).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func permission(_ title: String, icon: String, purpose: String, status: String,
                            needsAction: Bool, request: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            row(title, icon: icon, purpose: purpose)
            Spacer(minLength: 4)
            StatusLabel(title: model.environment.fixture ? L10n.tr("测试模式") : status,
                        warning: !model.environment.fixture && needsAction)
                .fixedSize()
            Button(request ? L10n.tr("请求授权…") : L10n.tr("打开设置…"), action: action)
                .buttonStyle(.bordered)
                .frame(minWidth: 102)
                .disabled(model.busy || model.environment.fixture)
                .accessibilityLabel(L10n.tr("打开\(title)"))
        }
    }

    private var inputStatus: String {
        if model.loading.contains("input") { return L10n.tr("正在检查…") }
        if inputAccessLimited { return L10n.tr("访问受限") }
        if model.stores.contains(where: { $0.state == .unsupported }) { return L10n.tr("格式未知") }
        return model.stores.contains { $0.state == .ready || $0.state == .locked } ? L10n.tr("可读取") : L10n.tr("尚无数据")
    }
}

extension View {
    func backgroundAuthorizationSheet(inSettings: Bool = false) -> some View {
        modifier(BackgroundAuthorizationSheet(inSettings: inSettings))
    }
}

private struct BackgroundAuthorizationSheet: ViewModifier {
    @EnvironmentObject private var model: AppState
    let inSettings: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: {
                guard let target = model.backgroundAuthorizationTarget else { return false }
                return (target == .settings) == inSettings
            },
            set: { if !$0 { model.finishBackgroundAuthorization(cancelled: true) } }
        )) {
            let issue = PermissionIntro.backgroundAccessibility.issue
            VStack(alignment: .leading, spacing: 12) {
                Label(issue.title, systemImage: "accessibility")
                    .font(.headline)
                Text(issue.detail)
                Text(L10n.tr("在“辅助功能”中开启 MacPref。若旧版已获授权，请移除旧项并重新添加当前应用。"))
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L10n.tr("稍后")) { model.finishBackgroundAuthorization(cancelled: true) }
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.tr("打开辅助功能设置…"), action: openAccessibilitySettings)
                        .keyboardShortcut(.defaultAction)
                }.padding(.top, 6)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            .frame(width: 420)
            .task {
                guard !Task.isCancelled else { return }
                model.requestAccessibility()
                model.finishBackgroundAuthorization()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.finishBackgroundAuthorization()
            }
        }
    }
}
