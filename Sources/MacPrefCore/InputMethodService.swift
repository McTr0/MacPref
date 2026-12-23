import Darwin
import Foundation
import CryptoKit

public struct InputMethodService {
    public let environment: MaintenanceEnvironment
    public init(_ environment: MaintenanceEnvironment) { self.environment = environment }
    public func url(_ id: StoreID) -> URL { environment.home.appendingPathComponent(id.relativePath) }
    public func status() -> [StoreStatus] {
        StoreID.allCases.map { id in
            let path = url(id)
            do {
                let files = try validate(id)
                if files.isEmpty { return StoreStatus(id: id, state: .missing, bytes: 0, count: nil, detail: L10n.tr("尚未生成或已经清理。"), path: path.path) }
                let bytes = try files.reduce(Int64(0)) { try $0 + FileSafety.info($1).st_size }
                let count = id.model ? nil : try LexiconDatabase(path).count()
                let locked = try ([path] + files).contains { try FileSafety.info($0).st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 }
                return StoreStatus(id: id, state: locked ? .locked : .ready, bytes: bytes, count: count, detail: id.model ? L10n.tr("影响候选排序的学习模型。") : L10n.tr("系统中文输入法学习的词条。"), path: path.path)
            } catch {
                var denied = FileSafety.permissionDenied(error)
                if !denied, access(path.path, R_OK) != 0 { denied = errno == EACCES || errno == EPERM }
                return StoreStatus(id: id, state: denied ? .denied : .unsupported, bytes: 0, count: nil, detail: denied ? L10n.tr("访问受限") : error.localizedDescription, path: path.path)
            }
        }
    }
    public func validate(_ id: StoreID) throws -> [URL] {
        let path = url(id)
        try FileSafety.noLinks(path)
        do { _ = try FileSafety.info(path) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            if !id.model {
                for suffix in ["-wal", "-shm", "-journal"] {
                    let extra = URL(fileURLWithPath: path.path + suffix); try FileSafety.noLinks(extra)
                    if FileSafety.exists(extra) { throw MaintenanceFailure(L10n.tr("发现缺少主数据库的日志文件，不能视为无数据。")) }
                }
            }
            return []
        }
        if id.model {
            guard try FileSafety.info(path).st_mode & S_IFMT == S_IFDIR else { throw MaintenanceFailure(L10n.tr("动态模型应为完整目录。")) }
            let files = try FileSafety.regularFiles(path)
            let infoURL = path.appendingPathComponent("Info.plist")
            guard files.contains(infoURL), let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == "com.apple.LanguageModeling.zh" else { throw MaintenanceFailure(L10n.tr("动态模型格式未识别，未启用修改。")) }
            return files
        }
        _ = try LexiconDatabase(path)
        var files = [path]
        for suffix in ["-wal", "-shm", "-journal"] {
            let extra = URL(fileURLWithPath: path.path + suffix); try FileSafety.noLinks(extra)
            if FileSafety.exists(extra) { _ = try FileSafety.identity(extra); files.append(extra) }
        }
        return files
    }
    private func checked(_ ids: Set<StoreID>, modifying: Bool) throws -> [StoreID] {
        guard !ids.isEmpty else { throw MaintenanceFailure(L10n.tr("请选择至少一个数据源。")) }
        let chosen = StoreID.allCases.filter(ids.contains)
        for id in chosen {
            let files = try validate(id)
            if modifying, !files.isEmpty {
                for path in [url(id)] + files { try FileSafety.mutable(path) }
            }
        }
        return chosen
    }
    public func browse(_ id: StoreID, query: String, offset: Int) throws -> WordResults {
        guard !id.model else { throw MaintenanceFailure(L10n.tr("动态模型不支持逐条浏览。")) }
        return try LexiconDatabase(url(id)).browse(query: query, offset: offset, store: id)
    }

    public func browse(_ stores: [StoreID], query: String, offset: Int) throws -> WordResults {
        guard offset >= 0 else { throw MaintenanceFailure(L10n.tr("分页参数无效。")) }
        guard !stores.contains(where: \.model) else { throw MaintenanceFailure(L10n.tr("动态模型不支持逐条浏览。")) }
        var total = 0
        var undecodable = 0
        var entries: [WordEntry] = []
        var unreadable: [StoreID] = []
        var firstError: Error?
        for store in StoreID.allCases where stores.contains(store) {
            do {
                let remaining = WordResults.pageSize - entries.count
                let page = try LexiconDatabase(url(store)).browse(
                    query: query, offset: max(0, offset - total), limit: max(1, remaining), store: store
                )
                if remaining > 0 { entries.append(contentsOf: page.entries) }
                total += page.total
                undecodable += page.undecodable
            } catch {
                unreadable.append(store)
                if firstError == nil { firstError = error }
            }
        }
        if let firstError, unreadable.count == Set(stores).count { throw firstError }
        return WordResults(entries: entries, total: total, offset: offset, undecodable: undecodable, unreadableStores: unreadable)
    }
    public func preferences() -> InputPreferences {
        let domain = "com.apple.inputmethod.CoreChineseEngineFramework" as CFString
        func value(_ key: String) -> (Bool, Bool) {
            if environment.fixture {
                let file = environment.userData.appendingPathComponent("input-preferences.plist")
                let values = (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Bool] } ?? [:]
                return (values[key] ?? true, values[key] != nil)
            }
            let explicit = CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber
            return (explicit?.boolValue ?? true, explicit != nil)
        }
        let frequency = value("adjustWordFrequency"), association = value("showAssociatedWords")
        return InputPreferences(frequency: frequency.0, association: association.0, frequencyExplicit: frequency.1, associationExplicit: association.1)
    }
    public func setPreference(_ key: String, value: Bool) throws {
        guard ["adjustWordFrequency", "showAssociatedWords"].contains(key) else { throw MaintenanceFailure(L10n.tr("设置项无效。")) }
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        if environment.fixture {
            let file = environment.userData.appendingPathComponent("input-preferences.plist")
            var values = (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Bool] } ?? [:]
            values[key] = value; try FileSafety.atomicWrite(try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0), to: file)
        } else {
            let domain = "com.apple.inputmethod.CoreChineseEngineFramework" as CFString
            CFPreferencesSetValue(key as CFString, value as CFBoolean, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { throw MaintenanceFailure(L10n.tr("系统未能保存设置。")) }
        }
        let current = preferences()
        guard (key == "adjustWordFrequency" ? current.frequency : current.association) == value else { throw MaintenanceFailure(L10n.tr("设置保存后校验未通过。")) }
    }
    public func backup(_ ids: Set<StoreID>) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        let chosen = try checked(ids, modifying: false)
        let runtime = InputRuntime(fixture: environment.fixture)
        let (record, warning) = try runtime.withQuietInput(families: Set(chosen.map(\.family))) {
            try capture(chosen, reason: "manual", runtime: runtime)
        }
        return MaintenanceOutcome(recordID: record.id, warnings: [warning].compactMap { $0 })
    }
    private func capture(_ ids: [StoreID], reason: String, runtime: InputRuntime) throws -> BackupRecord {
        let present = try ids.filter { try !validate($0).isEmpty }
        guard !present.isEmpty else { throw MaintenanceFailure(L10n.tr("所选数据尚未生成")) }
        let store = BackupStore(environment)
        var record = BackupRecord(kind: .inputMethod, system: false, owner: environment.uid, reason: reason)
        let folder = try store.create(record)
        do {
            for id in present {
                try runtime.assertQuiet(Set(ids.map(\.family)))
                let source = url(id), destination = folder.appendingPathComponent(id.rawValue, isDirectory: true)
                try FileSafety.makeDirectory(destination)
                var files: [SnapshotFile] = []
                if id.model {
                    let before = try FileSafety.objectIdentity(source)
                    for file in try validate(id) {
                        let relative = String(file.path.dropFirst(source.path.count + 1))
                        let target = destination.appendingPathComponent(relative)
                        try FileSafety.makeDirectory(target.deletingLastPathComponent())
                        try FileSafety.copyVerified(file, to: target)
                        let stamp = try FileSafety.identity(target)
                        files.append(SnapshotFile(relative: relative, digest: stamp.digest, bytes: stamp.bytes))
                    }
                    guard try FileSafety.objectIdentity(source) == before else { throw MaintenanceFailure(L10n.tr("模型在备份期间发生变化。")) }
                } else {
                    let target = destination.appendingPathComponent("lexicon.sqlite")
                    try LexiconDatabase(source).backup(to: target)
                    let stamp = try FileSafety.identity(target)
                    files = [SnapshotFile(relative: "lexicon.sqlite", digest: stamp.digest, bytes: stamp.bytes)]
                }
                record.snapshots.append(DataSnapshot(id: id.rawValue, payload: id.rawValue, files: files))
                try store.save(record)
            }
            try runtime.assertQuiet(Set(ids.map(\.family)))
            record.phase = .complete; try store.save(record); try store.verify(record)
            return record
        } catch { record.phase = .partial; record.issues.append(error.localizedDescription); try? store.save(record); throw error }
    }
    public func clear(_ ids: Set<StoreID>) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        return try mutate(ids, restoring: nil)
    }
    public func restore(_ id: String) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        let store = BackupStore(environment); let record = try store.load(id, system: false)
        guard record.kind == .inputMethod, record.phase == .complete, !record.snapshots.isEmpty else { throw MaintenanceFailure(L10n.tr("该备份尚未完整完成，不能用于替换当前数据。")) }
        try store.verify(record)
        let ids = Set(record.snapshots.compactMap { StoreID(rawValue: $0.id) })
        return try mutate(ids, restoring: record)
    }
    private func mutate(_ ids: Set<StoreID>, restoring: BackupRecord?) throws -> MaintenanceOutcome {
        let chosen = try checked(ids, modifying: true)
        let runtime = InputRuntime(fixture: environment.fixture)
        let (outcome, warning) = try runtime.withQuietInput(families: Set(chosen.map(\.family))) {
            let chosen = try checked(ids, modifying: true)
            let store = BackupStore(environment)
            let present = try chosen.filter { try !validate($0).isEmpty }
            if present.isEmpty && restoring == nil { throw MaintenanceFailure(L10n.tr("所选数据尚未生成")) }
            var record: BackupRecord
            if !present.isEmpty { record = try capture(present, reason: restoring == nil ? "beforeClear" : "beforeRestore", runtime: runtime) }
            else { record = BackupRecord(kind: .inputMethod, system: false, owner: environment.uid, reason: "beforeRestore"); _ = try store.create(record) }
            record.phase = .prepared
            let folder = try store.directory(record.id, system: false)
            let families = Set(chosen.map(\.family))
            var staged: [StoreID: URL] = [:]
            var installed: [URL] = []
            defer { for stage in staged.values where FileSafety.exists(stage) { try? FileManager.default.removeItem(at: stage) } }
            do {
                if let restoring {
                    try store.verify(restoring)
                    let sourceRoot = try store.directory(restoring.id, system: false)
                    for snapshot in restoring.snapshots {
                        guard let id = StoreID(rawValue: snapshot.id) else { throw MaintenanceFailure(L10n.tr("备份含未知数据源。")) }
                        let target = url(id)
                        guard FileSafety.exists(target.deletingLastPathComponent()) else { throw MaintenanceFailure(L10n.tr("目标目录尚未生成，请先启用对应输入法。")) }
                        let stage = target.deletingLastPathComponent().appendingPathComponent(".macpref-stage-" + UUID().uuidString)
                        staged[id] = stage
                        if id.model {
                            try FileSafety.makeDirectory(stage)
                            for file in snapshot.files {
                                let destination = stage.appendingPathComponent(file.relative)
                                try FileSafety.makeDirectory(destination.deletingLastPathComponent())
                                try FileSafety.copyVerified(sourceRoot.appendingPathComponent(snapshot.payload).appendingPathComponent(file.relative), to: destination)
                            }
                        } else {
                            guard snapshot.files.count == 1, snapshot.files[0].relative == "lexicon.sqlite" else { throw MaintenanceFailure(L10n.tr("词库备份格式无效。")) }
                            try FileSafety.copyVerified(sourceRoot.appendingPathComponent(snapshot.payload).appendingPathComponent("lexicon.sqlite"), to: stage)
                            _ = try LexiconDatabase(stage)
                        }
                    }
                }
                // Stage originals on their own volume; persist exact rollback locations before moving.
                var targets: [URL] = []
                for id in chosen where try !validate(id).isEmpty {
                    targets.append(url(id))
                    if !id.model {
                        for suffix in ["-wal", "-shm", "-journal"] { let extra = URL(fileURLWithPath: url(id).path + suffix); if FileSafety.exists(extra) { targets.append(extra) } }
                    }
                }
                for (index, target) in targets.enumerated() {
                    let rollback = target.deletingLastPathComponent().appendingPathComponent(".macpref-original-\(record.id)-\(index)")
                    // Payload names point inside the journal directory; rollback paths are derived, never trusted from disk.
                    record.journal.append(SavedFile(original: target.path, payload: "rollback-\(index)", identity: try FileSafety.objectIdentity(target)))
                    guard !FileSafety.exists(rollback) else { throw MaintenanceFailure(L10n.tr("存在尚未处理的维护暂存文件。")) }
                }
                try store.save(record)
                for i in record.journal.indices {
                    try runtime.assertQuiet(families)
                    let entry = record.journal[i]; let target = URL(fileURLWithPath: entry.original)
                    guard try FileSafety.objectIdentity(target) == entry.identity else { throw MaintenanceFailure(L10n.tr("输入法数据刚刚发生变化。")) }
                    let rollback = store.inputOriginalLocation(record, at: i)
                    try FileSafety.moveExclusive(target, to: rollback)
                    record.journal[i].moved = true; try store.save(record)
                }
                for id in chosen {
                    guard let stage = staged[id] else { continue }
                    try runtime.assertQuiet(families)
                    let target = url(id)
                    try FileSafety.moveExclusive(stage, to: target); installed.append(target)
                }
                try runtime.assertQuiet(families)
                record.phase = .complete; try store.save(record)
            } catch {
                var rollbackErrors: [String] = []
                // Keep any newly created data rather than deleting a concurrent writer's files.
                for target in installed.reversed() where FileSafety.exists(target) {
                    do {
                        let rescue = target.deletingLastPathComponent().appendingPathComponent(".macpref-rescue-" + UUID().uuidString)
                        try FileSafety.moveExclusive(target, to: rescue)
                        record.issues.append(L10n.tr("操作期间新生成的数据已另存：") + rescue.path)
                    }
                    catch { rollbackErrors.append(error.localizedDescription) }
                }
                for index in record.journal.indices.reversed() {
                    let rollback = store.inputOriginalLocation(record, at: index)
                    guard FileSafety.exists(rollback) else { continue }
                    let target = URL(fileURLWithPath: record.journal[index].original)
                    do {
                        if FileSafety.exists(target) { throw MaintenanceFailure(L10n.tr("原位置出现新数据，原件保留在暂存位置：") + rollback.path) }
                        try FileSafety.moveExclusive(rollback, to: target); record.journal[index].restored = true
                    } catch { rollbackErrors.append(error.localizedDescription) }
                }
                record.phase = rollbackErrors.isEmpty ? .rolledBack : .partial
                record.issues += [error.localizedDescription] + rollbackErrors; try? store.save(record)
                throw MaintenanceFailure(error.localizedDescription + (rollbackErrors.isEmpty ? L10n.tr(" 原数据已回滚，备份已保留。") : L10n.tr(" 请在备份记录中检查待恢复原件。")))
            }
            // A committed operation keeps originals in a named recovery area inside the backup.
            for index in record.journal.indices {
                let rollback = store.inputOriginalLocation(record, at: index)
                if FileSafety.exists(rollback) {
                    do { try FileSafety.moveExclusive(rollback, to: folder.appendingPathComponent(record.journal[index].payload)) }
                    catch { record.issues.append(L10n.tr("操作已完成，原件仍在暂存位置：") + rollback.path) }
                }
            }
            for stage in staged.values where FileSafety.exists(stage) { try? FileManager.default.removeItem(at: stage) }
            try store.save(record)
            return MaintenanceOutcome(recordID: record.id, warnings: record.issues)
        }
        return MaintenanceOutcome(recordID: outcome.recordID, warnings: outcome.warnings + [warning].compactMap { $0 })
    }
    public func recoverInterrupted(_ id: String) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        let store = BackupStore(environment); var record = try store.load(id, system: false)
        guard record.kind == .inputMethod, record.phase == .prepared || record.phase == .partial, !record.journal.isEmpty else { throw MaintenanceFailure(L10n.tr("该记录不包含待恢复的原件。")) }
        let families = Set(record.journal.compactMap { entry in StoreID.allCases.first { entry.original == url($0).path || entry.original.hasPrefix(url($0).path + "-") }?.family })
        let runtime = InputRuntime(fixture: environment.fixture)
        let (_, warning) = try runtime.withQuietInput(families: families) {
            var originals: [(Int, URL)] = []
            for index in record.journal.indices {
                let sibling = store.inputOriginalLocation(record, at: index)
                let saved = try store.payload(record.journal[index], record: record)
                if let source = [sibling, saved].first(where: FileSafety.exists) {
                    let target = URL(fileURLWithPath: record.journal[index].original)
                    guard !FileSafety.exists(target), try FileSafety.objectIdentity(source).digest == record.journal[index].identity.digest else { throw MaintenanceFailure(L10n.tr("原位置已有数据或原件校验失败，请先查看路径详情。")) }
                    originals.append((index, source))
                }
            }
            guard !originals.isEmpty else { throw MaintenanceFailure(L10n.tr("未找到待恢复的暂存原件。")) }
            do {
                for (index, source) in originals {
                    try runtime.assertQuiet(families)
                    try FileSafety.moveExclusive(source, to: URL(fileURLWithPath: record.journal[index].original))
                    record.journal[index].restored = true; try store.save(record)
                }
                record.phase = .rolledBack
            } catch { record.phase = .partial; record.issues.append(error.localizedDescription); try? store.save(record); throw error }
            try store.save(record)
        }
        return MaintenanceOutcome(recordID: id, warnings: [warning].compactMap { $0 })
    }
    public func restart(family: String) throws -> MaintenanceOutcome {
        guard ["SCIM", "TCIM"].contains(family) else { throw MaintenanceFailure(L10n.tr("输入法范围无效。")) }
        let lease = try OperationLease(environment: environment); defer { withExtendedLifetime(lease) {} }
        let (_, warning) = try InputRuntime(fixture: environment.fixture).withQuietInput(families: [family]) { }
        return MaintenanceOutcome(warnings: [warning].compactMap { $0 })
    }
    public func fingerprints() -> [FileComparison] {
        status().map { row in
            var digest: String?
            if row.state == .ready || row.state == .locked {
                do {
                    var hash = SHA256()
                    for file in try validate(row.id) {
                        let stamp = try FileSafety.identity(file)
                        hash.update(data: Data((file.lastPathComponent + "\u{0}" + stamp.digest + "\n").utf8))
                    }
                    digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
                } catch { digest = nil }
            }
            return FileComparison(id: row.id, state: row.state, digest: digest, count: row.count, bytes: row.bytes)
        }
    }
}
