import Darwin
import Foundation
import SQLite3
import Testing
import TestFixtures
@testable import MacPrefCore

@Suite("后台项目与文件恢复")
struct BackgroundTests {
    @Test func unreadableOrUnwritableSwitchBackupPreventsReset() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let source = environment.home.appendingPathComponent("background-registrations.txt")
        let service = BackgroundService(environment)
        var resetCalled = false
        func reset() throws -> MaintenanceOutcome {
            resetCalled = true
            try service.resetRegistrations()
            return MaintenanceOutcome()
        }
        try Data("Malformed registration dump".utf8).write(to: source)
        #expect(throws: BackgroundReadFailure.unsupportedFormat) { try service.resetWithSwitchBackup(reset) }
        #expect(!resetCalled)

        let valid = Data("Records for UID \(environment.uid) : synthetic\nItems:\n".utf8)
        try valid.write(to: source)
        try FileSafety.makeDirectory(environment.userData)
        let backupRoot = environment.backupRoot(system: false)
        try FileManager.default.createSymbolicLink(at: backupRoot, withDestinationURL: fixture.root)
        #expect(throws: MaintenanceFailure.self) { try service.resetWithSwitchBackup(reset) }
        #expect(!resetCalled)
        #expect(try Data(contentsOf: source) == valid)
    }

    @Test func scanClassifiesAndDoesNotChangeFiles() throws {
        let f = try FixtureContainer()
        let absent = try f.agent()
        try f.agent("present.plist", program: "/usr/bin/true")
        try f.agent("relative.plist", program: "env")
        let before = try Data(contentsOf: absent)
        let report = BackgroundService(f.environment).scan()
        #expect(Set(report.items.map(\.state)) == Set([.missing, .present, .review]))
        #expect(try Data(contentsOf: absent) == before)
        #expect(!FileSafety.exists(f.environment.backupRoot(system: false)))
    }
    @Test func symlinkAndDirectoryCannotBeSelected() throws {
        let f = try FixtureContainer(); let path = try f.agent()
        let link = path.deletingLastPathComponent().appendingPathComponent("link.plist")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: path)
        let folder = f.environment.backgroundRoots[4].appendingPathComponent("helper.bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let items = BackgroundService(f.environment).scan().items
        let linkItem = try #require(items.first { $0.path == link.path })
        let bundleItem = try #require(items.first { $0.path == folder.path })
        #expect(linkItem.state == .review && !linkItem.manageable)
        #expect(bundleItem.state == .present && !bundleItem.manageable)
    }
    @Test func lockedLaunchFileCanStillBeRead() throws {
        let f = try FixtureContainer()
        let path = try f.agent("locked.plist", program: "/usr/bin/true")
        #expect(chflags(path.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(path.path, 0) }

        let item = try #require(BackgroundService(f.environment).scan().items.first { $0.path == path.path })
        #expect(item.state == .present)
        #expect(item.label == "locked" && item.program == "/usr/bin/true")
        #expect(!item.manageable && !item.explanation.isEmpty)
    }
    @Test func permissionDeniedIsReportedOnTheAffectedFile() throws {
        guard geteuid() != 0 else { return }
        let f = try FixtureContainer()
        let path = try f.agent("unreadable.plist", program: "/usr/bin/true")
        #expect(chmod(path.path, 0) == 0)
        defer { _ = chmod(path.path, 0o600) }

        let report = BackgroundService(f.environment).scan()
        let item = try #require(report.items.first { $0.path == path.path })
        #expect(item.state == .inaccessible && !item.manageable)
        #expect(report.warnings.isEmpty)
    }
    @Test func changedBatchAbortsBeforeAnyMove() throws {
        let f = try FixtureContainer(); let a = try f.agent("a.plist"), b = try f.agent("b.plist")
        let service = BackgroundService(f.environment); let items = service.scan().items
        try Data("changed".utf8).write(to: b)
        #expect(throws: (any Error).self) { _ = try service.quarantine(items, system: false) }
        #expect(FileSafety.exists(a) && FileSafety.exists(b))
    }
    @Test func quarantineAndRestorePreserveFile() throws {
        let f = try FixtureContainer(); let path = try f.agent("中文 ' ; $().plist")
        let stamp = try FileSafety.identity(path); let mode = try FileSafety.info(path).st_mode
        let service = BackgroundService(f.environment), store = BackupStore(f.environment)
        let report = try service.quarantine(service.scan().items, system: false)
        #expect(!FileSafety.exists(path)); #expect(report.warnings.isEmpty)
        let id = try #require(report.recordID)
        let quarantined = try store.load(id, system: false)
        #expect(!store.canTrashPersonalBackup(quarantined))
        #expect(throws: MaintenanceFailure.self) { try store.trashPersonalBackup(id) }

        _ = try service.restore(id, system: false)
        #expect(try FileSafety.identity(path) == stamp)
        #expect(try FileSafety.info(path).st_mode == mode)

        let restored = try store.load(id, system: false)
        #expect(store.canTrashPersonalBackup(restored))
        try store.trashPersonalBackup(id)
        #expect(store.records().records.isEmpty)
        #expect(FileSafety.exists(f.environment.home.appendingPathComponent(".Trash/\(id)/manifest.json")))
        #expect(try FileSafety.identity(path) == stamp)
    }
    @Test func restorePreflightsEveryConflict() throws {
        let f = try FixtureContainer(); let a = try f.agent("a.plist"), b = try f.agent("b.plist")
        let service = BackgroundService(f.environment); let result = try service.quarantine(service.scan().items, system: false)
        try Data("reinstalled".utf8).write(to: b)
        #expect(throws: (any Error).self) { _ = try service.restore(try #require(result.recordID), system: false) }
        #expect(!FileSafety.exists(a)); #expect(try String(contentsOf: b, encoding: .utf8) == "reinstalled")
    }
    @Test func corruptedPayloadIsNotRestored() throws {
        let f = try FixtureContainer(); let path = try f.agent(); let service = BackgroundService(f.environment)
        let result = try service.quarantine(service.scan().items, system: false)
        let store = BackupStore(f.environment); let record = try store.load(try #require(result.recordID), system: false)
        try Data("tampered".utf8).write(to: store.payload(record.files[0], record: record))
        #expect(throws: (any Error).self) { _ = try service.restore(record.id, system: false) }
        #expect(!FileSafety.exists(path))
    }
    @Test func interruptedMoveRemainsRecoverable() throws {
        let f = try FixtureContainer(); let path = try f.agent(); let store = BackupStore(f.environment)
        var record = BackupRecord(kind: .background, system: false, owner: f.environment.uid, reason: "quarantine")
        record.files = [SavedFile(original: path.path, payload: "file-0", identity: try FileSafety.identity(path))]
        _ = try store.create(record)
        try FileSafety.moveExclusive(path, to: store.payload(record.files[0], record: record))
        #expect(store.remaining(try store.load(record.id, system: false)) == 1)
        _ = try BackgroundService(f.environment).restore(record.id, system: false)
        #expect(FileSafety.exists(path))
    }
    @Test func systemScopeUsesSeparateRecords() throws {
        let f = try FixtureContainer(); let path = try f.agent(system: true)
        let service = BackgroundService(f.environment)
        let report = try service.quarantine(service.scan().items, system: true)
        let record = try BackupStore(f.environment).load(try #require(report.recordID), system: true)
        #expect(record.system)
        _ = try service.restore(record.id, system: true)
        #expect(FileSafety.exists(path))
        let store = BackupStore(f.environment)
        #expect(!store.canTrashPersonalBackup(try store.load(record.id, system: true)))
    }
    @Test func duplicateAndOutOfScopeRequestsFail() throws {
        let f = try FixtureContainer(); _ = try f.agent(); let service = BackgroundService(f.environment)
        let item = try #require(service.scan().items.first)
        #expect(throws: (any Error).self) { _ = try service.quarantine([item, item], system: false) }
        #expect(throws: (any Error).self) { _ = try f.environment.backgroundScope(f.root.appendingPathComponent("outside").path) }
        #expect(throws: (any Error).self) { _ = try f.environment.backgroundScope(f.environment.backgroundRoots[0].path + "/../outside") }
    }
    @Test func registrationParserKeepsPathsWithSpaces() {
        let records = BackgroundService.parseRegistrations("\n #1:\n Name: App One\n URL: /Applications/App One.app\n Disposition: [enabled]\n #1:\n Name: App Two\n Executable Path: /a path/helper\n")
        #expect(records.count == 2)
        #expect(records.first?.path == "/Applications/App One.app")
        #expect(Set(records.map(\.id)).count == 2)
    }
}

@Suite("输入法学习数据")
struct InputTests {
    @Test func wordsDecodeFilterAndPaginate() throws {
        let f = try FixtureContainer(); let path = try f.lexicon(count: 430)
        let db = try LexiconDatabase(path)
        #expect(try db.count() == 430)
        let first = try db.browse(query: "", offset: 0)
        #expect(first.entries.count == 200 && first.total == 430)
        #expect(try db.browse(query: "", offset: 400).entries.count == 30)
        #expect(try db.browse(query: "ni hao", offset: 0).total > 0)
        #expect(try db.browse(query: "山川", offset: 0).entries.first?.text == "山川")
        #expect(throws: (any Error).self) { _ = try db.browse(query: "", offset: -1) }
    }
    @Test func combinedLexiconsPageAcrossSourcesAndKeepDistinctWordIDs() throws {
        let f = try FixtureContainer()
        try f.lexicon(.simplifiedWords, count: 203)
        try f.lexicon(.strokeWords, count: 8)
        let service = InputMethodService(f.environment)
        let sources: [StoreID] = [.strokeWords, .simplifiedWords]

        let first = try service.browse(sources, query: "", offset: 0)
        #expect(first.total == 211)
        #expect(first.entries.count == WordResults.pageSize)
        #expect(first.entries.allSatisfy { $0.id.store == .simplifiedWords })

        let second = try service.browse(sources, query: "", offset: WordResults.pageSize)
        #expect(second.total == first.total)
        #expect(second.entries.map(\.id.store) == Array(repeating: .simplifiedWords, count: 3) + Array(repeating: .strokeWords, count: 8))
        #expect(Set((first.entries + second.entries).map(\.id)).count == first.total)

        let filtered = try service.browse(sources + [.traditionalWords], query: "山川", offset: 0)
        #expect(!filtered.entries.isEmpty)
        #expect(filtered.entries.allSatisfy { $0.text.contains("山川") })
        #expect(Set(filtered.entries.compactMap(\.id.store)) == Set(sources))
        #expect(filtered.unreadableStores == [.traditionalWords])
        #expect(throws: (any Error).self) { _ = try service.browse([.traditionalWords], query: "", offset: 0) }
    }
    @Test func backupIncludesCommittedWALData() throws {
        let f = try FixtureContainer(); let path = try f.lexicon(count: 1)
        var connection: OpaquePointer?
        #expect(sqlite3_open(path.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        #expect(sqlite3_exec(connection, "PRAGMA journal_mode=WAL; INSERT INTO Words VALUES (999, 1, 'test', 'WAL word')", nil, nil, nil) == SQLITE_OK)
        let result = try InputMethodService(f.environment).backup([.simplifiedWords])
        let store = BackupStore(f.environment); let record = try store.load(try #require(result.recordID), system: false)
        let snapshot = try #require(record.snapshots.first)
        let url = try store.directory(record.id, system: false).appendingPathComponent(snapshot.payload).appendingPathComponent(snapshot.files[0].relative)
        #expect(try LexiconDatabase(url).count() == 2)
        try store.verify(record)
    }
    @Test func unknownSchemaAndModelAreBlocked() throws {
        let f = try FixtureContainer(); let path = try f.lexicon()
        var db: OpaquePointer?; sqlite3_open(path.path, &db)
        sqlite3_exec(db, "DROP TABLE Words; CREATE TABLE Unknown (id INTEGER)", nil, nil, nil); sqlite3_close(db)
        let model = try f.model()
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "unknown"], format: .binary, options: 0).write(to: model.appendingPathComponent("Info.plist"))
        let service = InputMethodService(f.environment)
        #expect(service.status().first { $0.id == .simplifiedWords }?.state == .unsupported)
        #expect(service.status().first { $0.id == .simplifiedModel }?.state == .unsupported)
        #expect(throws: (any Error).self) { _ = try service.clear([.simplifiedWords, .simplifiedModel]) }
        #expect(FileSafety.exists(path) && FileSafety.exists(model))
    }
    @Test func deniedFilesDoNotBecomeMissing() throws {
        let f = try FixtureContainer(); let path = try f.lexicon()
        chmod(path.path, 0); defer { chmod(path.path, 0o600) }
        #expect(InputMethodService(f.environment).status().first { $0.id == .simplifiedWords }?.state == .denied)
        #expect(throws: (any Error).self) { _ = try InputMethodService(f.environment).clear([.simplifiedWords]) }
    }
    @Test func sidecarLinkIsRejected() throws {
        let f = try FixtureContainer(); let path = try f.lexicon()
        let outside = f.root.appendingPathComponent("outside"); try Data("keep".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: URL(fileURLWithPath: path.path + "-wal"), withDestinationURL: outside)
        #expect(throws: (any Error).self) { _ = try InputMethodService(f.environment).clear([.simplifiedWords]) }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "keep")
    }
    @Test func clearRestoreAndPreRestoreBackupRoundTrip() throws {
        let f = try FixtureContainer(); let path = try f.lexicon(count: 12); let model = try f.model()
        let other = try f.lexicon(.traditionalWords, count: 6)
        let otherBefore = try FileSafety.digest(other)
        let original = try Data(contentsOf: model.appendingPathComponent("dynamic.dat"))
        let service = InputMethodService(f.environment)
        let clear = try service.clear([.simplifiedWords, .simplifiedModel])
        #expect(!FileSafety.exists(path) && !FileSafety.exists(model))
        _ = try f.lexicon(count: 4); _ = try f.model()
        let outcome = try service.restore(try #require(clear.recordID))
        #expect(try LexiconDatabase(path).count() == 12)
        #expect(try Data(contentsOf: model.appendingPathComponent("dynamic.dat")) == original)
        #expect(try FileSafety.digest(other) == otherBefore)
        let store = BackupStore(f.environment)
        let preRestore = try store.load(try #require(outcome.recordID), system: false)
        #expect(preRestore.reason == "beforeRestore")
        let restoredSource = try store.load(try #require(clear.recordID), system: false)
        #expect(restoredSource.phase == .complete && store.canTrashPersonalBackup(restoredSource))
        try store.verify(restoredSource)
        let words = try #require(preRestore.snapshots.first { $0.id == StoreID.simplifiedWords.rawValue })
        let snapshot = try store.directory(preRestore.id, system: false).appendingPathComponent(words.payload + "/lexicon.sqlite")
        #expect(try LexiconDatabase(snapshot).count() == 4)
    }
    @Test func missingStoreCanBeSkippedButNothingIsNotSuccess() throws {
        let f = try FixtureContainer(); _ = try f.lexicon()
        let service = InputMethodService(f.environment)
        let report = try service.clear([.simplifiedWords, .simplifiedModel])
        #expect(report.recordID != nil)
        #expect(throws: (any Error).self) { _ = try service.backup([.traditionalWords]) }
    }
    @Test func corruptedInputBackupDoesNotChangeLiveData() throws {
        let f = try FixtureContainer(); let path = try f.lexicon()
        let service = InputMethodService(f.environment), store = BackupStore(f.environment)
        let result = try service.backup([.simplifiedWords])
        let record = try store.load(try #require(result.recordID), system: false)
        let original = try Data(contentsOf: path)
        let payload = try store.directory(record.id, system: false).appendingPathComponent(record.snapshots[0].payload).appendingPathComponent("lexicon.sqlite")
        try Data("tampered".utf8).write(to: payload)
        #expect(throws: (any Error).self) { _ = try service.restore(record.id) }
        #expect(try Data(contentsOf: path) == original)
    }
    @Test func interruptedInputJournalCanRestoreOriginals() throws {
        let f = try FixtureContainer(); let path = try f.lexicon()
        let store = BackupStore(f.environment)
        var record = BackupRecord(kind: .inputMethod, system: false, owner: f.environment.uid, reason: "beforeClear")
        record.journal = [SavedFile(original: path.path, payload: "rollback-0", identity: try FileSafety.identity(path))]
        _ = try store.create(record)
        let rollback = path.deletingLastPathComponent().appendingPathComponent(".macpref-original-\(record.id)-0")
        try FileSafety.moveExclusive(path, to: rollback)
        #expect(!store.canTrashPersonalBackup(record))
        #expect(throws: MaintenanceFailure.self) { try store.trashPersonalBackup(record.id) }
        #expect(FileSafety.exists(rollback))
        _ = try InputMethodService(f.environment).recoverInterrupted(record.id)
        #expect(try LexiconDatabase(path).count() == 12)
        let recovered = try store.load(record.id, system: false)
        #expect(recovered.phase == .rolledBack && store.canTrashPersonalBackup(recovered))
    }
    @Test func trashMovesOnlyTheSelectedBackupAndLeavesLiveDataAlone() throws {
        let f = try FixtureContainer()
        let path = try f.lexicon()
        let liveBefore = try FileSafety.digest(path)
        let service = InputMethodService(f.environment), store = BackupStore(f.environment)
        let selected = try #require(try service.backup([.simplifiedWords]).recordID)
        let other = try #require(try service.backup([.simplifiedWords]).recordID)
        let directory = try store.directory(selected, system: false)
        let before = try FileSafety.objectIdentity(directory).digest

        try store.trashPersonalBackup(selected)

        #expect(store.records().records.map(\.id) == [other])
        #expect(try FileSafety.digest(path) == liveBefore)
        let trashed = f.environment.home.appendingPathComponent(".Trash/" + selected)
        #expect(try FileSafety.objectIdentity(trashed).digest == before)
        try FileSafety.moveExclusive(trashed, to: directory)
        try store.verify(store.load(selected, system: false))
    }
    @Test func preferenceWritesAreScopedToFixture() throws {
        let f = try FixtureContainer(); let service = InputMethodService(f.environment)
        _ = try service.setPreference("showAssociatedWords", value: false)
        #expect(!service.preferences().association)
        #expect(service.preferences().associationExplicit)
        #expect(throws: (any Error).self) { _ = try service.setPreference("unknown", value: true) }
    }
}

@Suite("权限边界与高级维护")
struct SafetyTests {
    @Test func fixtureRequiresMarkerAndCannotPointAtHome() throws {
        let f = try FixtureContainer()
        #expect(throws: (any Error).self) { _ = try MaintenanceEnvironment(home: f.root, library: f.root.appendingPathComponent("Library"), fixture: true) }
        #expect(throws: (any Error).self) { _ = try MaintenanceEnvironment(home: FileManager.default.homeDirectoryForCurrentUser, fixture: true) }
    }
    @Test func manifestTraversalAndUnsupportedVersionAreRejected() throws {
        let f = try FixtureContainer(); let store = BackupStore(f.environment)
        var record = BackupRecord(kind: .inputMethod, system: false, owner: f.environment.uid, reason: "manual")
        record.snapshots = [DataSnapshot(id: StoreID.simplifiedWords.rawValue, payload: "../escape", files: [SnapshotFile(relative: "lexicon.sqlite", digest: "", bytes: 0)])]
        _ = try store.create(record)
        #expect(throws: (any Error).self) { _ = try store.load(record.id, system: false) }
        #expect(throws: (any Error).self) { _ = try store.directory("../../escape", system: false) }
    }
    @Test func operationLeaseRejectsOverlap() throws {
        let f = try FixtureContainer(); let lease = try OperationLease(environment: f.environment)
        #expect(throws: (any Error).self) { _ = try OperationLease(environment: f.environment) }
        withExtendedLifetime(lease) { }
    }
    @Test func cacheRebuildLeavesUnrelatedFilesAndLockIsReversible() throws {
        let f = try FixtureContainer(); try f.seedPreview()
        let unrelated = f.environment.home.appendingPathComponent("Library/Caches/unrelated-file")
        try Data("keep".utf8).write(to: unrelated)
        let service = AdvancedService(f.environment)
        #expect(try service.status().locked.isEmpty)
        _ = try service.setLocked(true)
        #expect(try !service.status().locked.isEmpty)
        _ = try service.setLocked(false)
        #expect(try service.status().locked.isEmpty)
        _ = try service.refreshIcons(rebuild: true)
        #expect(FileSafety.exists(unrelated))
        #expect(try service.status().cachePaths.isEmpty)
    }
    @Test func exactMoveDoesNotOverwriteRacingTarget() throws {
        let f = try FixtureContainer(); let a = f.root.appendingPathComponent("a"), b = f.root.appendingPathComponent("b")
        try Data("a".utf8).write(to: a); try Data("b".utf8).write(to: b)
        #expect(throws: (any Error).self) { try FileSafety.moveExclusive(a, to: b) }
        #expect(try String(contentsOf: b, encoding: .utf8) == "b")
        #expect(FileSafety.exists(a))
    }

    @Test func linkedApplicationDataDirectoryIsRejected() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let directory = environment.userData
        let destination = fixture.root.appendingPathComponent("other-data")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: destination)
        #expect(throws: MaintenanceFailure.self) { try FeatureStore(environment).load() }
        #expect(BackupStore(environment).records().unreadable == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test func writableSystemDataDirectoryIsRejected() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        try FileManager.default.createDirectory(at: environment.systemData, withIntermediateDirectories: true)
        try #require(chmod(environment.systemData.path, 0o777) == 0)
        #expect(throws: MaintenanceFailure.self) { try OperationLease(environment: environment, system: true) }
        #expect(BackupStore(environment).records().unreadable == 1)
    }
}
