import AppKit
import Foundation
@testable import MacPrefCore
import SwiftUI
import TestFixtures
import Testing
@testable import MacPrefApp

@MainActor
@Suite("Module navigation and actions")
struct ModuleNavigationTests {
    @Test func permissionIsRememberedOnlyAfterRespondingToItsAlert() throws {
        let suite = "local.macpref.tests.permission-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: "permissionIntro.backgroundAccessibility")
        defaults.set(true, forKey: "permissionAcknowledged.backgroundAccessibility")
        let intro = PermissionIntro.backgroundAccessibility
        #expect(intro.issue.permission == intro)
        #expect(!intro.acknowledged(in: defaults))
        intro.acknowledge(in: defaults)
        #expect(intro.acknowledged(in: defaults))
        #expect(!intro.acknowledged(in: defaults, signature: "another-build"))
        intro.acknowledge(in: defaults, signature: "another-build")
        #expect(intro.acknowledged(in: defaults, signature: "another-build"))
        #expect(!intro.acknowledged(in: defaults))
        #expect(!PermissionIntro.learningData.acknowledged(in: defaults))
        PermissionIntro.learningData.acknowledge(in: defaults)
        #expect(PermissionIntro.learningData.acknowledged(in: defaults))
    }

    @Test func firstBackgroundVisitOpensAuthorizationSheetAndResumesAfterGrant() async throws {
        let fixture = try FixtureContainer()
        let suite = "local.macpref.tests.accessibility-auto-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var trusted = false
        var requests = 0
        let access = BackgroundAccessibility(isTrusted: { trusted }, request: { requests += 1 }, defaults: defaults)
        let model = AppState(previewEnvironment: fixture.environment, previewAccessibility: access)

        #expect(model.pendingPermission == .backgroundAccessibility)
        model.offerPermission(.backgroundAccessibility)
        #expect(model.backgroundAuthorizationTarget == .readSwitches)
        #expect(model.pendingPermission == nil)
        model.requestAccessibility()
        #expect(requests == 1)

        model.finishBackgroundAuthorization(cancelled: true)
        #expect(model.backgroundAuthorizationTarget == nil)
        #expect(model.pendingPermission == nil)

        defaults.removePersistentDomain(forName: suite)
        #expect(model.pendingPermission == .backgroundAccessibility)
        model.offerPermission(.backgroundAccessibility)
        #expect(model.backgroundAuthorizationTarget == .readSwitches)
        trusted = true
        model.finishBackgroundAuthorization()
        for _ in 0..<100 where model.backgroundSwitchObservations == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.backgroundAuthorizationTarget == nil && model.backgroundSwitchObservations != nil)
        #expect(model.backgroundSwitchAccessGranted)
    }

    @Test func manualSwitchReadRetriesAfterDeferralAndResumesOnceGranted() async throws {
        let fixture = try FixtureContainer()
        let suite = "local.macpref.tests.accessibility-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var trusted = false
        var requests = 0
        let access = BackgroundAccessibility(isTrusted: { trusted }, request: { requests += 1 }, defaults: defaults)
        let model = AppState(previewEnvironment: fixture.environment, previewAccessibility: access)
        PermissionIntro.backgroundAccessibility.acknowledge(in: defaults)

        model.requestBackgroundSwitches()
        #expect(model.backgroundAuthorizationTarget == .readSwitches)
        model.requestAccessibility()
        model.finishBackgroundAuthorization()
        #expect(requests == 1 && model.backgroundAuthorizationTarget == .readSwitches)
        model.finishBackgroundAuthorization(cancelled: true)
        #expect(model.backgroundAuthorizationTarget == nil && model.backgroundSwitchObservations == nil)

        model.requestBackgroundSwitches()
        model.requestAccessibility()
        #expect(requests == 2)
        trusted = true
        model.finishBackgroundAuthorization()
        for _ in 0..<100 where model.backgroundSwitchObservations == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.backgroundAuthorizationTarget == nil && model.backgroundSwitchObservations != nil)
        #expect(model.backgroundSwitchAccessGranted && requests == 2)

        trusted = false
        model.openBackgroundSwitchAuthorization(.settings)
        #expect(model.backgroundAuthorizationTarget == .settings && model.backgroundSwitchObservations == nil)
        trusted = true
        model.finishBackgroundAuthorization()
        #expect(model.backgroundAuthorizationTarget == nil && model.backgroundSwitchObservations == nil)
    }

    @Test func firstWordPageWaitsForTheInputInventory() async throws {
        let fixture = try FixtureContainer()
        try fixture.lexicon(count: 9)
        try fixture.lexicon(.traditionalWords, count: 3)
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.input, route: .words)
        async let openingHome: Void = model.loadInput()
        await model.prepareWords()
        await openingHome
        #expect(model.visibleWordResults?.entries.count == 12)
        #expect(model.visibleWordResults?.offset == 0)
        model.wordStore = .traditionalWords
        await model.prepareWords()
        #expect(model.visibleWordResults?.total == 3)
        #expect(model.visibleWordResults?.entries.allSatisfy { $0.id.store == .traditionalWords } == true)
    }

    @Test func inputSelectionUsesEnabledSourcesWithoutChangingTheCleanupScope() throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.input)
        let scope = model.selectedStores
        let other = try #require(model.keyboardSources.first { $0.id != model.keyboardID })
        model.selectKeyboard(other.id)
        model.updateKeyboard()
        #expect(model.keyboardID == other.id)
        #expect(model.selectedStores == scope)
        model.selectKeyboard("not-an-enabled-source")
        #expect(model.keyboardID == other.id)
    }

    @Test func missingWordFilterStaysSelectedAndComparisonClearingKeepsData() async throws {
        let fixture = try FixtureContainer()
        try fixture.lexicon(count: 7)
        try fixture.lexicon(.strokeWords, count: 2)
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.input, route: .words)
        await model.prepareWords()
        #expect(model.wordStores.map(\.id) == [.simplifiedWords, .strokeWords, .traditionalWords])
        #expect(model.clearableStores == [.simplifiedWords, .strokeWords])
        #expect(model.visibleWordResults?.total == 9)
        model.wordStore = .traditionalWords
        await model.reloadCurrentList()
        #expect(model.wordStore == .traditionalWords && !model.canBrowseSelectedWords)
        #expect(model.visibleWordResults == nil)
        #expect(model.filteredWordStores.first?.state == .missing)
        model.go(.input, route: .diagnostics)
        await model.snapshot(compare: false)
        await model.snapshot(compare: true)
        #expect(model.baselineDate != nil && model.comparison != nil)
        model.clearComparison()
        #expect(model.baseline == nil && model.comparison == nil && model.baselineDate == nil)
        #expect(try InputMethodService(fixture.environment).browse(.simplifiedWords, query: "", offset: 0).total == 7)
    }

    @Test func uninstallWiFiEditsKeepsReadOnlyPageAndBlocksSubmissions() async throws {
        let fixture = try FixtureContainer()
        try fixture.wifiNetworks()
        let model = AppState(previewEnvironment: fixture.environment)
        await model.loadWiFi()
        let before = try #require(model.wifiSnapshot)
        let candidate = before.networks.first { $0.canChangeAutoJoin }
        let editable = try #require(candidate)
        model.go(.wifi)
        model.changeModule(.wifiAutoJoin, installing: false, expected: model.modules.installed)
        #expect(model.area == .wifi)
        model.setWiFiAutoJoin([editable], enabled: editable.autoJoin != true)
        #expect(!model.busy && model.lastWiFiChanges.isEmpty)
        model.wifiQuery = "Travel"
        #expect(model.filteredWiFiNetworks.map(\.name) == ["Travel Hotspot"])
        #expect(try WiFiService(fixture.environment).snapshot().networks == before.networks)
        model.changeModule(.wifiInventory, installing: false, expected: model.modules.installed)
        #expect(model.area == .background && model.wifiSnapshot == nil)
        await model.loadWiFi()
        #expect(model.wifiSnapshot == nil)
        model.changeModule(.wifiAutoJoin, installing: true, expected: model.modules.installed)
        #expect(model.has(.wifiInventory) && model.available(.wifi))
        await model.loadWiFi()
        #expect(model.wifiSnapshot?.networks == before.networks)
    }

    @Test func activeOperationBlocksUninstallAndHiddenRoutesStayClosed() async throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.input, route: .words)
        model.execute(.restart("SCIM"))
        #expect(model.maintenanceArea == .input)
        model.changeModule(.inputWords, installing: false, expected: model.modules.installed)
        #expect(model.has(.inputWords))
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.busy && model.actionIssue == nil)
        model.changeModule(.inputWords, installing: false, expected: model.modules.installed)
        model.push(.words)
        #expect(model.route == nil && !model.allows(.words))
        #expect(model.available(.backups))
        #expect(Area(rawValue: "modules") == nil)
        #expect(Area(rawValue: "help") == nil)
        let reopened = AppState(previewEnvironment: fixture.environment)
        #expect(!reopened.has(.inputWords))
    }

    @Test func localReloadLeavesTheLastSuccessfulRegistrationReadIntact() async throws {
        let fixture = try FixtureContainer()
        try fixture.seedPreview()
        let model = AppState(previewEnvironment: fixture.environment)
        await model.reloadCurrentList()
        #expect(model.backgroundDate != nil && model.backgroundSnapshot == nil)
        await model.loadRegistrations()
        let capturedAt = try #require(model.backgroundSnapshot?.capturedAt)
        let identifiers = model.registrations.map(\.id)
        #expect(!identifiers.isEmpty)

        let source = fixture.environment.home.appendingPathComponent("background-registrations.txt")
        try Data("unexpected output".utf8).write(to: source)
        await model.reloadCurrentList()
        #expect(model.registrationFailure == nil)
        #expect(model.backgroundSnapshot?.capturedAt == capturedAt)
        await model.loadRegistrations()
        #expect(model.registrationFailure == .unsupportedFormat)
        #expect(model.backgroundSnapshot?.capturedAt == capturedAt)
        #expect(model.registrations.map(\.id) == identifiers)
        let item = try #require(model.filteredBackground.first)
        model.selectBackgroundApplication(item.id)
        #expect(model.route == nil && model.backgroundInspectorPresented && model.canReloadCurrentList)
        await model.reloadCurrentList()
        #expect(model.registrations.map(\.id) == identifiers)
    }

    @Test func backgroundRecordReadDistinguishesUnreadFailureAndEmptyResult() async throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        let source = fixture.environment.home.appendingPathComponent("background-registrations.txt")

        #expect(model.backgroundRecordReadStatus == L10n.tr("后台记录未读取"))
        #expect(model.canReadRegistrations && !model.showsBackgroundRecordColumns)
        try Data("unexpected output".utf8).write(to: source)
        await model.loadRegistrations()
        #expect(model.backgroundRecordReadStatus == BackgroundReadFailure.unsupportedFormat.localizedDescription)
        #expect(!model.showsBackgroundRecordColumns && model.canReadRegistrations)

        let empty = "Records for UID \(fixture.environment.uid) : synthetic\nItems:\n"
        try Data(empty.utf8).write(to: source)
        await model.loadRegistrations()
        #expect(model.backgroundRecordReadStatus == L10n.tr("没有可显示的后台记录"))
        #expect(model.showsBackgroundRecordColumns && !model.hasBackgroundRecordActions)
    }

    @Test func backgroundSwitchPermissionRemainsVisibleWithoutTheResetModule() throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.changeModule(.backgroundReset, installing: false, expected: model.modules.installed)
        #expect(!model.has(.backgroundReset) && model.has(.backgroundRecords))
        #expect(model.showsBackgroundSwitchPermission)

        model.changeModule(.backgroundRecords, installing: false, expected: model.modules.installed)
        #expect(!model.showsBackgroundSwitchPermission)
        model.records = [BackupRecord(kind: .backgroundSwitches, system: false, owner: fixture.environment.uid,
                                      reason: "beforeBackgroundReset")]
        #expect(model.showsBackgroundSwitchPermission)
    }

    @Test func backgroundSwitchChangesOnlyTheSelectedItemAndPreservesTheInspector() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let source = environment.home.appendingPathComponent("background-registrations.txt")
        var text = "Records for UID \(environment.uid) : synthetic\nItems:\n"
        let apps = [("sync", "Example Sync", "app", "disallowed"),
                    ("backup", "Example Backup", "app", "allowed"),
                    ("managed", "Managed App", "managed app", "allowed")]
        for (index, app) in apps.enumerated() {
            let (id, name, kind, permission) = app
            let path = environment.home.appendingPathComponent("Applications/\(name).app")
            try FileSafety.makeDirectory(path)
            text += """
            #\(index + 1):
            UUID: \(id)
            Name: \(name)
            Type: \(kind) (0x2)
            Disposition: [enabled, \(permission)]
            Identifier: 2.org.example.\(id)
            URL: \(path.absoluteString)
            \n
            """
        }
        try Data(text.utf8).write(to: source)
        let model = AppState(previewEnvironment: environment)
        await model.loadRegistrations()
        let sync = try #require(model.filteredBackground.first { $0.name == "Example Sync" })
        #expect(model.backgroundSwitches(for: sync).isEmpty)
        model.selectBackgroundApplication(sync.id)
        #expect(model.backgroundInspectorPresented)

        await model.loadBackgroundSwitches()
        let entry = try #require(model.backgroundSwitches(for: sync).first)
        #expect(!entry.isOn && entry.canChange)
        await model.setBackgroundSwitch(for: sync.id, switchID: entry.id, label: entry.label, enabled: true)
        #expect(model.backgroundSwitches(for: sync).first?.isOn == true)
        #expect(model.focusedBackgroundApplication == sync.id)
        #expect(model.backgroundInspectorPresented && !model.busy && model.actionIssue == nil)
        let service = BackgroundService(environment)
        #expect(try service.registrations().allSatisfy { $0.backgroundPermission == .allowed })

        let managed = try #require(model.filteredBackground.first { $0.name == "Managed App" })
        let managedSwitch = try #require(model.backgroundSwitches(for: managed).first)
        #expect(managedSwitch.isOn && !managedSwitch.canChange)
        await model.setBackgroundSwitch(for: managed.id, switchID: managedSwitch.id, label: managedSwitch.label, enabled: false)
        await model.setBackgroundSwitch(for: sync.id, switchID: entry.id, label: "Example Backup", enabled: false)
        #expect(try service.registrations().allSatisfy { $0.backgroundPermission == .allowed })

        await model.setBackgroundSwitch(for: sync.id, switchID: entry.id, label: entry.label, enabled: false)
        #expect(model.backgroundSwitches(for: sync).first?.isOn == false)
        #expect(try service.registrations().filter { $0.backgroundPermission == .blocked }.map(\.identifier) == ["2.org.example.sync"])
    }

    @Test func applicationSwitchIsIndependentOfItsComponentAndPublisherSwitches() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let app = environment.home.appendingPathComponent("Applications/Example Paint.app")
        let helper = try fixture.agent("org.example.paint.helper.plist", program: "/usr/bin/true")
        try FileSafety.makeDirectory(app)
        let records = """
        Records for UID \(environment.uid) : synthetic
        Items:
        #1:
        UUID: paint-app
        Name: Example Paint
        Type: app (0x2)
        Disposition: [enabled, disallowed]
        Identifier: 2.org.example.paint
        URL: \(app.absoluteString)
        #2:
        UUID: paint-helper
        Name: Paint Updater
        Type: agent (0x8)
        Disposition: [enabled, allowed]
        Identifier: 8.org.example.paint.helper
        Parent Identifier: 2.org.example.paint
        URL: \(helper.absoluteString)
        #3:
        UUID: paint-publisher
        Name: Example Publisher
        Type: developer (0x20)
        Disposition: [disabled, allowed]
        Identifier: ABC123
        """
        try records.write(to: environment.home.appendingPathComponent("background-registrations.txt"),
                          atomically: true, encoding: .utf8)

        let model = AppState(previewEnvironment: environment)
        await model.loadBackground()
        await model.loadBackgroundSwitches()
        let paint = try #require(model.filteredBackground.first { $0.application == app.path })
        let publisher = try #require(model.filteredBackground.first { $0.name == "Example Publisher" && $0.isDeveloperRecord })
        let matches = model.backgroundSwitches(for: paint)
        #expect(model.backgroundListFilter == .services)
        #expect(matches.count == 2)
        #expect(model.filteredBackground.count == 2)
        #expect(model.backgroundSwitches(for: publisher).first?.isOn == false)

        let components = paint.components(with: matches)
        #expect(components.map(\.title) == ["org.example.paint", "org.example.paint.helper"])
        let main = try #require(components.first?.switches.first)
        let updater = try #require(components.last?.switches.first)
        #expect(paint.ownsApplicationSwitch(main) && !main.isOn)
        #expect(!paint.ownsApplicationSwitch(updater) && updater.isOn)
        model.selectBackgroundApplication(paint.id)
        await model.setBackgroundSwitch(for: paint.id, switchID: updater.id, label: updater.label, enabled: false)
        #expect(model.focusedBackgroundApplication == paint.id)
        #expect(model.backgroundSwitches(for: paint).allSatisfy { !$0.isOn })
        #expect(model.backgroundSwitches(for: publisher).first?.isOn == false)
        await model.setBackgroundSwitch(for: paint.id, switchID: main.id, label: main.label, enabled: true)
        #expect(model.backgroundSwitches(for: paint).filter(\.isOn).map(\.id) == [main.id])
    }

    @Test func helperOnlySwitchStaysWithItsDaemonAndOwningApp() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let bundleID = "org.example.diskmanager"
        let helperID = bundleID + ".helper"
        let app = environment.home.appendingPathComponent("Applications/Disk Manager.app")
        try FileSafety.makeDirectory(app.appendingPathComponent("Contents/MacOS"))
        let plist = ["CFBundleIdentifier": bundleID, "CFBundleExecutable": "Disk Manager", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let mainExecutable = app.appendingPathComponent("Contents/MacOS/Disk Manager")
        let helper = environment.backgroundRoots[4].appendingPathComponent(helperID)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: mainExecutable.path)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: helper.path)
        let config = try fixture.agent(helperID + ".plist", program: helper.path, system: true)
        let daemon = environment.backgroundRoots[3].appendingPathComponent(config.lastPathComponent)
        try FileManager.default.moveItem(at: config, to: daemon)
        let records = """
        Records for UID \(environment.uid) : synthetic
        Items:
        #1:
        UUID: disk-app
        Name: Disk Manager
        Type: app (0x2)
        Disposition: [disabled]
        Identifier: 2.\(bundleID)
        URL: \(app.absoluteString)
        Records for UID -2 : synthetic
        Items:
        #1:
        UUID: disk-daemon
        Name: Disk Manager Helper
        Type: legacy daemon (0x10)
        Disposition: [enabled, allowed]
        Identifier: 16.\(helperID)
        Parent Identifier: 2.\(bundleID)
        URL: \(daemon.absoluteString)
        Executable Path: \(helper.path)
        """
        try records.write(to: environment.home.appendingPathComponent("background-registrations.txt"),
                          atomically: true, encoding: .utf8)

        let model = AppState(previewEnvironment: environment)
        await model.loadBackground()
        await model.loadBackgroundSwitches()
        let row = try #require(model.filteredBackground.first { $0.application == app.path })
        #expect(model.filteredBackground.map(\.id) == [row.id])
        #expect(Set(row.files.map(\.path)) == [daemon.path, helper.path])
        let switches = model.backgroundSwitches(for: row)
        let entry = try #require(switches.first)
        #expect(switches.count == 1 && !row.ownsApplicationSwitch(entry) && entry.isOn)
        model.backgroundQuery = helperID
        #expect(model.filteredBackground.map(\.id) == [row.id])

        let snapshot = try #require(model.backgroundSnapshot)
        let jobs = BackgroundSystemSnapshot(registrations: snapshot.registrations, userJobs: [:],
                                            systemJobs: [helperID: true], capturedAt: snapshot.capturedAt)
        let resolved = try #require(BackgroundInventory.applications(
            files: model.background, snapshot: jobs, uid: environment.uid, home: environment.home,
            runningExecutablePaths: [mainExecutable.resolvingSymlinksInPath().path]
        ).first { $0.id == row.id })
        let components = resolved.components(with: switches)
        #expect(components.map(\.title) == [bundleID, helperID])
        #expect(components.map(\.runtime) == [.running, .running])
        #expect(components.first?.switches.isEmpty == true)
        #expect(components.last?.switches.map(\.id) == [entry.id])
    }

    @Test func backgroundRefreshKeepsTheFileNameAndFollowsItsUniqueAppGroup() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let launcher = environment.home.appendingPathComponent("tools/example-worker")
        try FileManager.default.createDirectory(at: launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: launcher.path)
        let file = try fixture.agent("org.example.worker.plist", program: launcher.path)
        let empty = environment.backgroundRoots[0].appendingPathComponent("empty-placeholder.plist")
        try Data().write(to: empty)
        let model = AppState(previewEnvironment: environment)
        await model.loadBackground()
        let before = try #require(model.filteredBackground.first { $0.files.contains { $0.path == file.path } })
        #expect(before.name == "example-worker")
        #expect(model.filteredBackground.allSatisfy { !$0.hasEmptyConfiguration })
        model.backgroundQuery = "empty-placeholder"
        #expect(model.filteredBackground.map(\.hasEmptyConfiguration) == [true])
        model.backgroundQuery = ""
        model.selectBackgroundApplication(before.id)
        model.selectedBackground.insert(file.path)

        let source = environment.home.appendingPathComponent("background-registrations.txt")
        let app = environment.home.appendingPathComponent("Applications/Example.app")
        let header = "Records for UID \(environment.uid) : synthetic\nItems:\n"
        func service(parent: String) -> String {
            """
            #1:
            UUID: \(file.path)
            Name: Worker Name from macOS
            Type: agent (0x8)
            Disposition: [enabled, allowed]
            Identifier: 8.org.example.worker
            URL: \(file.absoluteString)
            Parent Identifier: \(parent)
            """
        }
        try Data((header + service(parent: "")).utf8).write(to: source)
        await model.loadRegistrations()
        #expect(model.filteredBackground.first { $0.id == before.id }?.name == before.name)
        #expect(model.focusedBackgroundApplication == before.id)

        let appRecord = """

        #2:
        UUID: example-app
        Name: Example App
        Type: app (0x2)
        Disposition: [enabled, allowed]
        Identifier: 2.org.example.app
        URL: \(app.absoluteString)
        """
        try Data((header + service(parent: "2.org.example.app") + "\n" + appRecord).utf8).write(to: source)
        await model.loadRegistrations()
        #expect(model.focusedBackgroundApplication == "app:" + app.path)
        #expect(model.backgroundInspectorPresented && model.selectedBackground == [file.path])
        #expect(model.filteredBackground.first { $0.id == model.focusedBackgroundApplication }?.files.count == 1)
    }

    @Test func registrationResetRequiresConfirmationAndClearsSnapshotOnSuccess() async throws {
        let fixture = try FixtureContainer()
        try fixture.seedPreview()
        let model = AppState(previewEnvironment: fixture.environment)
        await model.loadRegistrations()
        let recordIDs = model.registrations.map(\.id)
        #expect(!recordIDs.isEmpty)
        model.requestRegistrationReset()
        #expect(model.confirmation?.id == "resetBackgroundRecords")
        #expect(model.registrations.map(\.id) == recordIDs && !model.busy)
        model.execute(try #require(model.confirmation))
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.busy && model.confirmation == nil)
        #expect(model.backgroundSnapshot == nil)
        #expect(try BackgroundService(fixture.environment).registrations().isEmpty)
        let result = try #require(model.maintenanceResult)
        #expect(result.steps.map(\.status) == [.completed, .completed] && result.nextStep != nil)
        let backup = try #require(result.steps.first?.backup)
        let nextStep = try #require(result.nextStep)
        #expect(model.actionIssue?.detail.contains(nextStep) == true && model.actionIssue?.backups == [backup])
        #expect(model.records.contains { $0.id == backup.id && $0.kind == .backgroundSwitches })
        model.changeModule(.backgroundReset, installing: false, expected: model.modules.installed)
        model.requestRegistrationReset()
        #expect(model.has(.backgroundRecords) && !model.canResetRegistrations && model.confirmation == nil)
    }

    @Test func resetFailureStillOffersTheVerifiedSwitchBackup() async throws {
        let fixture = try FixtureContainer()
        try fixture.seedPreview()
        let lease = try OperationLease(environment: fixture.environment, system: true)
        defer { withExtendedLifetime(lease) {} }
        let model = AppState(previewEnvironment: fixture.environment)
        await model.loadRegistrations()
        let registrations = model.registrations.map(\.id)
        model.requestRegistrationReset()
        model.execute(try #require(model.confirmation))
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }

        let result = try #require(model.maintenanceResult)
        #expect(result.steps.map(\.status) == [.completed, .failed] && result.nextStep == nil)
        let backup = try #require(result.steps.first?.backup)
        #expect(model.actionIssue?.backups == [backup])
        #expect(model.records.contains { $0.id == backup.id && $0.kind == .backgroundSwitches })
        #expect(model.registrations.map(\.id) == registrations)
        #expect(!model.busy)
    }

    @Test func restoresSwitchesFromBeforeResetWithoutChangingUnrelatedOrAmbiguousItems() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let source = environment.home.appendingPathComponent("background-registrations.txt")
        func appPath(_ name: String) -> String {
            environment.home.appendingPathComponent("Applications/" + name).path
        }
        func writeRecords(_ apps: [(String, String, String, Bool)], prefix: String) throws {
            var text = "Records for UID \(environment.uid) : synthetic\nItems:\n"
            for (index, (name, identifier, path, isOn)) in apps.enumerated() {
                text += """
                #\(index + 1):
                UUID: \(prefix)-\(index)
                Name: \(name)
                Type: app (0x2)
                Disposition: [enabled, \(isOn ? "allowed" : "disallowed")]
                Identifier: \(identifier)
                URL: \(appPath(path))
                \n
                """
            }
            try Data(text.utf8).write(to: source)
        }
        let on = ("Always On", "2.example.on", "Always On.app")
        let off = ("Always Off", "2.example.off", "Always Off.app")
        let duplicate = ("Shared", "2.example.shared", "First/Shared.app")
        let unrelated = ("Shared", "2.example.unrelated", "Second/Shared.app")
        let removed = ("Removed", "2.example.removed", "Removed.app")
        for app in [on, off, duplicate, unrelated] {
            try FileSafety.makeDirectory(URL(fileURLWithPath: appPath(app.2)))
        }
        try writeRecords([(on.0, on.1, on.2, true), (off.0, off.1, off.2, false),
                          (duplicate.0, duplicate.1, duplicate.2, true), (removed.0, removed.1, removed.2, false)], prefix: "before")

        let model = AppState(previewEnvironment: environment)
        model.requestRegistrationReset()
        model.execute(try #require(model.confirmation))
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.busy && model.maintenanceResult?.nextStep != nil)
        #expect(try BackgroundService(environment).registrations().isEmpty)
        let backup = try #require(model.records.first { $0.kind == .backgroundSwitches })
        #expect(backup.backgroundSwitches?.count == 4)
        model.go(.backups)
        model.recordFilter = RecordKind.backgroundSwitches.rawValue
        #expect(model.area == .backups && model.filteredRecords.map(\.id) == [backup.id])

        try writeRecords([(on.0, on.1, on.2, false), (off.0, off.1, off.2, true),
                          (duplicate.0, duplicate.1, duplicate.2, false),
                          (unrelated.0, unrelated.1, unrelated.2, true)], prefix: "rebuilt")
        model.requestRestore(backup)
        model.execute(try #require(model.confirmation))
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.busy && model.maintenanceResult?.steps.first?.status == .needsReview)
        let current = try BackgroundService(environment).registrations()
        #expect(Set(current.filter { $0.permission == .allowed }.map(\.identifier)) == [on.1, unrelated.1])
        #expect(Set(current.filter { $0.permission == .blocked }.map(\.identifier)) == [off.1, duplicate.1])
        #expect(current.allSatisfy { $0.id.contains("rebuilt-") })
        #expect(try BackupStore(environment).load(backup.id, system: false).backgroundSwitches == backup.backgroundSwitches)
    }

    @Test func quarantiningAnItemMovesOnlyItsFilesAndPreservesRegistrations() async throws {
        let fixture = try FixtureContainer()
        try fixture.seedPreview()
        let program = fixture.environment.home.appendingPathComponent("Applications/Removed Tool.app/Contents/MacOS/Tool").path
        let first = try fixture.agent("com.example.removed.plist", program: program)
        let second = try fixture.agent("com.example.removed.extra.plist", program: program)
        let unrelated = try fixture.agent("com.example.other.plist", program: program.replacingOccurrences(of: "Removed Tool", with: "Other Tool"))
        let registrationsFile = fixture.environment.home.appendingPathComponent("background-registrations.txt")
        let registrationsBefore = try Data(contentsOf: registrationsFile)

        let model = AppState(previewEnvironment: fixture.environment)
        await model.loadBackground()
        await model.loadRegistrations()
        model.showsOnlyBackgroundResidues = true
        #expect(model.filteredBackground.allSatisfy { $0.residue != nil })
        let registrationOnly = try #require(model.filteredBackground.first { $0.residue == .registrationOnly })
        model.selectBackgroundApplication(registrationOnly.id)
        model.requestQuarantine()
        #expect(model.confirmation == nil)
        let target = try #require(model.registrationTarget)
        #expect(target.name == registrationOnly.name && model.route == nil && model.backgroundInspectorPresented)
        #expect(Set(model.backgroundRecords(for: target).map(\.id)) == Set(registrationOnly.registrations.map(\.id)))

        let selected = try #require(model.filteredBackground.first { $0.files.contains { $0.path == first.path } })
        model.selectBackgroundApplication(selected.id)
        let paths = Set([first.path, second.path])
        #expect(Set(model.quarantineTargets(forApplication: selected.id).map(\.path)) == paths)
        #expect(model.quarantineTargets.isEmpty && model.registrationTarget == nil)
        model.selectedBackground.insert(first.path)
        #expect(model.quarantineTargets.map(\.path) == [first.path])
        model.selectedBackground.insert(second.path)
        model.requestQuarantine()
        let confirmation = try #require(model.confirmation)
        guard case .quarantine(let items) = confirmation else {
            Issue.record("Expected a file quarantine confirmation")
            return
        }
        #expect(Set(items.map(\.path)) == paths)
        #expect(FileSafety.exists(first) && FileSafety.exists(second))

        model.execute(confirmation)
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.busy && model.actionIssue == nil)
        #expect(!FileSafety.exists(first) && !FileSafety.exists(second) && FileSafety.exists(unrelated))
        #expect(try Data(contentsOf: registrationsFile) == registrationsBefore)
        let backup = try #require(model.records.first { $0.files.contains { $0.original == first.path } })
        #expect(Set(backup.files.map(\.original)) == paths)
        model.recordQuery = second.lastPathComponent
        #expect(model.filteredRecords.map(\.id) == [backup.id])
    }

    @Test func missingAppPathDoesNotSelectAnExistingLaunchTarget() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let file = try fixture.agent("example.surviving.plist", program: "/usr/bin/true")
        let appPath = environment.home.appendingPathComponent("Applications/Removed Parent.app").path
        let dump = """
        Records for UID \(environment.uid) : synthetic
        Items:
        #1:
        UUID: parent
        Name: Removed Parent
        Type: app (0x2)
        Disposition: [allowed] (0x2)
        Identifier: 2.example.parent
        URL: \(appPath)
        #2:
        UUID: surviving
        Name: Surviving Service
        Type: legacy agent (0x10008)
        Disposition: [enabled, allowed] (0xb)
        Identifier: 8.example.surviving
        Parent Identifier: 2.example.parent
        URL: \(file.path)
        """
        try Data(dump.utf8).write(to: environment.home.appendingPathComponent("background-registrations.txt"))
        let model = AppState(previewEnvironment: environment)
        await model.loadBackground()
        await model.loadRegistrations()

        let app = try #require(model.filteredBackground.first { $0.files.contains { $0.path == file.path } })
        #expect(app.missingApplicationPath == appPath)
        #expect(app.files.map(\.state) == [.present])
        #expect(model.requiresFileSelection(app))
        #expect(model.quarantineTargets(forApplication: app.id).isEmpty)
        model.selectBackgroundApplication(app.id)
        model.requestQuarantine()
        #expect(model.confirmation == nil)
        model.selectedBackground.insert(file.path)
        model.requestQuarantine()
        guard case .quarantine(let items) = model.confirmation else {
            Issue.record("Expected explicit selection to allow a file confirmation")
            return
        }
        #expect(items.map(\.path) == [file.path])
    }

    @Test(arguments: [false, true])
    func mixedScopeQuarantineRetainsCompletedBackups(personalFails: Bool) async throws {
        let fixture = try FixtureContainer()
        let system = try fixture.agent("example.system.plist", system: true)
        let personal = try fixture.agent("example.personal.plist")
        let model = AppState(previewEnvironment: fixture.environment)
        await model.loadBackground()
        model.requestQuarantine(model.background)
        let confirmation = try #require(model.confirmation)
        if personalFails { try Data("changed after inspection".utf8).write(to: personal, options: .atomic) }
        model.execute(confirmation)
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(10)) }

        let result = try #require(model.maintenanceResult)
        #expect(result.steps.map(\.status) == [.completed, personalFails ? .failed : .completed])
        #expect(result.steps.compactMap(\.backup).map(\.system) == (personalFails ? [true] : [true, false]))
        #expect((model.actionIssue != nil) == personalFails)
        #expect(!FileSafety.exists(system) && FileSafety.exists(personal) == personalFails)
        let backup = try #require(result.steps.first?.backup)
        model.recordQuery = "other backup"
        model.recordFilter = RecordKind.inputMethod.rawValue
        model.openMaintenanceBackup(backup)
        #expect(model.area == .backups && model.route == .record(backup.id, true))
        #expect(model.backupTarget?.files.map(\.original) == [system.path])
        #expect(model.recordQuery.isEmpty && model.recordFilter == "all")
    }

    @Test func editingExtensionInvalidatesTheResultAndRejectsStaleConfirmation() throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.associations)
        let app = fixture.environment.home.appendingPathComponent("Test Viewer.app")
        func lookup(_ fileExtension: String) -> AssociationInfo {
            AssociationInfo(fileExtension: fileExtension, typeIdentifier: "example." + fileExtension, current: nil, applications: [])
        }
        model.queryAssociation(using: lookup)
        #expect(model.association?.fileExtension == "json")
        model.application = app
        model.requestAssociationChange()
        let stale = try #require(model.confirmation)

        model.fileExtension = "pdf"
        #expect(model.association == nil && model.application == nil && model.confirmation == nil)
        #expect(!model.canChangeDefaultApplication)
        model.queryAssociation(using: lookup)
        #expect(model.association?.fileExtension == "pdf")
        model.application = app
        #expect(model.canChangeDefaultApplication)
        model.execute(stale)
        #expect(!model.busy && model.maintenanceResult == nil)
    }

    @Test func globalResetTracksTheInspectedAppAcrossRelaunchAndClearsCheckOnFreshEvidence() async throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let source = environment.home.appendingPathComponent("background-registrations.txt")
        let missingApp = environment.home.appendingPathComponent("Applications/Removed Sync.app")
        let otherApp = environment.home.appendingPathComponent("Applications/Different Sync.app")
        func registration(_ uuid: String, identifier: String, path: String, type: String = "app (0x2)") -> String {
            """
            Records for UID \(environment.uid) : synthetic
            Items:
            #1:
            UUID: \(uuid)
            Name: Example Sync
            Type: \(type)
            Disposition: [disabled, disallowed]
            Identifier: \(identifier)
            URL: \(path)

            """
        }
        let duplicate = registration("old-1", identifier: "2.example.sync", path: missingApp.path)
            + registration("old-2", identifier: "2.example.sync", path: missingApp.path)
        let sameName = registration("unrelated", identifier: "2.example.other", path: otherApp.path)
        let unassociated = registration("extension", identifier: "128.example.extension", path: "(null)", type: "dock tile (0x80)")
        try Data((duplicate + sameName + unassociated).utf8).write(to: source)
        let model = AppState(previewEnvironment: environment)
        await model.loadRegistrations()
        let orphan = try #require(model.backgroundApplications.first { $0.application == missingApp.path })
        #expect(model.unassociatedBackgroundRecords.map(\.identifier) == ["128.example.extension"])
        model.inspectBackground(.unassociatedRecords)
        #expect(model.route == nil && model.backgroundInspectorPresented)
        model.selectBackgroundApplication(orphan.id)
        let target = try #require(model.registrationTarget)
        #expect(model.backgroundInspection == .application(orphan.id) && model.route == nil)
        #expect(model.registrations.count == 4)
        #expect(Set(model.backgroundRecords(for: target).map(\.identifier)) == ["2.example.sync"])
        #expect(model.backgroundRecords(for: target).count == 2)
        let host = NSHostingView(rootView: BackgroundInspector().environmentObject(model))
        let size = host.fittingSize
        #expect(size.width > 0 && size.height > 0)

        model.requestRegistrationReset()
        let confirmation = try #require(model.confirmation)
        #expect(try BackgroundService(environment).registrations().count == 4)
        model.execute(confirmation)
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.busy && model.maintenanceResult?.nextStep != nil && model.backgroundSnapshot == nil)
        #expect(try BackgroundService(environment).registrations().isEmpty)
        #expect(model.backgroundInspection == .verification(target) && model.route == nil)
        let reopened = AppState(previewEnvironment: environment)
        #expect(reopened.registrationTarget == target && reopened.pendingRegistrationCheck == target)
        #expect(reopened.backgroundInspectorPresented && reopened.route == nil)
        #expect(reopened.backgroundSnapshot == nil && reopened.canResetRegistrations)
        reopened.requestRegistrationReset()
        #expect(reopened.confirmation?.id == "resetBackgroundRecords")
        reopened.confirmation = nil

        try Data("Unexpected output".utf8).write(to: source)
        await reopened.loadRegistrations()
        #expect(reopened.registrationFailure == .unsupportedFormat && reopened.pendingRegistrationCheck == target)

        let relocatedApp = environment.home.appendingPathComponent("Applications/Relocated Sync.app")
        let byIdentifier = registration("new-1", identifier: "2.example.sync", path: relocatedApp.path)
        let byPath = registration("new-2", identifier: "2.example.sync.updated", path: missingApp.absoluteString)
        try Data((byIdentifier + byPath + sameName).utf8).write(to: source)
        await reopened.loadRegistrations()
        #expect(reopened.backgroundRecords(for: target).count == 2)
        #expect(reopened.pendingRegistrationCheck == target)

        try Data(sameName.utf8).write(to: source)
        await reopened.loadRegistrations()
        #expect(reopened.backgroundRecords(for: target).isEmpty && reopened.registrations.count == 1)
        #expect(reopened.registrationFailure == nil && reopened.pendingRegistrationCheck == nil)
        #expect(BackgroundService(environment).pendingRegistrationCheck() == nil)
    }

    @Test func backingUpSelectsTheSavedRecordAndTrashingItClosesItsDetail() async throws {
        let fixture = try FixtureContainer()
        let liveFile = try fixture.lexicon()
        let liveData = try Data(contentsOf: liveFile)
        let model = AppState(previewEnvironment: fixture.environment)
        model.recordFilter = RecordKind.background.rawValue
        model.go(.input)
        await model.loadInput()
        model.backupSelection = [.simplifiedWords]
        model.createBackup()
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        let record = try #require(model.records.first { $0.kind == .inputMethod })
        #expect(model.area == .backups && model.focusedBackupRecord == record.selectionID)
        #expect(model.recordFilter == "all" && model.selectedDetail == .record(record.id, false))
        model.recordQuery = StoreID.simplifiedWords.title
        #expect(model.filteredRecords.map(\.id) == [record.id])
        #expect(model.actionIssue == nil)

        model.push(.record(record.id, false))
        model.trashBackup(record)
        for _ in 0..<200 where model.busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.busy && model.actionIssue == nil)
        #expect(model.route == nil && model.records.isEmpty && model.focusedBackupRecord == nil)
        #expect(model.maintenanceResult?.needsAttention == false)
        #expect(FileSafety.exists(fixture.environment.home.appendingPathComponent(".Trash/" + record.id)))
        #expect(try Data(contentsOf: liveFile) == liveData)
    }
}
