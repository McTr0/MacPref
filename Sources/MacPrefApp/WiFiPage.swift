import AppKit
import Combine
import CoreLocation
import MacPrefCore
import SwiftUI

struct WiFiPage: View {
    @EnvironmentObject var model: AppState
    @Environment(\.appearsActive) private var appearsActive
    @ObservedObject var access: WiFiLocationAccess

    private var networks: [SavedWiFiNetwork] { model.wifiSnapshot?.networks ?? [] }
    private var canEdit: Bool { model.has(.wifiAutoJoin) }
    private var reading: Bool { model.loading.contains("wifi") }
    private var disabled: Bool { model.busy || reading }
    private var namesUnavailable: Bool { model.wifiNamesUnavailable(authorized: access.isAuthorized) }

    var body: some View {
        Group {
            if let error = model.errors["wifi"] {
                ContentUnavailableView {
                    Label(L10n.tr("暂时无法读取热点"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button(L10n.tr("重试")) { Task { await model.loadWiFi() } }.disabled(disabled)
                }
            } else if model.wifiSnapshot == nil {
                ProgressView(L10n.tr("正在读取已保存的热点…"))
            } else if model.wifiSnapshot?.interfaces.isEmpty == true {
                EmptyPage(title: L10n.tr("未检测到 Wi-Fi 接口"), icon: "wifi.slash")
            } else if networks.isEmpty {
                if namesUnavailable {
                    ContentUnavailableView {
                        Label(L10n.tr("已存网络名称需要定位服务"), systemImage: "location")
                    } actions: { WiFiNameAction(access: access).buttonStyle(.borderedProminent) }
                } else {
                    EmptyPage(title: L10n.tr("没有已保存的热点"), icon: "wifi")
                }
            } else if model.filteredWiFiNetworks.isEmpty {
                EmptyPage(title: L10n.tr("没有匹配的热点"), icon: "magnifyingglass")
            } else {
                networkTable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task { await model.loadWiFi() }
        .task(id: shouldRequestLocation) {
            if shouldRequestLocation && !Task.isCancelled { access.requestOnFirstVisit() }
        }
        .onReceive(access.$status.removeDuplicates().dropFirst()) { _ in
            Task { await model.loadWiFi() }
        }
    }

    private var shouldRequestLocation: Bool {
        appearsActive && model.area == .wifi && model.canPresentPermission && namesUnavailable
            && access.status == .notDetermined && model.wifiSnapshot?.interfaces.contains(where: \.powerOn) == true
    }

    private var networkTable: some View {
        // Resolve the page's environment before the table builds its cells.
        let model = model
        let canEdit = canEdit
        let canRemove = model.has(.wifiRemoval)
        let disabled = disabled
        let multipleInterfaces = (model.wifiSnapshot?.interfaces.count ?? 0) > 1
        let rows = model.filteredWiFiNetworks
        return Table(rows, selection: $model.focusedWiFiID, columnCustomization: model.tableColumnLayout(SavedWiFiNetwork.self, key: "wifi")) {
            TableColumn(L10n.tr("网络名称")) { network in
                HStack(spacing: 8) {
                    if canEdit || canRemove {
                        Toggle(L10n.tr("选择\(network.name)"), isOn: Binding(
                            get: { model.selectedWiFiIDs.contains(network.id) },
                            set: { selected in
                                if selected { model.selectedWiFiIDs.insert(network.id) }
                                else { model.selectedWiFiIDs.remove(network.id) }
                            }
                        )).labelsHidden().toggleStyle(.checkbox).disabled(!model.canSelectWiFi(network) || disabled)
                    }
                    Image(systemName: "wifi")
                        .foregroundStyle(network.isCurrent ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(network.name).lineLimit(1).truncationMode(.middle).help(network.name)
                        if network.isCurrent || network.managed == true || multipleInterfaces {
                            HStack(spacing: 6) {
                                if network.isCurrent { Text(L10n.tr("当前连接")) }
                                if network.managed == true { Text(L10n.tr("由描述文件管理")) }
                                if multipleInterfaces { Text(network.interfaceName) }
                            }.foregroundStyle(.secondary).font(.caption).lineLimit(1)
                        }
                    }
                }.frame(minHeight: 36, alignment: .leading)
            }.width(min: 176, ideal: 310).rememberWidth(as: "network")
            TableColumn(L10n.tr("安全类型")) { network in
                Text(network.securityTitle).lineLimit(1)
            }.width(min: 112, ideal: 165).rememberWidth(as: "security")
            TableColumn(L10n.tr("自动加入")) { network in
                WiFiAutoJoinCell(model: model, network: network)
            }.width(min: 80, ideal: 105).rememberWidth(as: "autoJoin")
        }
        .workspaceTable()
        .contextMenu(forSelectionType: SavedWiFiNetwork.ID.self) { targets in
            // Use only the row under the pointer. Checkboxes belong to batch actions.
            if targets.count == 1, let network = rows.first(where: { targets.contains($0.id) }) {
                Button(L10n.tr("复制网络名称")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(network.name, forType: .string)
                }.disabled(network.ssid.isEmpty || network.name.isEmpty)
                if canEdit, network.canChangeAutoJoin, let enabled = network.autoJoin {
                    Button(enabled ? L10n.tr("关闭自动加入") : L10n.tr("开启自动加入")) {
                        model.setWiFiAutoJoin([network], enabled: !enabled)
                    }.disabled(disabled)
                }
                if canRemove, network.canRemoveFromList {
                    Divider()
                    Button(L10n.tr("从列表移除…"), role: .destructive) {
                        model.requestWiFiRemoval([network])
                    }.disabled(disabled)
                }
                if network.ssid.isEmpty {
                    WiFiNameAction(access: access)
                }
                if canRemove, model.selectedWiFiIDs.count > 1, model.selectedWiFiIDs.contains(network.id) {
                    let selected = model.selectedWiFiNetworks
                    if selected.count > 1 {
                        Divider()
                        Button(L10n.tr("移除所选的 \(selected.count) 个热点…"), role: .destructive) {
                            model.requestWiFiRemoval(selected)
                        }.disabled(disabled)
                    }
                }
            }
        }
        .accessibilityLabel(L10n.tr("已保存的 Wi-Fi 热点列表"))
        .modifier(RememberScroll(memory: model.scrollMemory("wifi-networks")))
    }

}

extension AppState {
    func wifiNamesUnavailable(authorized: Bool) -> Bool {
        guard let snapshot = wifiSnapshot, !snapshot.interfaces.isEmpty else { return false }
        return snapshot.networks.contains { $0.ssid.isEmpty }
            || (snapshot.networks.isEmpty && !authorized && !environment.fixture)
    }
}

struct WiFiFilterPicker: View {
    @Binding var selection: String
    var body: some View {
        Picker(L10n.tr("自动加入筛选"), selection: $selection) {
            Text(L10n.tr("全部热点")).tag("all")
            Text(L10n.tr("自动加入已开启")).tag("on")
            Text(L10n.tr("自动加入已关闭")).tag("off")
            Text(L10n.tr("状态未知")).tag("unknown")
        }
    }
}

struct WiFiActions: View {
    @EnvironmentObject var model: AppState

    var body: some View {
        let editable = model.editableWiFiNetworks
        let selected = model.selectedWiFiNetworks
        let allSelected = selected.count == editable.count
        if !editable.isEmpty || !model.lastWiFiChanges.isEmpty {
            Section {
                if !editable.isEmpty {
                    Button(allSelected ? L10n.tr("取消全选") : L10n.tr("全选")) {
                        model.selectedWiFiIDs = allSelected ? [] : Set(editable.map(\.id))
                    }
                }
                if !selected.isEmpty {
                    let autoJoin = selected.filter(\.canChangeAutoJoin)
                    if model.has(.wifiAutoJoin), !autoJoin.isEmpty {
                        Button(L10n.tr("开启自动加入")) { model.setWiFiAutoJoin(autoJoin, enabled: true) }
                            .disabled(!autoJoin.contains { $0.autoJoin == false })
                        Button(L10n.tr("关闭自动加入")) { model.setWiFiAutoJoin(autoJoin, enabled: false) }
                            .disabled(!autoJoin.contains { $0.autoJoin == true })
                    }
                    if model.has(.wifiRemoval), selected.allSatisfy(\.canRemoveFromList) {
                        Button(L10n.tr("移除所选热点…"), role: .destructive) { model.requestWiFiRemoval(selected) }
                    }
                }
                if !model.lastWiFiChanges.isEmpty {
                    Button(L10n.tr("撤销自动加入更改")) { model.undoWiFiAutoJoin() }
                        .disabled(model.wifiSnapshot?.interfaces.isEmpty != false
                                  || model.wifiSnapshot?.networkIdentitiesUnavailable == true)
                }
            }.disabled(model.busy || model.loading.contains("wifi"))
        }
    }
}

struct WiFiNameAction: View {
    @EnvironmentObject var model: AppState
    @ObservedObject var access: WiFiLocationAccess

    var body: some View {
        if access.isAuthorized {
            Button(L10n.tr("重新读取")) { Task { await model.loadWiFi() } }
                .disabled(model.busy || model.loading.contains("wifi"))
        } else {
            WiFiLocationButton(access: access)
        }
    }
}

struct WiFiLocationButton: View {
    @EnvironmentObject var model: AppState
    @ObservedObject var access: WiFiLocationAccess
    var body: some View {
        Group {
            if access.status == .notDetermined {
                Button(L10n.tr("允许读取网络名称…"), systemImage: "location", action: access.request)
            } else {
                Button(L10n.tr("打开定位服务设置…"), systemImage: "location", action: openLocationServicesSettings)
            }
        }.disabled(model.busy || model.environment.fixture)
    }
}

struct WiFiAutoJoinCell: View {
    @ObservedObject var model: AppState
    let network: SavedWiFiNetwork

    var body: some View {
        if model.changingWiFiIDs.contains(network.id) {
            ProgressView().controlSize(.small)
        } else if let autoJoin = network.autoJoin, model.has(.wifiAutoJoin) {
            Toggle(L10n.tr("“\(network.name)”的自动加入"), isOn: Binding(
                get: { autoJoin },
                set: { model.setWiFiAutoJoin([network], enabled: $0) }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .disabled(model.busy || model.loading.contains("wifi") || !network.canChangeAutoJoin)
        } else {
            Text(network.autoJoin.map { $0 ? L10n.tr("已开启") : L10n.tr("已关闭") } ?? L10n.tr("未知"))
                .foregroundStyle(.secondary)
                .help(network.autoJoin == nil ? L10n.tr("在系统设置中管理") : L10n.tr("自动加入"))
        }
    }
}
