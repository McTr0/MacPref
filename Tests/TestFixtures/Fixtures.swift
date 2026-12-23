import Darwin
import Foundation
import SQLite3
import MacPrefCore

public final class FixtureContainer {
    public let root: URL
    public let environment: MaintenanceEnvironment
    public var keep = false
    public init() throws {
        root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("macpref-fixture-" + UUID().uuidString.lowercased())
        let home = root.appendingPathComponent("Home"), library = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("synthetic data only".utf8).write(to: home.appendingPathComponent(".macpref-fixture"))
        environment = try MaintenanceEnvironment(home: home, library: library, fixture: true)
        for directory in environment.backgroundRoots + [home.appendingPathComponent("Library/Dictionaries"), home.appendingPathComponent("Library/Caches"), home.appendingPathComponent("RuntimeCaches")] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }
    deinit {
        if !keep {
            let file = environment.home.appendingPathComponent("Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist")
            _ = chflags(file.path, 0)
            try? FileManager.default.removeItem(at: root)
        }
    }
    @discardableResult public func agent(_ name: String = "local.example.old.plist", program: String = "/Applications/Removed Example.app/Contents/MacOS/Example", system: Bool = false) throws -> URL {
        let path = (system ? environment.backgroundRoots[2] : environment.backgroundRoots[0]).appendingPathComponent(name)
        let plist: [String: Any] = ["Label": path.deletingPathExtension().lastPathComponent, "ProgramArguments": [program], "RunAtLoad": true]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: path)
        _ = chmod(path.path, 0o640)
        return path
    }
    @discardableResult public func lexicon(_ id: StoreID = .simplifiedWords, count: Int = 12) throws -> URL {
        let path = environment.home.appendingPathComponent(id.relativePath)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(path.path, &db) == SQLITE_OK else { throw MaintenanceFailure("fixture sqlite open failed") }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS Words (Identifier INTEGER PRIMARY KEY, Seed INTEGER, Reading BLOB, Surface BLOB)", nil, nil, nil) == SQLITE_OK else { throw MaintenanceFailure("fixture schema failed") }
        let samples = [("山川", "shan chuan"), ("你好", "ni hao"), ("清晨", "qing chen"), ("远山", "yuan shan"), ("晴空", "qing kong"), ("明月", "ming yue")]
        for i in 0..<count {
            let pair = samples[i % samples.count]
            let text = pair.0 + (i < samples.count ? "" : "\(i)")
            let reading = pair.1.data(using: .utf16LittleEndian)!.map { String(format: "%02x", $0) }.joined()
            let surface = text.data(using: .utf16LittleEndian)!.map { String(format: "%02x", $0) }.joined()
            let sql = "INSERT OR REPLACE INTO Words VALUES (\(i + 1), 1, X'\(reading)', X'\(surface)')"
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw MaintenanceFailure("fixture insert failed") }
        }
        return path
    }
    @discardableResult public func model(_ id: StoreID = .simplifiedModel) throws -> URL {
        let path = environment.home.appendingPathComponent(id.relativePath)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.apple.LanguageModeling.zh", "CFBundleName": "synthetic-model", "Locale": "zh"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: path.appendingPathComponent("Info.plist"))
        try Data("synthetic learning data, no real words".utf8).write(to: path.appendingPathComponent("dynamic.dat"))
        return path
    }
    public func seedPreview() throws {
        try wifiNetworks()
        try agent("local.example.removed.plist")
        try agent("local.example.running.plist", program: "/usr/bin/true")
        try agent("local.example.这个项目有一个非常长的中文名称用于检查列表和详情的文字处理.plist", program: "/Applications/A Very Long Application Name For Layout Verification.app/Contents/MacOS/Helper")
        try agent("local.example.system.plist", system: true)
        let helper = environment.backgroundRoots[4].appendingPathComponent("local.example.helper.bundle")
        try FileManager.default.createDirectory(at: helper, withIntermediateDirectories: true)
        try lexicon(count: 430); try lexicon(.traditionalWords, count: 9); try lexicon(.strokeWords, count: 2)
        try model(); try model(.traditionalModel)
        _ = try InputMethodService(environment).backup([.simplifiedWords, .simplifiedModel])
        let item = BackgroundService(environment).scan().items.first { $0.path.hasSuffix("local.example.removed.plist") }!
        _ = try BackgroundService(environment).quarantine([item], system: false)
        let pref = environment.home.appendingPathComponent("Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist")
        try FileManager.default.createDirectory(at: pref.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["LSHandlers": []], format: .binary, options: 0).write(to: pref)
        let cache = environment.home.appendingPathComponent("Library/Caches/com.apple.iconservices.store")
        try Data("synthetic cache".utf8).write(to: cache)
        let registered = """
        Records for UID \(environment.uid) : synthetic
        Items:
        #1:
        UUID: example-app
        Name: Atlas Sync
        Developer Name: Example Software
        Type: app (0x2)
        Disposition: [disabled, allowed] (0x2)
        Identifier: 2.local.example.sync
        URL: /Applications/Atlas Sync.app
        Last Use: 2026-10-22 09:00:00-04:00
        #2:
        UUID: example-agent
        Name: Atlas Sync Helper
        Type: legacy agent (0x10008)
        Disposition: [enabled, allowed, notified] (0xb)
        Identifier: 8.local.example.running
        URL: \(environment.backgroundRoots[0].appendingPathComponent("local.example.running.plist").path)
        Parent Identifier: 2.local.example.sync
        Last Use: 2026-10-21 09:00:00-04:00
        #3:
        UUID: example-old-app
        Name: Former Application With a Long Display Name for Layout Verification
        Type: app (0x2)
        Disposition: [disabled, allowed] (0x2)
        Identifier: 2.local.example.former
        URL: /Applications/Former Application.app
        #4:
        UUID: example-old-background
        Name: Former Application - background tasks
        Type: background tasks (0x2000)
        Disposition: [enabled, disallowed, notified] (0x9)
        Identifier: 8192.local.example.former
        Parent Identifier: 2.local.example.former
        Last Use: 2026-08-10 17:00:00-04:00
        """
        try Data(registered.utf8).write(to: environment.home.appendingPathComponent("background-registrations.txt"))
    }
    public func wifiNetworks() throws {
        let samples: [SavedWiFiNetwork] = [
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Home Studio".utf8), name: "Home Studio", security: 4, autoJoin: true, isCurrent: true),
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Travel Hotspot".utf8), name: "Travel Hotspot", security: 11, autoJoin: false),
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Cafe Guest".utf8), name: "Cafe Guest", security: 0, autoJoin: false),
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Office Managed".utf8), name: "Office Managed", security: 9, autoJoin: true, managed: true),
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Legacy Network".utf8), name: "Legacy Network", security: Int.max, autoJoin: nil, supportsAutoJoin: false),
            SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Long Name".utf8), name: "A saved hotspot with a very long display name for checking narrow windows and text wrapping", security: 4, autoJoin: true)
        ]
        let value = WiFiSnapshot(networks: samples, interfaces: [WiFiInterfaceStatus(name: "en0", powerOn: true)])
        try JSONEncoder().encode(value).write(to: environment.home.appendingPathComponent("wifi-networks.json"))
    }
}
