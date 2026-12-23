import MacPrefCore
import SwiftUI

private struct WorkspaceFocusKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var macPrefWorkspace: Bool? {
        get { self[WorkspaceFocusKey.self] }
        set { self[WorkspaceFocusKey.self] = newValue }
    }
}

struct WorkspaceCommands: Commands {
    @ObservedObject var model: AppState
    @FocusedValue(\.macPrefWorkspace) private var workspaceFocused

    private var active: Bool {
        workspaceFocused == true && model.confirmation == nil && model.pendingModuleChange == nil
            && model.backgroundAuthorizationTarget == nil && !model.composingBackup
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) { }
        CommandGroup(after: .textEditing) {
            Button(L10n.tr("查找")) { model.presentSearch() }
                .keyboardShortcut("f").disabled(!active || !model.canSearch)
        }
        CommandGroup(after: .sidebar) {
            Button(model.sidebarActionTitle) { model.toggleSidebar() }
                .keyboardShortcut("s", modifiers: [.command, .option]).disabled(!active)
            Divider()
            Group {
                switch model.area {
                case .background: Toggle(L10n.tr("疑似残留"), isOn: $model.showsOnlyBackgroundResidues)
                case .wifi: WiFiFilterPicker(selection: $model.wifiFilter)
                case .backups: BackupFilterPicker(selection: $model.recordFilter)
                default: EmptyView()
                }
            }.disabled(!active || model.route != nil)
            Button(L10n.tr("重新读取当前列表")) { Task { await model.reloadCurrentList() } }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!active || !model.canReloadCurrentList)
        }
        CommandMenu(L10n.tr("项目")) {
            if model.area == .background {
                let details = model.backgroundInspectorPresented ? L10n.tr("隐藏详情") : L10n.tr("显示详情")
                Button(details) { model.backgroundInspectorPresented.toggle() }
                    .disabled(!active)
                if model.has(.backgroundRecords) {
                    Divider()
                    Button(model.backgroundSwitchReadTitle) { model.requestBackgroundSwitches() }
                        .disabled(!active || !model.canReadBackgroundSwitches)
                    Button(model.registrationReadTitle) { model.requestRegistrations() }
                        .disabled(!active || !model.canReadBackgroundSwitches)
                    if !model.unassociatedBackgroundRecords.isEmpty {
                        Button(L10n.tr("未归入项目的记录")) { model.inspectBackground(.unassociatedRecords) }
                            .disabled(!active)
                    }
                }
                if model.has(.quarantine) {
                    Button(L10n.tr("隔离所选文件…")) { model.requestQuarantine() }
                        .disabled(!active || !model.canQuarantine)
                }
            } else if model.area == .associations, model.route == nil, model.associationDetail == nil, model.has(.fileDefaults) {
                Button(L10n.tr("按文件查找…")) { model.chooseFileType() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(!active || !model.canReloadCurrentList)
                if model.allows(.advanced) {
                    Button(L10n.tr("高级修复")) { model.push(.advanced) }.disabled(!active)
                }
            } else if model.area == .backups {
                Button(L10n.tr("查看详情")) {
                    if let route = model.selectedDetail { model.push(route) }
                }.disabled(!active || model.selectedDetail == nil)
            }
            if let action = model.area.systemSettingsAction {
                Divider()
                Button(L10n.tr("在系统设置中打开"), action: action)
                    .disabled(!active || model.environment.fixture)
            }
            if model.area == .background, model.has(.backgroundReset) {
                Divider()
                Button(L10n.tr("重置全部后台记录…"), role: .destructive) { model.requestRegistrationReset() }
                    .disabled(!active || !model.canResetRegistrations)
            }
            if model.area == .input, model.has(.createBackup) {
                Divider()
                Button(L10n.tr("创建输入法备份…")) { model.beginBackup() }.disabled(!active || model.busy)
            }
            if model.area == .backups {
                Divider()
                Button(L10n.tr("恢复所选…")) {
                    if let record = model.backupTarget { model.requestRestore(record) }
                }.disabled(!active || model.backupTarget.map(model.canRestore) != true)
                if let record = model.backupTarget, BackupStore(model.environment).canTrashPersonalBackup(record) {
                    Button(L10n.tr("移到废纸篓"), role: .destructive) { model.trashBackup(record) }
                        .disabled(!active || !model.canTrashBackup(record))
                }
            }
            if let backups = model.maintenanceResult?.backups, !backups.isEmpty {
                Divider()
                Menu(L10n.tr("上次操作的备份")) {
                    ForEach(backups, id: \.self) { backup in
                        Button(backup.actionTitle(multiple: backups.count > 1)) { model.openMaintenanceBackup(backup) }
                    }
                }.disabled(!active)
            }
        }
        CommandGroup(replacing: .help) { }
    }
}
