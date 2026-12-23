import Darwin
import Foundation
import Security
import ServiceManagement

public enum BackgroundReadFailure: LocalizedError, Equatable {
    case canceled, denied, interactionUnavailable, queryFailed, unsupportedFormat
    public var errorDescription: String? {
        switch self {
        case .canceled: return L10n.tr("已取消读取")
        case .denied: return L10n.tr("macOS 后台记录访问受限")
        case .interactionUnavailable: return L10n.tr("授权窗口不可用")
        case .queryFailed: return L10n.tr("无法读取 macOS 后台记录")
        case .unsupportedFormat: return L10n.tr("无法识别 macOS 后台记录格式")
        }
    }
}

public struct BackgroundService {
    public let environment: MaintenanceEnvironment
    public init(_ environment: MaintenanceEnvironment) { self.environment = environment }
    public func scan() -> ScanReport {
        var items: [BackgroundItem] = []; var warnings: [String] = []
        for root in environment.backgroundRoots {
            do {
                _ = try FileSafety.info(root)
                try FileSafety.noLinks(root)
                for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
                    let helper = root.lastPathComponent == "PrivilegedHelperTools"
                    guard helper || url.pathExtension == "plist" else { continue }
                    let system = try environment.backgroundScope(url.path)
                    items.append(inspect(url, system: system, helper: helper))
                }
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                continue
            } catch {
                warnings.append(root.path + "：" + error.localizedDescription)
            }
        }
        let order: [BackgroundState: Int] = [.missing: 0, .review: 1, .present: 2, .inaccessible: 3, .emptyConfiguration: 4]
        let ordered = items.sorted { (order[$0.state]!, $0.name, $0.path) < (order[$1.state]!, $1.name, $1.path) }
        return ScanReport(items: BackgroundAppOwnership(environment).assignLegacyOwners(to: ordered), warnings: warnings)
    }

    private func inspect(_ url: URL, system: Bool, helper: Bool) -> BackgroundItem {
        let kind: BackgroundKind = helper ? .helper
            : url.deletingLastPathComponent().lastPathComponent == "LaunchDaemons" ? .daemon : .agent
        let category = kind.title
        var label = ""
        var program: String?
        var identity: FileIdentity?
        var state = BackgroundState.review
        var explanation = ""
        do {
            let info = try FileSafety.info(url)
            let type = info.st_mode & S_IFMT
            if helper && type == S_IFDIR && url.pathExtension.lowercased() == "bundle" {
                state = .present
                explanation = L10n.tr("辅助程序包")
            } else {
                guard type == S_IFREG, info.st_size <= 64 * 1024 * 1024 else {
                    throw MaintenanceFailure(L10n.tr("文件类型或大小需核对。"))
                }
                let signature = try FileSafety.identity(url)
                if helper {
                    state = .present
                } else {
                    let contents = try Data(contentsOf: url)
                    let plist: Any = contents.isEmpty ? [String: Any]()
                        : try PropertyListSerialization.propertyList(from: contents, format: nil)
                    guard let configuration = plist as? [String: Any] else {
                        throw MaintenanceFailure(L10n.tr("启动项格式无法识别。"))
                    }
                    label = configuration["Label"] as? String ?? ""
                    let arguments = configuration["ProgramArguments"] as? [String] ?? []
                    program = configuration["Program"] as? String ?? arguments.first
                    if configuration.isEmpty {
                        state = .emptyConfiguration
                        explanation = L10n.tr("此文件未定义启动服务。")
                    } else {
                        (state, explanation) = targetStatus(program)
                    }
                }
                do {
                    try FileSafety.mutable(url)
                    identity = signature
                } catch {
                    if explanation.isEmpty { explanation = error.localizedDescription }
                }
            }
        } catch {
            state = FileSafety.permissionDenied(error) ? .inaccessible : .review
            explanation = error.localizedDescription
        }
        let application = program.flatMap(BackgroundInventory.enclosingApp)
        let name = application.map { path in
            BackgroundAppOwnership.displayName(at: path) ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        } ?? (label.isEmpty ? (helper ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent) : label)
        return BackgroundItem(path: url.path, name: name, label: label, category: category, system: system,
                              program: program, application: application, state: state, explanation: explanation, identity: identity)
    }

    private func targetStatus(_ program: String?) -> (BackgroundState, String) {
        guard let program, program.hasPrefix("/") else { return (.review, L10n.tr("相对程序路径或间接启动")) }
        var target = stat()
        if stat(program, &target) == 0 { return (.present, "") }
        let failure = errno
        switch failure {
        case ENOENT: return (.missing, "")
        case EACCES, EPERM: return (.inaccessible, L10n.tr("目标程序访问受限"))
        default:
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(failure), userInfo: [NSFilePathErrorKey: program])
            return (.review, error.localizedDescription)
        }
    }

    public func registrations() throws -> [Registration] {
        let output: String
        if environment.fixture {
            let source = environment.home.appendingPathComponent("background-registrations.txt")
            guard FileSafety.exists(source) else { return [] }
            try FileSafety.noLinks(source)
            output = try String(contentsOf: source, encoding: .utf8)
        } else {
            // sfltool may present its own administrator dialog. Only call this
            // in response to an explicit refresh, never as part of file scanning.
            let result = try Command.run("/usr/bin/sfltool", ["dumpbtm"], timeout: 180)
            guard result.status == 0 else { throw Self.registrationFailure(result) }
            output = result.output
        }
        guard output.contains("Records for UID"), output.contains("Items:") else {
            throw BackgroundReadFailure.unsupportedFormat
        }
        let records = Self.parseRegistrations(output)
        let headers = output.split(whereSeparator: \.isNewline).filter {
            $0.trimmingCharacters(in: .whitespaces).range(of: #"^#\d+:$"#, options: .regularExpression) != nil
        }
        guard records.count == headers.count, Set(records.map(\.id)).count == records.count else {
            throw BackgroundReadFailure.unsupportedFormat
        }
        return records
    }
    static func registrationFailure(_ result: ProcessResult) -> BackgroundReadFailure {
        // Authorization Services reports OSStatus through sfltool's diagnostic.
        // Match full numeric codes; do not guess cancellation from any failure.
        let text = result.error
        func contains(_ code: OSStatus) -> Bool {
            text.range(of: "Code=" + String(code) + #"(?![0-9])"#, options: .regularExpression) != nil
        }
        if contains(errAuthorizationCanceled) { return .canceled }
        if contains(errAuthorizationDenied) { return .denied }
        if contains(errAuthorizationInteractionNotAllowed) { return .interactionUnavailable }
        return .queryFailed
    }
    public static func parseRegistrations(_ text: String) -> [Registration] {
        BackgroundInventory.parse(text)
    }

    public func runningExecutablePaths() -> Set<String>? {
        guard !environment.fixture else { return nil }
        let query = UInt32(PROC_UID_ONLY)
        let estimatedBytes = proc_listpids(query, environment.uid, nil, 0)
        guard estimatedBytes > 0 else { return nil }

        let pidSize = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating: 0, count: Int(estimatedBytes) / pidSize + 64)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(query, environment.uid, buffer.baseAddress, Int32(buffer.count))
        }
        guard bytes > 0 else { return nil }

        // libproc's PROC_PIDPATHINFO_MAXSIZE is four times MAXPATHLEN.
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var processes: [pid_t: String] = [:]
        for pid in pids.prefix(Int(bytes) / pidSize) where pid > 0 {
            let path = pathBuffer.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let start = buffer.baseAddress,
                      proc_pidpath(pid, start, UInt32(buffer.count)) > 0 else { return nil }
                return String(validatingUTF8: start)
            }
            if let path { processes[pid] = URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        }
        guard !processes.isEmpty else { return nil }
        let paths = Set(processes.values)
        return paths.union(launchApplicationPrograms(for: processes, observedPaths: paths))
    }

    private func launchApplicationPrograms(for processes: [pid_t: String], observedPaths: Set<String>) -> Set<String> {
        // Some launchers exec another binary in Contents/MacOS. For those PIDs,
        // confirm the original executable against the operating system's app job.
        var expectedPrograms: [pid_t: String] = [:]
        for (pid, path) in processes {
            guard let app = BackgroundInventory.enclosingApp(path),
                  URL(fileURLWithPath: path).deletingLastPathComponent().path == app + "/Contents/MacOS",
                  let executable = Bundle(path: app)?.executableURL?.resolvingSymlinksInPath().path,
                  !observedPaths.contains(executable) else { continue }
            expectedPrograms[pid] = executable
        }
        let domain = "gui/\(environment.uid)"
        let deadline = ContinuousClock.now + .seconds(2)
        guard !expectedPrograms.isEmpty,
              let domainJobs = try? Command.run("/bin/launchctl", ["print", domain], timeout: 1),
              domainJobs.status == 0 else { return [] }
        var programs = Set<String>()
        for (pid, label) in BackgroundInventory.applicationJobLabels(domainJobs.output) {
            guard ContinuousClock.now < deadline else { break }
            guard let expected = expectedPrograms[pid],
                  let job = try? Command.run("/bin/launchctl", ["print", "\(domain)/\(label)"], timeout: 1),
                  BackgroundInventory.launchApplicationProgram(job, pid: pid) == expected else { continue }
            programs.insert(expected)
        }
        return programs
    }

    public func fileJobStates(for files: [BackgroundItem]) -> [String: BackgroundRuntime] {
        guard !environment.fixture else { return [:] }

        let deadline = ContinuousClock.now + .seconds(4)
        var states: [String: BackgroundRuntime] = [:]
        for file in files {
            guard ContinuousClock.now < deadline else { break }
            guard let label = file.launchdLabel else { continue }
            let domain = file.kind == .daemon ? "system" : "gui/\(environment.uid)"
            let target = "\(domain)/\(label)"
            guard let result = try? Command.run("/bin/launchctl", ["print", target], timeout: 1) else { continue }
            states[file.path] = BackgroundInventory.launchFileRuntime(result, configurationPath: file.path, label: label)
        }
        return states
    }

    public func systemSnapshot() throws -> BackgroundSystemSnapshot {
        let records = try registrations()
        let snapshot = BackgroundSystemSnapshot(registrations: records, userJobs: [:], capturedAt: Date())
        return refreshingJobs(in: snapshot)
    }

    public func refreshingJobs(in snapshot: BackgroundSystemSnapshot) -> BackgroundSystemSnapshot {
        let userJobs = environment.fixture ? [:] : launchJobs(in: kSMDomainUserLaunchd) ?? currentUserJobs()
        let systemJobs = environment.fixture ? [:] : launchJobs(in: kSMDomainSystemLaunchd) ?? [:]
        return BackgroundSystemSnapshot(registrations: snapshot.registrations, userJobs: userJobs,
                                        systemJobs: systemJobs, capturedAt: snapshot.capturedAt)
    }

    private func launchJobs(in domain: CFString) -> [String: Bool]? {
        // Service Management's structured job dictionaries work across both
        // domains. If unavailable, the runtime of unobserved jobs stays unknown.
        guard let jobs = SMCopyAllJobDictionaries(domain)?.takeRetainedValue() as? [[String: Any]] else {
            return nil
        }
        return BackgroundInventory.jobStates(jobs)
    }

    private func currentUserJobs() -> [String: Bool] {
        guard let result = try? Command.run("/bin/launchctl", ["list"], timeout: 5), result.status == 0 else { return [:] }
        return BackgroundInventory.parseJobs(result.output)
    }

    private func registrationCheckURL() throws -> URL {
        let root = try environment.checkedDataRoot(system: false)
        let url = root.appendingPathComponent("BackgroundRecordCheck.json")
        try FileSafety.noLinks(url)
        return url
    }

    public func pendingRegistrationCheck() -> BackgroundRecordTarget? {
        guard let url = try? registrationCheckURL(), let info = try? FileSafety.info(url),
              info.st_mode & S_IFMT == S_IFREG, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BackgroundRecordTarget.self, from: data)
    }

    public func rememberRegistrationCheck(_ target: BackgroundRecordTarget?) throws {
        let url = try registrationCheckURL()
        if let target {
            try FileSafety.makeDirectory(url.deletingLastPathComponent())
            try FileSafety.atomicWrite(JSONEncoder().encode(target), to: url)
        } else if let info = try? FileSafety.info(url), info.st_mode & S_IFMT == S_IFREG {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func resetRegistrations() throws {
        if environment.fixture {
            let lease = try OperationLease(environment: environment, system: true)
            defer { withExtendedLifetime(lease) {} }
            let source = environment.home.appendingPathComponent("background-registrations.txt")
            try FileSafety.atomicWrite(Data("Records for UID \(environment.uid):\nItems:\n".utf8), to: source)
            return
        }
        // sfltool requests its own authorization in the signed-in user's session.
        let result = try Command.run("/usr/bin/sfltool", ["resetbtm"], timeout: 180)
        try Self.checkRegistrationReset(result)
    }

    static func checkRegistrationReset(_ result: ProcessResult) throws {
        let lines = (result.output + "\n" + result.error).split(whereSeparator: \.isNewline)
        let failure = lines.compactMap { line -> String? in
            guard let marker = line.range(of: "Error resetting the database:") else { return nil }
            return line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
        }.first
        // sfltool can exit with status 0 after logging a database reset error.
        if result.status == 0, failure == nil,
           lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasSuffix("Database reset.") }) {
            return
        }
        switch registrationFailure(result) {
        case .canceled: throw CancellationError()
        case .denied: throw MaintenanceFailure(L10n.tr("macOS 拒绝了重置授权。"))
        case .interactionUnavailable: throw MaintenanceFailure(L10n.tr("授权窗口不可用"))
        default: break
        }
        var message = L10n.tr("无法重置 macOS 后台记录。")
        if let failure, !failure.isEmpty { message += "\n" + String(failure.prefix(300)) }
        throw MaintenanceFailure(message)
    }
    public func quarantine(_ items: [BackgroundItem], system: Bool) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment, system: system); defer { withExtendedLifetime(lease) {} }
        guard !items.isEmpty, items.count <= 200, Set(items.map(\.id)).count == items.count else { throw MaintenanceFailure(L10n.tr("请选择 1–200 个不同文件。")) }
        if system && !environment.fixture && geteuid() != 0 { throw MaintenanceFailure(L10n.tr("系统文件需要管理员授权。")) }
        for item in items {
            guard try environment.backgroundScope(item.path) == system, let identity = item.identity,
                  try FileSafety.identity(URL(fileURLWithPath: item.path)) == identity else { throw MaintenanceFailure(L10n.tr("文件在检查后发生变化，请刷新后重试。")) }
            try FileSafety.mutable(URL(fileURLWithPath: item.path))
        }
        let store = BackupStore(environment)
        var record = BackupRecord(kind: .background, system: system, owner: environment.uid, reason: "quarantine")
        record.files = items.enumerated().map { SavedFile(original: $0.element.path, payload: "file-\($0.offset)", identity: $0.element.identity!) }
        _ = try store.create(record)
        do {
            for i in record.files.indices {
                let file = record.files[i]; let source = URL(fileURLWithPath: file.original)
                guard try FileSafety.identity(source) == file.identity else { throw MaintenanceFailure(L10n.tr("文件刚刚发生变化，已停止后续操作。")) }
                if !environment.fixture, source.pathExtension == "plist", source.deletingLastPathComponent().lastPathComponent != "PrivilegedHelperTools" {
                    let domain = source.deletingLastPathComponent().lastPathComponent == "LaunchDaemons" ? "system" : "gui/\(environment.uid)"
                    let stopped = try Command.run("/bin/launchctl", ["bootout", domain, source.path])
                    if stopped.status != 0 { record.issues.append(source.lastPathComponent + L10n.tr("：系统未确认任务已卸载；若仍在运行，请注销后检查。")) }
                }
                try FileSafety.moveExclusive(source, to: store.payload(file, record: record))
                record.files[i].moved = true; try store.save(record)
            }
            record.phase = .complete
        } catch { record.phase = .partial; record.issues.append(error.localizedDescription) }
        try store.save(record)
        return MaintenanceOutcome(recordID: record.id, warnings: record.issues)
    }
    public func restore(_ id: String, system: Bool) throws -> MaintenanceOutcome {
        let lease = try OperationLease(environment: environment, system: system); defer { withExtendedLifetime(lease) {} }
        if system && !environment.fixture && geteuid() != 0 { throw MaintenanceFailure(L10n.tr("系统文件需要管理员授权。")) }
        let store = BackupStore(environment); var record = try store.load(id, system: system)
        guard record.kind == .background else { throw MaintenanceFailure(L10n.tr("这不是后台文件记录。")) }
        let indices = try record.files.indices.filter { try FileSafety.exists(store.payload(record.files[$0], record: record)) }
        guard !indices.isEmpty else { throw MaintenanceFailure(L10n.tr("这份记录已无可恢复的文件。")) }
        for index in indices {
            let file = record.files[index]; let target = URL(fileURLWithPath: file.original)
            try FileSafety.noLinks(target)
            guard !FileSafety.exists(target) else { throw MaintenanceFailure(L10n.tr("原位置已有文件，未覆盖：") + target.lastPathComponent) }
            guard try FileSafety.digest(store.payload(file, record: record)) == file.identity.digest else { throw MaintenanceFailure(L10n.tr("隔离文件校验失败。")) }
            guard FileManager.default.fileExists(atPath: target.deletingLastPathComponent().path) else { throw MaintenanceFailure(L10n.tr("原目录不存在，已停止恢复。")) }
        }
        do {
            for index in indices {
                let file = record.files[index]
                try FileSafety.moveExclusive(store.payload(file, record: record), to: URL(fileURLWithPath: file.original))
                record.files[index].restored = true; try store.save(record)
            }
            record.phase = .restored
        } catch { record.phase = .partial; record.issues.append(error.localizedDescription) }
        try store.save(record)
        return MaintenanceOutcome(recordID: id, warnings: record.phase == .partial ? record.issues : [])
    }
}
