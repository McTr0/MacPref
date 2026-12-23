import Carbon
import Darwin
import Foundation

public struct KeyboardSource: Identifiable, Equatable {
    public let id: String
    public let name: String
    public var safe: Bool { ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(id) }
}
public final class InputRuntime {
    private let fixture: Bool
    private var previewSelection = "com.apple.keylayout.ABC"
    public init(fixture: Bool = false) { self.fixture = fixture }
    private func property(_ source: TISInputSource, _ key: CFString) -> String {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return "" }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }
    private func describe(_ source: TISInputSource) -> KeyboardSource {
        let id = property(source, kTISPropertyInputSourceID)
        let name = property(source, kTISPropertyLocalizedName)
        return KeyboardSource(id: id, name: name.isEmpty ? id : name)
    }
    private func enabledKeyboards() -> [TISInputSource] {
        let filter: [String: Any] = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true,
            kTISPropertyInputSourceIsEnabled as String: true
        ]
        return TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    }
    @MainActor public func keyboardSources() -> [KeyboardSource] {
        if fixture { return previewSources }
        var ids = Set<String>()
        return enabledKeyboards().map(describe).filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
    }
    private var previewSources: [KeyboardSource] {
        [KeyboardSource(id: "com.apple.keylayout.ABC", name: L10n.tr("ABC · 测试数据")),
         KeyboardSource(id: "preview.simplified", name: L10n.tr("简体拼音")),
         KeyboardSource(id: "preview.traditional", name: L10n.tr("繁体拼音"))]
    }
    public func current() -> KeyboardSource {
        if fixture { return previewSources.first { $0.id == previewSelection } ?? previewSources[0] }
        if !Thread.isMainThread { return DispatchQueue.main.sync { self.current() } }
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return KeyboardSource(id: "", name: L10n.tr("未能读取输入法")) }
        return describe(source)
    }
    // Explicit user selection. Maintenance below retains its narrower list of safe sources.
    @MainActor public func selectKeyboard(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        if fixture {
            guard previewSources.contains(where: { $0.id == id }) else { return false }
            previewSelection = id
            return true
        }
        guard let source = enabledKeyboards().first(where: { property($0, kTISPropertyInputSourceID) == id }) else { return false }
        return TISSelectInputSource(source) == noErr && current().id == id
    }
    private func select(_ id: String) -> Bool {
        if !Thread.isMainThread { return DispatchQueue.main.sync { self.select(id) } }
        guard ["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(id) || id.hasPrefix("com.apple.inputmethod.SCIM.") || id.hasPrefix("com.apple.inputmethod.TCIM.") else { return false }
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return false }
        return sources.contains { TISSelectInputSource($0) == noErr }
    }
    public func withQuietInput<T>(families: Set<String>, action: () throws -> T) throws -> (T, String?) {
        if fixture { return (try action(), nil) }
        let original = current()
        guard original.safe || original.id.hasPrefix("com.apple.inputmethod.SCIM.") || original.id.hasPrefix("com.apple.inputmethod.TCIM.") else { throw MaintenanceFailure(L10n.tr("请完成当前组字，切换到 ABC 或系统中文输入法后再试。")) }
        var switched = false
        if !original.safe {
            guard select("com.apple.keylayout.ABC") || select("com.apple.keylayout.US") else { throw MaintenanceFailure(L10n.tr("无法切换到 ABC，请先在系统设置中添加 ABC 输入源。")) }
            switched = true
        }
        var restoreWarning: String?
        do {
            try assertSafe()
            try stop(families)
            let value = try action()
            if switched, !select(original.id) { restoreWarning = L10n.tr("请通过菜单栏切回原输入法。") }
            return (value, restoreWarning)
        } catch {
            if switched, !select(original.id) { throw MaintenanceFailure(error.localizedDescription + L10n.tr(" 请通过菜单栏切回原输入法。")) }
            throw error
        }
    }
    public func assertQuiet(_ families: Set<String>) throws {
        guard !fixture else { return }
        try assertSafe()
        guard try processes(families).isEmpty else { throw MaintenanceFailure(L10n.tr("输入法重新启动，已停止修改，请保持 ABC 后重试。")) }
    }
    private func assertSafe() throws { guard current().safe else { throw MaintenanceFailure(L10n.tr("输入源发生变化，已停止维护。")) } }
    private func processes(_ families: Set<String>) throws -> [Int32: String] {
        let expected = Set(families.flatMap { family in ["/System/Library/Input Methods/\(family).app/Contents/MacOS/\(family)", "/System/Library/Input Methods/\(family).app/Contents/PlugIns/\(family)_Extension.appex/Contents/MacOS/\(family)_Extension"] })
        let result = try Command.run("/bin/ps", ["-axo", "uid=,pid=,comm="])
        guard result.status == 0 else { throw MaintenanceFailure(L10n.tr("无法检查输入法进程。")) }
        var matches: [Int32: String] = [:]
        for line in result.output.components(separatedBy: .newlines) {
            let parts = line.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
            if parts.count == 3, UInt32(parts[0]) == getuid(), let pid = Int32(parts[1]), expected.contains(String(parts[2])) { matches[pid] = try identity(pid) }
        }
        return matches
    }
    private func identity(_ pid: Int32) throws -> String? {
        let result = try Command.run("/bin/ps", ["-p", String(pid), "-o", "uid=,lstart=,comm="])
        if result.status == 1 && result.output.isEmpty { return nil }
        guard result.status == 0 else { throw MaintenanceFailure(L10n.tr("无法核对输入法进程身份。")) }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func stop(_ families: Set<String>) throws {
        let originals = try processes(families)
        func remaining() throws -> [Int32: String] {
            try assertSafe()
            let now = try processes(families)
            guard now.allSatisfy({ originals[$0.key] == $0.value }) else { throw MaintenanceFailure(L10n.tr("输入法进程身份已变化，已停止维护。")) }
            return now
        }
        for pid in originals.keys {
            try assertSafe()
            guard try identity(pid) == originals[pid] else { continue }
            if kill(pid, SIGTERM) != 0 && errno != ESRCH { throw MaintenanceFailure(L10n.tr("无法退出对应输入法进程。")) }
        }
        let deadline = Date().addingTimeInterval(2)
        while try !remaining().isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        for (pid, value) in try remaining() {
            try assertSafe()
            guard try identity(pid) == value else { throw MaintenanceFailure(L10n.tr("进程身份已变化。")) }
            if kill(pid, SIGKILL) != 0 && errno != ESRCH { throw MaintenanceFailure(L10n.tr("输入法进程未能退出。")) }
        }
        let forcedDeadline = Date().addingTimeInterval(2)
        while try !remaining().isEmpty, Date() < forcedDeadline { Thread.sleep(forTimeInterval: 0.05) }
        try assertQuiet(families)
    }
}
