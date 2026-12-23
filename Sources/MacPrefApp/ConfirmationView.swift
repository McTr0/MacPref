import AppKit
import MacPrefCore
import SwiftUI

struct ConfirmationView: View {
    @EnvironmentObject var model: AppState
    let action: Confirmation
    var title: String {
        switch action {
        case .removeWiFi(let networks):
            if networks.count == 1, let network = networks.first { return L10n.tr("从列表移除“\(network.name)”？") }
            return L10n.tr("移除所选的 \(networks.count) 个热点？")
        case .quarantine(let items): return L10n.count(.quarantineQuestion, items.count)
        case .resetBackgroundRecords: return L10n.tr("重置所有登录项和后台活动记录？")
        case .clear: return L10n.tr("备份并清理学习数据？")
        case .restore(let record):
            switch record.kind {
            case .background: return L10n.tr("恢复后台文件？")
            case .backgroundSwitches: return L10n.tr("恢复后台开关？")
            case .inputMethod: return L10n.tr("用备份替换当前输入法数据？")
            }
        case .recover: return L10n.tr("放回暂存原件？")
        case .association(let info, _): return L10n.tr("更改 .\(info.fileExtension) 的默认应用？")
        case .icons(let rebuild): return rebuild ? L10n.tr("重建图标缓存？") : L10n.tr("刷新图标与预览？")
        case .locking(let locked): return locked ? L10n.tr("锁定整份关联设置？") : L10n.tr("解锁关联设置？")
        case .restart: return L10n.tr("重新启动输入法？")
        }
    }
    var button: String {
        switch action {
        case .removeWiFi: return L10n.tr("移除")
        case .quarantine: return L10n.tr("移入隔离区")
        case .resetBackgroundRecords: return L10n.tr("重置全部记录")
        case .clear: return L10n.tr("备份并清理")
        case .restore(let record):
            if record.kind == .backgroundSwitches, !model.environment.fixture, !SystemBackgroundSwitches.authorized {
                return L10n.tr("授权辅助功能…")
            }
            return record.kind == .inputMethod ? L10n.tr("替换") : L10n.tr("恢复")
        case .recover: return L10n.tr("恢复")
        case .association: return L10n.tr("更改")
        case .icons(let rebuild): return rebuild ? L10n.tr("重建") : L10n.tr("刷新")
        case .locking(let locked): return locked ? L10n.tr("锁定") : L10n.tr("解锁")
        case .restart: return L10n.tr("重启")
        }
    }
    var destructive: Bool {
        switch action {
        case .clear, .quarantine, .resetBackgroundRecords, .locking(true), .icons(true), .removeWiFi: return true
        case .restore(let record): return record.kind == .inputMethod
        default: return false
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            explanation
            HStack(spacing: 10) {
                Spacer()
                Button(L10n.tr("取消")) { model.confirmation = nil }.keyboardShortcut(.cancelAction)
                Button(button, role: destructive ? .destructive : nil) { model.execute(action) }.buttonStyle(.borderedProminent).tint(destructive ? .red : .accentColor)
            }
        }.padding(24).frame(width: 520)
    }
    @ViewBuilder private var explanation: some View {
        switch action {
        case .removeWiFi(let networks):
            if networks.count > 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(networks) { network in
                            HStack {
                                Text(network.name).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if network.isCurrent { Text(L10n.tr("当前连接")).foregroundStyle(.secondary) }
                                Text(network.interfaceName + " · " + network.securityTitle)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(215, CGFloat(networks.count) * 32))
            }
            Text(L10n.tr("移除后无法在 MacPref 中撤销。")).foregroundStyle(.secondary)
            if networks.contains(where: \.isCurrent) {
                Text(L10n.tr("此 Mac 可能会断开与该网络的连接。")).foregroundStyle(.secondary)
            }
        case .quarantine(let items):
            Text(L10n.tr("将所选文件移入隔离区，相关后台任务可能停止。")).foregroundStyle(.secondary)
            if items.contains(where: \.system) { administratorLabel }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name).fontWeight(.medium)
                            Text(item.system ? L10n.tr("所有用户") : L10n.tr("当前用户"))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(item.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 220)
        case .resetBackgroundRecords:
            Text(L10n.tr("先备份当前后台开关，再重置所有登录项和后台记录。"))
                .fixedSize(horizontal: false, vertical: true)
            Text(L10n.tr("重启 Mac 后重新读取后台记录。备份只能恢复仍能匹配的开关，恢复时需要辅助功能权限。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            administratorLabel
        case .clear(let ids):
            scopeList(ids)
            Text(L10n.tr("备份并清理所选数据，期间会切换到 ABC。")).foregroundStyle(.secondary)
        case .restore(let record):
            Text(L10n.date(record.created, date: .long, time: .shortened)).font(.callout).foregroundStyle(.secondary)
            if record.kind == .inputMethod {
                scopeList(Set(record.snapshots.compactMap { StoreID(rawValue: $0.id) }))
                Text(L10n.tr("当前对应的数据会先备份，再由这份备份替换。")).foregroundStyle(.secondary)
            } else if record.kind == .backgroundSwitches {
                Text(L10n.tr("恢复重启后能匹配的后台开关。")).foregroundStyle(.secondary)
            } else {
                Text(L10n.count(.restoreFilesDescription, BackupStore(model.environment).remaining(record))).foregroundStyle(.secondary)
                if record.system { administratorLabel }
            }
        case .recover:
            Text(L10n.tr("将暂存原件移回原位置。")).foregroundStyle(.secondary)
        case .association(let info, let application):
            let sameName = info.current.map(AssociationService.name) == AssociationService.name(application)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text(L10n.tr("当前默认")).foregroundStyle(.secondary)
                    ApplicationLabel(url: info.current, showsPath: sameName)
                }
                GridRow {
                    Text(L10n.tr("更改为")).foregroundStyle(.secondary)
                    ApplicationLabel(url: application, showsPath: sameName)
                }
                if info.extensions.count > 1 {
                    GridRow {
                        Text(L10n.tr("适用扩展名")).foregroundStyle(.secondary)
                        Text(info.extensionList).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .icons(let rebuild):
            Text(rebuild ? L10n.tr("清除图标与预览缓存，然后重新启动 Finder。") : L10n.tr("刷新图标与预览，然后重新启动 Finder。")).foregroundStyle(.secondary)
        case .locking(let locked):
            Text(locked ? L10n.tr("冻结当前用户所有文件类型的打开方式，直到解锁。") : L10n.tr("允许系统保存默认应用的更改。")).foregroundStyle(.secondary)
        case .restart(let family):
            Text(L10n.tr("将重新启动\(family == "SCIM" ? L10n.tr("简体") : L10n.tr("繁体"))中文输入法。")).foregroundStyle(.secondary)
        }
    }
    private var administratorLabel: some View {
        Label(L10n.tr("需要管理员授权"), systemImage: "lock.shield").foregroundStyle(.secondary)
    }
    private func scopeList(_ ids: Set<StoreID>) -> some View {
        VStack(alignment: .leading, spacing: 7) { ForEach(StoreID.allCases.filter(ids.contains)) { Label($0.title, systemImage: $0.model ? "waveform.path" : "text.book.closed") } }.font(.callout)
    }
}
