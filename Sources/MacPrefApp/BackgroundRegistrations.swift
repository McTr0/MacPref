import MacPrefCore
import SwiftUI

struct BackgroundRegistrationList: View {
    let records: [Registration]
    let uid: UInt32
    var missingPaths: [String: [String]] = [:]

    private struct Key: Hashable {
        let kind: String
        let identifier: String
    }

    var body: some View {
        let groups = Dictionary(grouping: records) { record in
            Key(kind: record.kind, identifier: record.runtimeIdentifier ?? (record.identifier.isEmpty ? record.id : record.identifier))
        }.values.sorted {
            guard let lhs = $0.first, let rhs = $1.first else { return false }
            let comparison = title(for: lhs).localizedStandardCompare(title(for: rhs))
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
        ForEach(groups, id: \.first?.id) { group in
            if let first = group.first {
                RegistrationDisclosure(title: title(for: first), records: group, uid: uid, missingPaths: missingPaths)
            }
        }
    }

    private func title(for record: Registration) -> String {
        if let identifier = record.runtimeIdentifier { return identifier }
        return record.kind == "developer" || record.identifier.isEmpty ? record.displayTitle : record.identifier
    }
}

private struct RegistrationDisclosure: View {
    let title: String
    let records: [Registration]
    let uid: UInt32
    let missingPaths: [String: [String]]

    private struct Fact: Hashable {
        let label: String
        let value: String
    }

    var body: some View {
        let details = records.map(facts)
        let shared = records.count > 1 ? (details.first ?? []).filter { fact in
            details.dropFirst().allSatisfy { $0.contains(fact) }
        } : []
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                showFacts(shared)
                ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                    if records.count > 1 {
                        if index > 0 || !shared.isEmpty { Divider() }
                        Text(scopeAndPermission(for: record)).fontWeight(.medium)
                    }
                    showFacts(details[index].filter { !shared.contains($0) })
                }
            }
            .font(.caption)
            .padding(.vertical, 6)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if let first = records.first {
                    let subtitle = records.count == 1 ? [first.categoryTitle, scopeAndPermission(for: first)] : [first.categoryTitle]
                    Text(subtitle.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                if records.contains(where: { !(missingPaths[$0.id] ?? []).isEmpty }) {
                    Text(L10n.tr("登记引用路径缺失")).font(.caption).foregroundStyle(.orange)
                }
            }.padding(.vertical, 3)
        }
    }

    private func showFacts(_ facts: [Fact]) -> some View {
        ForEach(facts, id: \.self) { fact in
            VStack(alignment: .leading, spacing: 2) {
                Text(fact.label).foregroundStyle(.secondary)
                Text(fact.value)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func scopeAndPermission(for record: Registration) -> String {
        let scope: String
        switch record.uid {
        case Int(uid): scope = L10n.tr("当前用户")
        case -2: scope = L10n.tr("所有用户")
        case 0: scope = L10n.tr("系统")
        default: scope = L10n.tr("作用范围未知")
        }
        guard let permission = record.backgroundPermission else { return scope }
        return [scope, permission == .unknown ? L10n.tr("无许可记录") : permission.title].joined(separator: " · ")
    }

    private func facts(for record: Registration) -> [Fact] {
        var facts: [Fact] = []
        func add(_ label: String, _ value: String) {
            guard !value.isEmpty else { return }
            facts.append(Fact(label: label, value: value))
        }
        if record.name != title { add(L10n.tr("名称"), record.name) }
        if record.developer != title, record.developer != record.name { add(L10n.tr("开发者"), record.developer) }
        if record.category != record.categoryTitle { add(L10n.tr("类型"), record.category) }
        if record.identifier != title { add(L10n.tr("项目标识"), record.identifier) }
        if record.bundleIdentifier != title, record.bundleIdentifier != record.identifier {
            add(L10n.tr("应用标识"), record.bundleIdentifier)
        }
        add(L10n.tr("父项标识"), record.parentIdentifier)
        add(L10n.tr("内嵌项目"), Array(Set(record.embeddedItemIdentifiers)).sorted().joined(separator: "\n"))
        add(L10n.tr("记录编号"), record.recordUUID ?? "")
        if let recordUID = record.uid { add(L10n.tr("用户 ID"), String(recordUID)) }
        add(L10n.tr("登记路径"), record.path)
        if localPath(record.program) != localPath(record.path) { add(L10n.tr("目标程序"), record.program) }
        if let paths = missingPaths[record.id], !paths.isEmpty {
            let displayed = Set([record.path, record.program].map(localPath))
            add(L10n.tr("登记引用路径缺失"), paths.filter { !displayed.contains($0) }.joined(separator: "\n"))
        }
        if record.kind == "login item", let enabled = record.registeredEnabled {
            add(L10n.tr("登录项登记"), enabled ? L10n.tr("已启用") : L10n.tr("已停用"))
        }
        if let date = record.lastUse {
            add(L10n.tr("记录时间"), L10n.date(date, date: .abbreviated, time: .standard))
        }
        add(L10n.tr("状态"), record.status)
        return facts
    }

    private func localPath(_ value: String) -> String {
        guard let url = URL(string: value), url.isFileURL else { return value }
        return url.path
    }
}
