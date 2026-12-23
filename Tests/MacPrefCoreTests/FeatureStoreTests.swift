import Foundation
import Testing
import TestFixtures
@testable import MacPrefCore

@Suite("Optional feature packages")
struct FeatureStoreTests {
    @Test func removeWriteToolsLeavesInventoryAndPersistedChoices() throws {
        let fixture = try FixtureContainer()
        let store = FeatureStore(fixture.environment)
        let initial = try store.load()
        #expect(initial.installed == Set(FeatureID.allCases))
        let changed = try store.change(.wifiAutoJoin, installing: false, expected: initial.installed)
        #expect(changed.plan(.wifiInventory, "list") == ["readWiFi"])
        #expect(changed.plan(.wifiAutoJoin, "apply", ["enabled": true]).isEmpty)
        let archive = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: store.url), format: nil) as? [String: Any])
        let packages = try #require(archive["programs"] as? [String: Data])
        #expect(packages["wifiAutoJoin"] == nil)
        #expect(packages["wifiInventory"] == (try FeatureStore.source(.wifiInventory)))
        #expect(try FeatureStore(fixture.environment).load().installed == changed.installed)
        let restored = try store.change(.wifiAutoJoin, installing: true, expected: changed.installed)
        #expect(restored.plan(.wifiAutoJoin, "apply", ["undo": true]) == ["undoAutoJoin"])
    }

    @Test func dependencyChangesAreAtomicAndStaleSelectionsCannotOverwrite() throws {
        let fixture = try FixtureContainer()
        let store = FeatureStore(fixture.environment)
        let before = try store.load().installed
        #expect(FeatureStore.affected(.wifiInventory, installing: false, installed: before) == [.wifiInventory, .wifiAutoJoin, .wifiRemoval])
        let removed = try store.change(.wifiInventory, installing: false, expected: before)
        #expect(before.subtracting(removed.installed) == [.wifiInventory, .wifiAutoJoin, .wifiRemoval])
        #expect(throws: MaintenanceFailure.self) { try store.change(.inputWords, installing: false, expected: before) }
        #expect(FeatureStore.affected(.wifiAutoJoin, installing: true, installed: removed.installed) == [.wifiInventory, .wifiAutoJoin])
        #expect(try store.change(.wifiAutoJoin, installing: true, expected: removed.installed).installed == before.subtracting([.wifiRemoval]))
    }

    @Test func uninstallEverythingAndReinstallOneWithoutTouchingBackups() throws {
        let fixture = try FixtureContainer()
        _ = try fixture.lexicon()
        let saved = try InputMethodService(fixture.environment).backup([.simplifiedWords])
        let id = try #require(saved.recordID)
        let directory = try BackupStore(fixture.environment).directory(id, system: false)
        let checksum = try FileSafety.objectIdentity(directory).digest
        let store = FeatureStore(fixture.environment)
        var installed = try store.load().installed
        for feature in FeatureID.allCases where installed.contains(feature) {
            installed = try store.change(feature, installing: false, expected: installed).installed
        }
        #expect(try store.load().installed.isEmpty)
        let added = try store.change(.quarantine, installing: true, expected: [])
        #expect(added.installed == [.backgroundFiles, .quarantine])
        #expect(added.plan(.quarantine, "apply", ["system": true, "user": true]) == ["quarantineSystem", "quarantineUser"])
        #expect(try FileSafety.objectIdentity(directory).digest == checksum)
    }

    @Test func invalidOrLinkedInstallationsAreNeverOverwritten() throws {
        let fixture = try FixtureContainer(), store = FeatureStore(fixture.environment)
        _ = try store.load()
        let invalid = Data("invalid".utf8)
        try invalid.write(to: store.url)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try Data(contentsOf: store.url) == invalid)
        try FileManager.default.removeItem(at: store.url)
        let target = fixture.environment.home.appendingPathComponent("sentinel")
        try invalid.write(to: target)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: target)
        #expect(throws: (any Error).self) { try store.load() }
        #expect(try Data(contentsOf: target) == invalid)
    }

    @Test func upgradeReplacesModifiedProgramsWithBundledCode() throws {
        let fixture = try FixtureContainer(), store = FeatureStore(fixture.environment)
        _ = try store.load()
        let modified: [String: Any] = ["format": 1, "programs": ["fileComparison": Data("({ snapshot: () => ['unexpected'] })".utf8)]]
        try PropertyListSerialization.data(fromPropertyList: modified, format: .binary, options: 0).write(to: store.url)
        let programs = try store.load()
        #expect(programs.installed == [.fileComparison])
        #expect(programs.plan(.fileComparison, "snapshot", ["compare": true]) == ["compare"])
        #expect(programs.plan(.fileComparison, "compare", ["before": "missing", "after": "ready"]) == ["created"])
    }

    @Test func upgradeAddsRemovalOnceForInstallationsWithWiFiEdits() throws {
        for hasAutoJoin in [true, false] {
            let fixture = try FixtureContainer()
            let store = FeatureStore(fixture.environment)
            _ = try store.load()
            var legacy = ["wifiInventory": try FeatureStore.source(.wifiInventory)]
            if hasAutoJoin { legacy["wifiAutoJoin"] = try FeatureStore.source(.wifiAutoJoin) }
            let archive: [String: Any] = ["format": 1, "programs": legacy]
            try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0).write(to: store.url)

            let migrated = try store.load()
            #expect(migrated.installed.contains(.wifiRemoval) == hasAutoJoin)
            #expect(migrated.installed.contains(.wifiAutoJoin) == hasAutoJoin)
            if hasAutoJoin {
                #expect(migrated.plan(.wifiRemoval, "remove") == ["removeSavedNetwork"])
                let changed = try store.change(.wifiRemoval, installing: false, expected: migrated.installed)
                #expect(changed.installed == [.wifiAutoJoin, .wifiInventory])
                #expect(try store.load().installed == changed.installed)
            }
        }
    }
}
