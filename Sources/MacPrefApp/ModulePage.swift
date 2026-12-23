import MacPrefCore
import SwiftUI

struct ModuleChange: Identifiable {
    let id: FeatureID
    let installing: Bool
    let before: Set<FeatureID>
    let affected: [FeatureID]
}

struct ModulePage: View {
    @EnvironmentObject var model: AppState
    private var filtered: [FeatureID] {
        FeatureID.allCases.filter { id in
            let nameMatches = model.moduleQuery.isEmpty || id.title.localizedCaseInsensitiveContains(model.moduleQuery)
            let statusMatches = model.installedModuleFilter == "all" || model.has(id) == (model.installedModuleFilter == "installed")
            return nameMatches && statusMatches
        }
    }

    private func request(_ id: FeatureID) {
        let before = model.modules.installed
        let installing = !before.contains(id)
        let affected = FeatureStore.affected(id, installing: installing, installed: before)
        if affected.count == 1 {
            model.changeModule(id, installing: installing, expected: before)
        } else {
            model.pendingModuleChange = ModuleChange(id: id, installing: installing, before: before, affected: FeatureID.allCases.filter(affected.contains))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker(L10n.tr("模块状态"), selection: $model.installedModuleFilter) {
                    Text(L10n.tr("全部")).tag("all")
                    Text(L10n.tr("已安装")).tag("installed")
                    Text(L10n.tr("可安装")).tag("available")
                }
                .labelsHidden().pickerStyle(.segmented)
                .fixedSize()
                Spacer(minLength: 0)
                SearchControl(text: $model.moduleQuery, isPresented: $model.moduleSearchPresented,
                              prompt: L10n.tr("搜索功能模块"), width: 165)
            }.padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if filtered.isEmpty && model.errors["modules"] == nil {
                EmptyPage(title: L10n.tr("没有匹配的模块"), icon: "square.grid.2x2")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SettingsForm {
                    if let error = model.errors["modules"] {
                        ErrorSection(message: error, retry: { model.reloadModules() })
                    }
                    ForEach(Area.allCases) { group in
                        let features = filtered.filter { $0.group == group.rawValue }
                        if !features.isEmpty {
                            Section(group.title) {
                                ForEach(features) { id in
                                    moduleRow(id)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { model.reloadModules() }
        .onDisappear { model.moduleSearchPresented = false }
        .sheet(item: $model.pendingModuleChange) { change in
            VStack(alignment: .leading, spacing: 14) {
                Text(change.installing ? L10n.tr("一起安装所需模块？") : L10n.tr("一起卸载依赖模块？")).font(.headline)
                ForEach(change.affected) { Text($0.title) }
                HStack {
                    Spacer()
                    Button(L10n.tr("取消")) { model.pendingModuleChange = nil }.keyboardShortcut(.cancelAction)
                    Button(change.installing ? L10n.tr("一起安装") : L10n.tr("一起卸载")) {
                        model.pendingModuleChange = nil
                        model.changeModule(change.id, installing: change.installing, expected: change.before)
                    }
                }
            }.padding(24).frame(minWidth: 360)
        }
    }

    private func moduleRow(_ id: FeatureID) -> some View {
        let installed = model.has(id)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(id.title)
                if let dependency = id.dependencies.first {
                    Text(L10n.tr("需要：\(dependency.title)")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button(installed ? L10n.tr("卸载") : L10n.tr("安装")) { request(id) }
                .accessibilityLabel(installed ? L10n.tr("卸载\(id.title)") : L10n.tr("安装\(id.title)"))
                .disabled(model.busy || !model.loading.isEmpty || model.errors["modules"] != nil)
        }.padding(.vertical, 2)
    }
}
