import Foundation
import SQLite3

public final class LexiconDatabase {
    private var connection: OpaquePointer?
    public init(_ url: URL) throws {
        _ = try FileSafety.identity(url)
        for suffix in ["-wal", "-shm", "-journal"] { try FileSafety.noLinks(URL(fileURLWithPath: url.path + suffix)) }
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let connection { sqlite3_close(connection) }; connection = nil
            throw MaintenanceFailure(L10n.tr("词库无法读取，请检查权限或文件格式。"))
        }
        sqlite3_busy_timeout(connection, 2000)
        var columns = Set<String>()
        try each("PRAGMA table_info(Words)") { statement in if let c = sqlite3_column_text(statement, 1) { columns.insert(String(cString: c)) } }
        guard Set(["Identifier", "Reading", "Surface"]).isSubset(of: columns) else { throw MaintenanceFailure(L10n.tr("词库结构未识别，未启用修改。")) }
    }
    deinit { if let connection { sqlite3_close(connection) } }
    public func count() throws -> Int {
        var count = 0
        try each("SELECT count(*) FROM Words") { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }
    public func browse(query: String, offset: Int, limit: Int = WordResults.pageSize, store: StoreID? = nil) throws -> WordResults {
        guard offset >= 0, limit > 0, limit <= 500 else { throw MaintenanceFailure(L10n.tr("分页参数无效。")) }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var total = 0, invalid = 0; var entries: [WordEntry] = []
        try each("SELECT Identifier, Surface, Reading FROM Words ORDER BY Identifier") { statement in
            guard let text = Self.string(statement, column: 1), let reading = Self.string(statement, column: 2) else { invalid += 1; return }
            guard query.isEmpty || text.localizedCaseInsensitiveContains(query) || reading.localizedCaseInsensitiveContains(query) else { return }
            if total >= offset, entries.count < limit {
                let id = WordEntry.ID(store: store, identifier: sqlite3_column_int64(statement, 0))
                entries.append(WordEntry(id: id, text: text, reading: reading))
            }
            total += 1
        }
        return WordResults(entries: entries, total: total, offset: offset, undecodable: invalid)
    }
    public func backup(to destination: URL) throws {
        try FileSafety.noLinks(destination)
        guard !FileSafety.exists(destination) else { throw MaintenanceFailure(L10n.tr("备份位置已有文件。")) }
        var target: OpaquePointer?
        guard sqlite3_open_v2(destination.path, &target, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_EXCLUSIVE, nil) == SQLITE_OK else { if let target { sqlite3_close(target) }; throw MaintenanceFailure(L10n.tr("无法创建词库备份。")) }
        defer { sqlite3_close(target) }
        _ = chmod(destination.path, 0o600)
        guard let backup = sqlite3_backup_init(target, "main", connection, "main") else { throw MaintenanceFailure(L10n.tr("无法启动一致性备份。")) }
        let deadline = Date().addingTimeInterval(8)
        var status: Int32
        repeat {
            status = sqlite3_backup_step(backup, 128)
            if status == SQLITE_BUSY || status == SQLITE_LOCKED { Thread.sleep(forTimeInterval: 0.04) }
        } while [SQLITE_OK, SQLITE_BUSY, SQLITE_LOCKED].contains(status) && Date() < deadline
        let finished = sqlite3_backup_finish(backup)
        guard status == SQLITE_DONE, finished == SQLITE_OK else { throw MaintenanceFailure(L10n.tr("词库正在持续写入，未能完成备份。")) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(target, "PRAGMA quick_check", -1, &statement, nil) == SQLITE_OK else { throw MaintenanceFailure(L10n.tr("无法检查备份完整性。")) }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0), String(cString: value) == "ok" else { throw MaintenanceFailure(L10n.tr("词库备份完整性检查失败。")) }
        let handle = try FileHandle(forWritingTo: destination); try handle.synchronize(); try handle.close()
    }
    private func each(_ sql: String, row: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw MaintenanceFailure(L10n.tr("词库查询失败。")) }
        defer { sqlite3_finalize(statement) }
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW { try row(statement); code = sqlite3_step(statement) }
        guard code == SQLITE_DONE else { throw MaintenanceFailure(L10n.tr("词库读取未完成，请稍后重试。")) }
    }
    private static func string(_ statement: OpaquePointer, column: Int32) -> String? {
        if sqlite3_column_type(statement, column) == SQLITE_TEXT, let c = sqlite3_column_text(statement, column) { return String(cString: c) }
        guard sqlite3_column_type(statement, column) == SQLITE_BLOB, let pointer = sqlite3_column_blob(statement, column) else { return nil }
        let data = Data(bytes: pointer, count: Int(sqlite3_column_bytes(statement, column)))
        guard data.count % 2 == 0 else { return nil }
        return String(data: data, encoding: .utf16LittleEndian)?.trimmingCharacters(in: .controlCharacters)
    }
}
