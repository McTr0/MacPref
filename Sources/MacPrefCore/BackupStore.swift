import Darwin
import Foundation

public final class OperationLease {
    enum Purpose: String { case maintenance = "operation.lock", modules = "modules.lock" }
    private let descriptor: Int32
    public convenience init(environment: MaintenanceEnvironment, system: Bool = false) throws {
        try self.init(environment: environment, system: system, purpose: .maintenance)
    }
    convenience init(environment: MaintenanceEnvironment, system: Bool = false, purpose: Purpose) throws {
        if system && !environment.fixture && geteuid() != 0 {
            throw MaintenanceFailure(L10n.tr("系统文件操作需要管理员授权。"))
        }
        let directory = try environment.checkedDataRoot(system: system)
        try FileSafety.makeDirectory(directory, mode: system ? 0o755 : 0o700)
        _ = try environment.checkedDataRoot(system: system)
        try self.init(directory: directory, owner: environment.dataOwner(system: system), purpose: purpose)
    }

    private init(directory: URL, owner: UInt32, purpose: Purpose) throws {
        let path = directory.appendingPathComponent(purpose.rawValue)
        try FileSafety.noLinks(path)
        let fd = open(path.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
              status.st_uid == owner, status.st_mode & 0o022 == 0, status.st_nlink == 1 else {
            close(fd)
            throw MaintenanceFailure(L10n.tr("数据目录的类型、所有者或权限不正确：\(path.path)"))
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw MaintenanceFailure(L10n.tr("另一个维护操作正在进行，请稍后重试。"))
        }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

public struct BackupStore {
    public let environment: MaintenanceEnvironment
    public init(_ environment: MaintenanceEnvironment) { self.environment = environment }
    public static func checkRootOwnership(_ url: URL) throws {
        try FileSafety.noLinks(url)
        let info = try FileSafety.info(url)
        guard info.st_uid == 0, info.st_mode & 0o022 == 0 else { throw MaintenanceFailure(L10n.tr("系统备份目录的所有者或权限不正确。")) }
    }
    public func directory(_ id: String, system: Bool) throws -> URL {
        try directory(id, under: checkedBackupRoot(system: system))
    }
    private func checkedBackupRoot(system: Bool) throws -> URL {
        try environment.checkedDataRoot(system: system).appendingPathComponent("Backups", isDirectory: true)
    }
    private func directory(_ id: String, under root: URL) throws -> URL {
        guard UUID(uuidString: id) != nil, id == id.lowercased() else { throw MaintenanceFailure(L10n.tr("备份编号无效。")) }
        let url = root.appendingPathComponent(id, isDirectory: true)
        try FileSafety.noLinks(url)
        return url
    }
    public func create(_ record: BackupRecord) throws -> URL {
        if record.system && !environment.fixture && geteuid() != 0 {
            throw MaintenanceFailure(L10n.tr("系统文件操作需要管理员授权。"))
        }
        let root = try checkedBackupRoot(system: record.system)
        try FileSafety.makeDirectory(root, mode: record.system ? 0o755 : 0o700)
        if record.system && !environment.fixture {
            for url in [root, root.deletingLastPathComponent(), root.deletingLastPathComponent().deletingLastPathComponent()] { try Self.checkRootOwnership(url) }
        }
        let folder = try directory(record.id, under: root)
        guard !FileSafety.exists(folder) else { throw MaintenanceFailure(L10n.tr("备份编号已存在。")) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: record.system ? 0o755 : 0o700])
        try save(record)
        return folder
    }
    public func save(_ record: BackupRecord) throws {
        let folder = try directory(record.id, system: record.system)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileSafety.atomicWrite(try encoder.encode(record), to: folder.appendingPathComponent("manifest.json"), mode: record.system ? 0o644 : 0o600)
    }
    public func load(_ id: String, system: Bool) throws -> BackupRecord {
        let folder = try directory(id, system: system)
        let manifest = folder.appendingPathComponent("manifest.json")
        try FileSafety.noLinks(manifest)
        if system && !environment.fixture && geteuid() == 0 {
            for url in [folder.deletingLastPathComponent(), folder, manifest] { try Self.checkRootOwnership(url) }
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(BackupRecord.self, from: Data(contentsOf: manifest))
        guard record.version == 1, record.id == id, record.system == system, record.owner == environment.uid else { throw MaintenanceFailure(L10n.tr("备份版本或所属用户不匹配。")) }
        if record.kind == .backgroundSwitches {
            guard !system, record.phase == .complete, let states = record.backgroundSwitches,
                  record.files.isEmpty, record.journal.isEmpty, record.snapshots.isEmpty,
                  Set(states.map(\.id)).count == states.count else {
                throw MaintenanceFailure(L10n.tr("后台开关备份校验失败。"))
            }
            return record
        }
        guard record.backgroundSwitches == nil else { throw MaintenanceFailure(L10n.tr("备份范围不匹配。")) }
        var seen = Set<String>()
        for file in record.files + record.journal {
            guard seen.insert(file.original).inserted, validRelative(file.payload), !file.original.contains("/../") else { throw MaintenanceFailure(L10n.tr("备份包含无效或重复的路径。")) }
            if record.kind == .background {
                guard try environment.backgroundScope(file.original) == system else { throw MaintenanceFailure(L10n.tr("备份范围不匹配。")) }
            } else {
                let valid = StoreID.allCases.contains { store in
                    let path = environment.home.appendingPathComponent(store.relativePath).path
                    return file.original == path || ["-wal", "-shm", "-journal"].contains { file.original == path + $0 }
                }
                guard valid else { throw MaintenanceFailure(L10n.tr("备份包含未知的输入法路径。")) }
            }
        }
        guard Set(record.snapshots.map(\.id)).count == record.snapshots.count else { throw MaintenanceFailure(L10n.tr("备份数据源重复。")) }
        for snapshot in record.snapshots {
            guard StoreID(rawValue: snapshot.id) != nil, validRelative(snapshot.payload), !snapshot.files.isEmpty,
                  Set(snapshot.files.map(\.relative)).count == snapshot.files.count,
                  snapshot.files.allSatisfy({ validRelative($0.relative) }) else { throw MaintenanceFailure(L10n.tr("备份数据源无效。")) }
        }
        return record
    }
    public func records() -> (records: [BackupRecord], unreadable: Int) {
        var records: [BackupRecord] = []; var unreadable = 0
        for system in [false, true] {
            do {
                let root = try checkedBackupRoot(system: system)
                try FileSafety.noLinks(root)
                do { _ = try FileSafety.info(root) }
                catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { continue }
                for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where UUID(uuidString: folder.lastPathComponent) != nil {
                    do { records.append(try load(folder.lastPathComponent, system: system)) }
                    catch { unreadable += 1 }
                }
            } catch { unreadable += 1 }
        }
        return (records.sorted { $0.created > $1.created }, unreadable)
    }
    public func payload(_ file: SavedFile, record: BackupRecord) throws -> URL {
        guard validRelative(file.payload) else { throw MaintenanceFailure(L10n.tr("备份路径无效。")) }
        let url = try directory(record.id, system: record.system).appendingPathComponent(file.payload)
        try FileSafety.noLinks(url)
        return url
    }
    public func remaining(_ record: BackupRecord) -> Int {
        record.files.filter { (try? payload($0, record: record)).map(FileSafety.exists) == true }.count
    }
    func inputOriginalLocation(_ record: BackupRecord, at index: Int) -> URL {
        URL(fileURLWithPath: record.journal[index].original).deletingLastPathComponent()
            .appendingPathComponent(".macpref-original-\(record.id)-\(index)")
    }
    public func canTrashPersonalBackup(_ record: BackupRecord) -> Bool {
        guard !record.system else { return false }
        if record.kind == .background {
            guard record.phase == .restored else { return false }
            return record.files.allSatisfy { file in
                guard !file.moved || file.restored, let saved = try? payload(file, record: record) else { return false }
                do {
                    _ = try FileSafety.info(saved)
                    return false
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                    return true
                } catch {
                    return false
                }
            }
        }
        let interrupted = [.prepared, .partial].contains(record.phase)
        return record.journal.enumerated().allSatisfy { index, original in
            if original.restored { return true }
            guard let saved = try? payload(original, record: record) else { return false }
            if FileSafety.exists(saved) { return !interrupted }
            do {
                _ = try FileSafety.info(inputOriginalLocation(record, at: index))
                return false
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                return true
            } catch {
                return false
            }
        }
    }
    public func trashPersonalBackup(_ id: String) throws {
        let lease = try OperationLease(environment: environment)
        defer { withExtendedLifetime(lease) {} }
        let record = try load(id, system: false)
        guard canTrashPersonalBackup(record) else { throw MaintenanceFailure(L10n.tr("这份备份有待恢复的原件。")) }
        let source = try directory(id, system: false)
        try FileSafety.mutable(source)
        if environment.fixture {
            let trash = environment.home.appendingPathComponent(".Trash", isDirectory: true)
            try FileSafety.makeDirectory(trash)
            try FileSafety.moveExclusive(source, to: trash.appendingPathComponent(id))
        } else {
            try FileManager.default.trashItem(at: source, resultingItemURL: nil)
        }
    }
    public func verify(_ record: BackupRecord) throws {
        let root = try directory(record.id, system: record.system)
        for snapshot in record.snapshots {
            for file in snapshot.files {
                let url = root.appendingPathComponent(snapshot.payload).appendingPathComponent(file.relative)
                guard try FileSafety.identity(url).digest == file.digest, try FileSafety.info(url).st_size == file.bytes else { throw MaintenanceFailure(L10n.tr("备份校验失败，未修改当前数据。")) }
            }
        }
    }
    private func validRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
    }
}
