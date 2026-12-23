import CryptoKit
import Darwin
import Foundation

public struct MaintenanceEnvironment {
    public let home: URL
    public let library: URL
    public let uid: UInt32
    public let fixture: Bool
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, library: URL = URL(fileURLWithPath: "/Library"), uid: UInt32 = getuid(), fixture: Bool = false) throws {
        self.home = home; self.library = library; self.uid = uid; self.fixture = fixture
        try FileSafety.noLinks(home); try FileSafety.noLinks(library)
        if fixture {
            guard self.home.path != FileManager.default.homeDirectoryForCurrentUser.path else { throw MaintenanceFailure(L10n.tr("测试环境不能使用真实用户目录。")) }
            guard FileManager.default.fileExists(atPath: self.home.appendingPathComponent(".macpref-fixture").path) else { throw MaintenanceFailure(L10n.tr("测试环境缺少有效标记。")) }
            guard self.library.path.hasPrefix(self.home.deletingLastPathComponent().path + "/") else { throw MaintenanceFailure(L10n.tr("测试系统目录必须位于隔离根目录内：") + self.library.path + " | " + self.home.deletingLastPathComponent().path) }
        } else if self.library.path != "/Library" { throw MaintenanceFailure(L10n.tr("系统目录无效。")) }
    }
    public var userData: URL { home.appendingPathComponent("Library/Application Support/MacPref", isDirectory: true) }
    public var systemData: URL { library.appendingPathComponent("Application Support/MacPref", isDirectory: true) }
    public func backupRoot(system: Bool) -> URL { (system ? systemData : userData).appendingPathComponent("Backups", isDirectory: true) }
    func dataOwner(system: Bool) -> UInt32 { system && !fixture ? 0 : uid }
    func checkedDataRoot(system: Bool) throws -> URL {
        let directory = system ? systemData : userData
        try FileSafety.noLinks(directory)
        do {
            let info = try FileSafety.info(directory)
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == dataOwner(system: system),
                  info.st_mode & 0o022 == 0 else {
                throw MaintenanceFailure(L10n.tr("数据目录的类型、所有者或权限不正确：\(directory.path)"))
            }
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return directory
        }
        return directory
    }
    public var backgroundRoots: [URL] { [home.appendingPathComponent("Library/LaunchAgents"), home.appendingPathComponent("Library/PrivilegedHelperTools")] + ["LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools"].map { library.appendingPathComponent($0) } }
    public func backgroundScope(_ path: String) throws -> Bool {
        let url = URL(fileURLWithPath: path)
        guard !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }), backgroundRoots.contains(url.deletingLastPathComponent()) else { throw MaintenanceFailure(L10n.tr("路径不在允许的后台项目录中。")) }
        return !url.path.hasPrefix(home.path + "/")
    }
}

public enum FileSafety {
    public static func permissionDenied(_ error: Error) -> Bool {
        let value = error as NSError
        if value.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(value.code) { return true }
        if value.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(value.code) { return true }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? Error { return permissionDenied(underlying) }
        return false
    }
    public static func info(_ url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path]) }
        return value
    }
    public static func exists(_ url: URL) -> Bool { (try? info(url)) != nil }
    public static func noLinks(_ url: URL) throws {
        guard url.path.hasPrefix("/"), !url.path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { throw MaintenanceFailure(L10n.tr("路径未规范化。")) }
        var part = url
        while part.path != "/" {
            do { if try info(part).st_mode & S_IFMT == S_IFLNK { throw MaintenanceFailure(L10n.tr("路径包含链接，已停止操作。")) } }
            catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { }
            part.deleteLastPathComponent()
        }
    }
    public static func digest(_ url: URL) throws -> String {
        try noLinks(url)
        let before = try info(url)
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size <= 512 * 1024 * 1024 else { throw MaintenanceFailure(L10n.tr("文件类型或大小超出支持范围。")) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        let after = try info(url)
        guard before.st_ino == after.st_ino, before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw MaintenanceFailure(L10n.tr("读取期间文件发生变化，请刷新后重试。")) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func identity(_ url: URL) throws -> FileIdentity {
        let hash = try digest(url)
        let s = try info(url)
        return FileIdentity(device: UInt64(s.st_dev), inode: s.st_ino, bytes: s.st_size, modified: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9, digest: hash)
    }
    public static func objectIdentity(_ url: URL) throws -> FileIdentity {
        let s = try info(url)
        if s.st_mode & S_IFMT == S_IFREG { return try identity(url) }
        let files = try regularFiles(url)
        var hash = SHA256(); var bytes: Int64 = 0
        for file in files {
            let item = try identity(file); bytes += item.bytes
            hash.update(data: Data((String(file.path.dropFirst(url.path.count)) + "\u{0}" + item.digest + "\n").utf8))
        }
        return FileIdentity(device: UInt64(s.st_dev), inode: s.st_ino, bytes: bytes, modified: Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9, digest: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    public static func mutable(_ url: URL) throws {
        try noLinks(url)
        for path in [url, url.deletingLastPathComponent()] where exists(path) {
            if try info(path).st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { throw MaintenanceFailure(L10n.tr("文件或目录已锁定，请先解除锁定。")) }
        }
    }
    public static func regularFiles(_ root: URL) throws -> [URL] {
        try noLinks(root)
        let s = try info(root)
        if s.st_mode & S_IFMT == S_IFREG { _ = try identity(root); return [root] }
        guard s.st_mode & S_IFMT == S_IFDIR else { throw MaintenanceFailure(L10n.tr("数据类型无法识别。")) }
        var failure: Error?
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, error in failure = error; return false }) else { throw MaintenanceFailure(L10n.tr("无法读取数据目录。")) }
        var files: [URL] = []; var bytes: Int64 = 0
        for case let child as URL in enumerator {
            try noLinks(child)
            let childInfo = try info(child)
            if childInfo.st_mode & S_IFMT == S_IFDIR { continue }
            guard childInfo.st_mode & S_IFMT == S_IFREG else { throw MaintenanceFailure(L10n.tr("数据中存在未知文件类型。")) }
            bytes += childInfo.st_size; files.append(child)
            guard files.count <= 4096, bytes <= 512 * 1024 * 1024 else { throw MaintenanceFailure(L10n.tr("数据超过支持的管理范围。")) }
        }
        if let failure { throw failure }
        return files.sorted { $0.path < $1.path }
    }
    public static func makeDirectory(_ url: URL, mode: Int16 = 0o700) throws {
        try noLinks(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: mode)])
    }
    public static func atomicWrite(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
        try noLinks(url)
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".write-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: NSNumber(value: mode)]) else { throw MaintenanceFailure(L10n.tr("无法保存操作记录。")) }
        let handle = try FileHandle(forWritingTo: temporary); try handle.synchronize(); try handle.close()
        if rename(temporary.path, url.path) != 0 { try? FileManager.default.removeItem(at: temporary); throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let fd = open(url.deletingLastPathComponent().path, O_RDONLY)
        if fd >= 0 { _ = fsync(fd); close(fd) }
    }
    public static func copyVerified(_ source: URL, to destination: URL) throws {
        let before = try identity(source)
        try noLinks(destination)
        guard !exists(destination) else { throw MaintenanceFailure(L10n.tr("暂存位置已存在文件。")) }
        try FileManager.default.copyItem(at: source, to: destination)
        guard try identity(source) == before, try digest(destination) == before.digest else { throw MaintenanceFailure(L10n.tr("文件复制校验失败。")) }
    }
    public static func moveExclusive(_ source: URL, to target: URL) throws {
        try noLinks(source); try noLinks(target)
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: target.path]) }
    }
}

public struct ProcessResult { public let status: Int32; public let output: String; public let error: String }
public enum Command {
    public static func run(_ path: String, _ args: [String], timeout: TimeInterval = 20) throws -> ProcessResult {
        let process = Process(); process.executableURL = URL(fileURLWithPath: path); process.arguments = args
        let stdout = Pipe(), stderr = Pipe()
        process.standardInput = FileHandle.nullDevice; process.standardOutput = stdout; process.standardError = stderr
        var errorData = Data()
        let group = DispatchGroup()
        try process.run()
        group.enter(); DispatchQueue.global().async { errorData = stderr.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate(); DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } } } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = stdout.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit(); group.wait(); watchdog.cancel()
        return ProcessResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self), error: String(decoding: errorData, as: UTF8.self))
    }
}
