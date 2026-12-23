import Foundation
import Testing
import TestFixtures
@testable import MacPrefCore

@Suite("System background inventory")
struct BackgroundInventoryTests {
    let home = URL(fileURLWithPath: "/Users/example")
    func record(_ id: String, type: String = "background tasks (0x2000)", parent: String = "2.example.app", status: String = "[enabled, allowed, notified] (0xb)", path: String = "(null)", last: String = "2026-10-20 12:34:56-04:00", uid: Int = 501, name: String = "Example", bundle: String = "", program: String = "") -> String {
        """
        Records for UID \(uid) : example
        Items:
        #1:
        UUID: \(id)
        Name: \(name)
        Type: \(type)
        Disposition: \(status)
        Identifier: \(id)
        URL: \(path)
        Executable Path: \(program)
        Parent Identifier: \(parent)
        Bundle Identifier: \(bundle)
        Last Use: \(last)

        """
    }
    func snapshot(_ text: String, jobs: [String: Bool] = [:], systemJobs: [String: Bool] = [:]) -> BackgroundSystemSnapshot {
        BackgroundSystemSnapshot(registrations: BackgroundInventory.parse(text), userJobs: jobs, systemJobs: systemJobs,
                                 capturedAt: Date(timeIntervalSince1970: 2_000_000_000))
    }
    var app: String { record("2.example.app", type: "app (0x2)", parent: "", status: "[disabled, allowed] (0x2)", path: "file:///Applications/Example%20App.app", last: "2026-10-21 12:34:56-04:00", name: "Example App") }

    @Test func permissionUsesAllowedNotEnabled() throws {
        let records = BackgroundInventory.parse(record("a", status: "[enabled, disallowed, notified] (0x9)") + record("b", status: "[disabled, allowed] (0x2)") + record("c", status: "[enabled]") + record("d", status: "[allowed, disallowed]"))
        #expect(records.map(\.permission) == [.blocked, .allowed, .unknown, .unknown])
        #expect(records[0].registeredEnabled == true)
        #expect(records[1].registeredEnabled == false)
    }

    @Test func matchingBackgroundSwitchesUsesObservedValuesAndRejectsAmbiguousLabels() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let app = environment.home.appendingPathComponent("Applications/Example Sync.app")
        let duplicate = environment.home.appendingPathComponent("Other/Example Sync.app")
        try FileSafety.makeDirectory(app)
        try FileSafety.makeDirectory(duplicate)
        let primary = record("2.example.sync", type: "app", parent: "", path: app.absoluteString, uid: -2, name: "Example Sync")
        let current = record("2.example.sync", type: "app", parent: "", path: app.absoluteString,
                             uid: Int(environment.uid), name: "Example Sync")
        let activity = record("8192.example.sync", parent: "2.example.sync", uid: Int(environment.uid))
        let records = BackgroundInventory.parse(primary + current + activity)
        let references = BackgroundSwitchBackup.switchReferences(from: records, environment: environment)
        #expect(references.count == 1)
        let reference = try #require(references.first)
        #expect(reference.id == records.last?.id)
        #expect(records.last?.backgroundPermission == .allowed)
        let observed = BackgroundSwitchObservation(label: "Example Sync.app", isOn: false, canChange: true)
        let second = BackgroundSwitchObservation(label: "Example Sync.app", isOn: nil, canChange: false)
        #expect(reference.match(in: [observed]) == observed)
        #expect(reference.match(in: [observed, second]) == nil)
        #expect(reference.match(in: [second]) == nil)

        let otherApp = record("2.example.duplicate", type: "app", parent: "", path: duplicate.absoluteString,
                              uid: Int(environment.uid), name: "Example Sync")
        let ambiguous = BackgroundInventory.parse(primary + current + activity + otherApp)
        #expect(BackgroundSwitchBackup.switchReferences(from: ambiguous, environment: environment).isEmpty)
    }

    @Test func versionedApplicationFolderAndMultipleActivityRecordsShareTheAppSwitch() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let folder = environment.home.appendingPathComponent("Applications/Vector Editor 2027")
        let app = folder.appendingPathComponent("Vector Editor.app")
        let contents = app.appendingPathComponent("Contents")
        try FileSafety.makeDirectory(contents)
        let bundle: [String: Any] = ["CFBundleIdentifier": "org.example.vector-editor", "CFBundleName": "Vector Editor",
                                     "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: bundle, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))

        let uid = Int(environment.uid)
        let identifier = "2.org.example.vector-editor"
        let text = record(identifier, type: "app", parent: "", path: app.absoluteString, uid: -2, name: "Vector Editor")
            + record(identifier, type: "app", parent: "", path: folder.absoluteString, uid: uid, name: "Vector Editor")
            + record("8192.vector.tasks", parent: identifier, uid: uid)
            + record("16384.vector.refresh", type: "background app refresh", parent: identifier, uid: uid)
        let references = BackgroundSwitchBackup.switchReferences(from: BackgroundInventory.parse(text), environment: environment)
        #expect(references.count == 1)
        let reference = try #require(references.first)
        #expect(reference.representsApplication(at: app.path) && reference.representsApplication(at: folder.path))
        let observed = BackgroundSwitchObservation(label: "Vector Editor 2027.app", isOn: false, canChange: true)
        #expect(reference.match(in: [observed])?.isOn == false)
    }

    @Test func datesRespectZonesAndMissingIsNotFileTime() throws {
        #expect(BackgroundInventory.parseDate("2026-10-20 12:34:56-04:00") == BackgroundInventory.parseDate("2026-10-20 16:34:56+00:00"))
        #expect(BackgroundInventory.parseDate("(null)") == nil)
        #expect(BackgroundInventory.parseDate("2026-99-20 12:34:56-04:00") == nil)
        #expect(BackgroundInventory.parseDate("yesterday") == nil)
        let f = try FixtureContainer(); try f.agent()
        let groups = BackgroundInventory.applications(files: BackgroundService(f.environment).scan().items, snapshot: nil, uid: f.environment.uid, home: f.environment.home)
        #expect(groups.first?.lastActivity == nil)
        #expect(groups.first?.permission == .unknown)
    }
    @Test func parserSeparatesUsersAndEmbeddedIdentifiers() {
        let text = app + "Embedded Item Identifiers:\n #1: 8192.example.app\n" + record("child") + record("other", uid: 502)
        let records = BackgroundInventory.parse(text)
        #expect(records.count == 3)
        #expect(records.first?.embeddedItemIdentifiers == ["8192.example.app"])
        #expect(records.dropFirst().allSatisfy { $0.embeddedItemIdentifiers.isEmpty })
        #expect(BackgroundInventory.relevant(records, uid: 501).count == 2)
        #expect(records.map(\.id) == BackgroundInventory.parse(text).map(\.id))
    }
    @Test func groupsRegistrationOnlyAppsAndUsesChildActivityAndPermission() throws {
        let state = snapshot(app + record("8192.example.app", status: "[enabled, disallowed] (0x9)"))
        let groups = BackgroundInventory.applications(files: [], snapshot: state, uid: 501, home: home)
        let item = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(item.name == "Example App")
        #expect(item.application == "/Applications/Example App.app")
        #expect(item.permission == .blocked)
        #expect(item.permissionRecords.map(\.identifier) == ["8192.example.app"])
        #expect(item.lastActivity == BackgroundInventory.parseDate("2026-10-20 12:34:56-04:00"))
        #expect(item.lastActivityRecord?.identifier == "8192.example.app")
        #expect(item.files.isEmpty)
        #expect(item.runtime == .noService)
    }
    @Test func ownedExtensionsAttachWithoutAffectingPermissionOrIncludingOtherUsers() throws {
        let state = snapshot(app + record("8192.example.app")
                             + record("128.example.extension", type: "dock tile (0x80)", parent: "8192.example.app", status: "[enabled, disallowed]")
                             + record("8192.other", status: "[enabled, disallowed]", uid: 502))
        let groups = BackgroundInventory.applications(files: [], snapshot: state, uid: 501, home: home)
        #expect(groups.count == 1)
        #expect(groups.first?.permission == .allowed)
        #expect(Set(groups.flatMap(\.registrations).map(\.identifier)) == ["2.example.app", "8192.example.app", "128.example.extension"])
    }

    @Test func explicitBundlePathsAndIdentifiersGroupRecordsWithoutAService() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let application = environment.home.appendingPathComponent("Applications/Example Extension.app")
        try FileSafety.makeDirectory(application)
        let bundle = "org.example.macpref-no-service"
        let appRecord = record("2." + bundle, type: "app", parent: "", status: "[disabled, allowed]",
                               path: application.absoluteString, uid: Int(environment.uid), bundle: bundle)
        let embedded = record("extension.path", type: "app extension", parent: "",
                              path: application.appendingPathComponent("Contents/PlugIns/Dock.appex").absoluteString,
                              uid: Int(environment.uid))
        let byIdentifier = record("extension.identifier", type: "dock tile", parent: "", uid: Int(environment.uid), bundle: bundle)
        let sameName = record("name.only", type: "app extension", parent: "", uid: Int(environment.uid), name: "Example Extension")
        let rows = BackgroundInventory.applications(
            files: [], snapshot: snapshot(appRecord + embedded + byIdentifier + sameName),
            uid: environment.uid, home: environment.home
        )
        let item = try #require(rows.first)
        #expect(rows.count == 1 && item.application == application.path)
        #expect(item.services.isEmpty && item.permission == .unknown && item.lastActivity == nil && item.residue == nil)
        #expect(Set(item.registrations.map(\.identifier)) == ["2." + bundle, "extension.path", "extension.identifier"])
    }

    @Test func ambiguousBundleIdentifiersAndContradictoryPathsStayUnassociated() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let first = environment.home.appendingPathComponent("Applications/First/Example.app")
        let second = environment.home.appendingPathComponent("Applications/Second/Example.app")
        try FileSafety.makeDirectory(first)
        try FileSafety.makeDirectory(second)
        let bundle = "org.example.macpref-two-copies"
        let firstApp = record("2.first", type: "app", parent: "", path: first.absoluteString, uid: Int(environment.uid), bundle: bundle)
        let secondApp = record("2.second", type: "app", parent: "", path: second.absoluteString, uid: Int(environment.uid), bundle: bundle)
        let duplicate = record("ambiguous.id", type: "dock tile", parent: "", uid: Int(environment.uid), bundle: bundle)
        let conflict = record("conflicting.paths", type: "app extension", parent: "2.first",
                              path: first.appendingPathComponent("Contents/PlugIns/Item.appex").absoluteString, uid: Int(environment.uid),
                              program: second.appendingPathComponent("Contents/MacOS/Item").path)
        let exact = record("exact.path", type: "dock tile", parent: "", path: second.absoluteString,
                           uid: Int(environment.uid), bundle: bundle)
        let rows = BackgroundInventory.applications(
            files: [], snapshot: snapshot(firstApp + secondApp + duplicate + conflict + exact),
            uid: environment.uid, home: environment.home
        )
        #expect(rows.count == 2)
        #expect(Set(rows.flatMap(\.registrations).map(\.identifier)) == ["2.first", "2.second", "exact.path"])
        #expect(rows.first { $0.application == second.path }?.registrations.contains { $0.identifier == "exact.path" } == true)
    }
    @Test func mixedPermissionDoesNotHideConflictsOrUnknowns() {
        for (second, expected) in [("[enabled, disallowed]", BackgroundPermission.mixed), ("[enabled]", .unknown)] {
            let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(app + record("8192.a") + record("8.b", type: "agent (0x8)", status: second)), uid: 501, home: home)
            #expect(groups.first?.permission == expected)
        }
    }

    @Test func currentUserAppPermissionTakesPrecedenceOverTheSharedRecord() throws {
        let path = "file:///Applications/Example%20App.app"
        let shared = record("2.example.app", type: "app", parent: "", path: path, uid: -2)
        let current = record("2.example.app", type: "app", parent: "", status: "[disabled, disallowed]", path: path)
        let items = BackgroundInventory.applications(files: [], snapshot: snapshot(shared + current), uid: 501, home: home)
        let item = try #require(items.first)
        #expect(items.count == 1 && item.permission == .blocked)
        #expect(Set(item.registrations.compactMap(\.uid)) == [501, -2])
        #expect(item.permissionRecords.compactMap(\.uid) == [501])
    }
    @Test func fileWithoutRegistrationDoesNotHideReportedPermission() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let appPath = "/Applications/Example App.app"
        try fixture.agent("unregistered.plist", program: appPath + "/Contents/MacOS/Example")
        let files = BackgroundService(environment).scan().items
        let text = app + record("8192.example.activity")
        let entries = BackgroundInventory.applications(files: files, snapshot: snapshot(text), uid: 501, home: environment.home)
        let application = try #require(entries.first)
        #expect(entries.count == 1)
        #expect(application.files.count == 1)
        #expect(application.services.count == 2)
        #expect(application.permission == .allowed)
    }

    @Test func missingLocalAppWithOnlyARegistrationAppearsInResidues() {
        let removed = record("2.example.removed", type: "app", parent: "", status: "[disabled, allowed]",
                             path: home.appendingPathComponent("Applications/Absent Example.app").absoluteString, name: "Absent Example")
        let external = record("8.example.external", type: "agent", parent: "", path: "/Volumes/DetachedDisk/Detached.app/Contents/Info.plist",
                              name: "External Example")
        let rows = BackgroundInventory.applications(files: [], snapshot: snapshot(removed + external), uid: 501, home: home)
        #expect(rows.first { $0.name == "Absent Example" }?.residue == .registrationOnly)
        #expect(rows.first { $0.name == "External Example" }?.residue == nil)
    }

    @Test func missingPathsStayAttachedToTheirRegistration() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let config = environment.home.appendingPathComponent("Library/LaunchAgents/missing.plist")
        let executable = environment.home.appendingPathComponent("bin/missing")
        let entry = record("8.example.missing", type: "agent", parent: "", path: config.absoluteString,
                           uid: Int(environment.uid), program: executable.path)
        let rows = BackgroundInventory.applications(files: [], snapshot: snapshot(entry), uid: environment.uid, home: environment.home)
        let application = try #require(rows.first)
        let service = try #require(application.services.first)
        let registration = try #require(service.registrations.first)
        #expect(application.residue == .registrationOnly && application.missingApplicationPath == nil)
        #expect(service.missingRegistrationPaths == [registration.id: [config.path, executable.path].sorted()])
    }

    @Test func resettingFixtureRegistrationsPreservesFiles() throws {
        let fixture = try FixtureContainer()
        try fixture.seedPreview()
        let service = BackgroundService(fixture.environment)
        let files = service.scan().items.map(\.path)
        #expect(!files.isEmpty)
        #expect(try !service.registrations().isEmpty)
        _ = try service.resetRegistrations()
        #expect(try service.registrations().isEmpty)
        #expect(service.scan().items.map(\.path) == files)
    }
    @Test func fileMatchingRequiresExactPathsAndKeepsUnrelatedFiles() throws {
        let f = try FixtureContainer(); let path = try f.agent("example.plist"); try f.agent("unrelated.plist")
        let text = app + record("8.example", type: "legacy agent (0x10008)", path: path.absoluteString, uid: Int(f.environment.uid))
        let files = BackgroundService(f.environment).scan().items
        #expect(BackgroundInventory.localPath(path.absoluteString, recordUID: Int(f.environment.uid), uid: f.environment.uid, home: f.environment.home) == path.path)
        let groups = BackgroundInventory.applications(files: files, snapshot: snapshot(text), uid: f.environment.uid, home: f.environment.home)
        #expect(groups.count == 2)
        #expect(groups.first(where: { !$0.registrations.isEmpty })?.files.map(\.path) == [path.path])
        #expect(groups.flatMap(\.files).count == files.count)
        #expect(Set(groups.flatMap(\.files).map(\.id)).count == files.count)
    }
    @Test func redactedAndRelativePathsStayWithinTheirOwner() {
        #expect(BackgroundInventory.localPath("/Users/501/Library/LaunchAgents/example.plist", recordUID: 501, uid: 501, home: home) == "/Users/example/Library/LaunchAgents/example.plist")
        #expect(BackgroundInventory.localPath("/Users/502/Library/LaunchAgents/example.plist", recordUID: 502, uid: 501, home: home) == "/Users/502/Library/LaunchAgents/example.plist")
        #expect(BackgroundInventory.localPath("Contents/Library/LaunchAgents/helper.plist", recordUID: 501, uid: 501, home: home, parent: "/Applications/Example.app") == "/Applications/Example.app/Contents/Library/LaunchAgents/helper.plist")
        #expect(BackgroundInventory.localPath("Contents/../../outside", recordUID: 501, uid: 501, home: home, parent: "/Applications/Example.app") == nil)
        #expect(BackgroundInventory.localPath("file://server/Library/helper", recordUID: 501, uid: 501, home: home) == nil)
    }
    @Test func ambiguousFileOwnershipRemainsUnmatched() throws {
        let f = try FixtureContainer(); let path = try f.agent()
        let text = record("8.one", type: "agent (0x8)", parent: "", path: path.path, uid: Int(f.environment.uid)) + record("8.two", type: "agent (0x8)", parent: "", path: path.path, uid: Int(f.environment.uid))
        let files = BackgroundService(f.environment).scan().items
        let groups = BackgroundInventory.applications(files: files, snapshot: snapshot(text), uid: f.environment.uid, home: f.environment.home)
        #expect(groups.count == 3)
        #expect(groups.filter { !$0.registrations.isEmpty }.allSatisfy { $0.files.isEmpty })
        #expect(groups.first(where: { $0.registrations.isEmpty })?.files.count == 1)
    }
    @Test func sharedSystemHelperUsesCurrentUserParentWithoutRootDuplicates() {
        let text = record("2.example.app", type: "app (0x2)", parent: "", uid: -2) + app + record("16.example.helper", type: "legacy daemon (0x10010)", uid: -2)
        let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(text), uid: 501, home: home)
        #expect(groups.count == 1)
        #expect(groups.first?.id == "app:/Applications/Example App.app")
    }
    @Test func unknownDeveloperDoesNotMergeUnrelatedApps() {
        let text = record("Unknown Developer", type: "developer (0x20)", parent: "", name: "(null)") + record("8.one", type: "agent (0x8)", parent: "Unknown Developer") + record("8.two", type: "agent (0x8)", parent: "Unknown Developer")
        #expect(BackgroundInventory.applications(files: [], snapshot: snapshot(text), uid: 501, home: home).count == 2)
    }
    @Test func runtimeRequiresKnownUserServiceAndIsIndependentOfPermission() {
        let jobs = BackgroundInventory.parseJobs("PID\tStatus\tLabel\n123\t0\texample.agent\n-\t78\tother.agent\n")
        #expect(jobs == ["example.agent": true, "other.agent": false])
        let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(app + record("8.example.agent", type: "agent (0x8)", status: "[enabled, disallowed]"), jobs: jobs), uid: 501, home: home)
        #expect(groups.first?.runtime == .running)
        #expect(groups.first?.permission == .blocked)
        let daemon = BackgroundInventory.applications(files: [], snapshot: snapshot(app + record("16.example.agent", type: "daemon (0x10)", uid: -2), jobs: jobs), uid: 501, home: home)
        #expect(daemon.first?.runtime == .unknown)
        let systemState = snapshot(app + record("16.example.agent", type: "daemon (0x10)", uid: -2),
                                   jobs: jobs, systemJobs: ["example.agent": false])
        let systemRows = BackgroundInventory.applications(files: [], snapshot: systemState, uid: 501, home: home)
        #expect(systemRows.first?.runtime == .stopped)
    }
    @Test func systemJobDictionariesRequireEvidenceOfRuntime() {
        let states = BackgroundInventory.jobStates([
            ["Label": "running", "PID": 42],
            ["Label": "stopped", "LastExitStatus": 0],
            ["Label": "missing"],
            ["Label": "unexpected", "PID": "42", "LastExitStatus": 0]
        ])
        #expect(states == ["running": true, "stopped": false])
    }

    @Test func launchFileCanShowRuntimeBeforeSystemRegistrationsAreRead() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let configuration = try fixture.agent("example.runtime.plist", program: "/usr/bin/true")
        let files = BackgroundService(environment).scan().items
        let output = """
        gui/\(environment.uid)/example.runtime = {
        \tpath = \(configuration.path)
        \tstate = running
        \tpid = 134
        }
        """
        let result = ProcessResult(status: 0, output: output, error: "")
        let running = try #require(BackgroundInventory.launchFileRuntime(result, configurationPath: configuration.path, label: "example.runtime"))
        let inventory = BackgroundInventory.applications(
            files: files, snapshot: nil, uid: environment.uid, home: environment.home,
            fileJobStates: [configuration.path: running]
        )
        let application = try #require(inventory.first)
        #expect(application.runtime == .running)
        #expect(application.permission == .unknown && application.registrations.isEmpty)
    }

    @Test func launchFileRuntimeRequiresTheLoadedConfigurationPath() {
        let path = "/Library/LaunchDaemons/example.plist"
        let output = """
        system/example = {
        \tpath = \(path)
        \tstate = not running
        \tproperties = {
        \t\tpid = 134
        \t}
        }
        """
        let result = ProcessResult(status: 0, output: output, error: "")
        #expect(BackgroundInventory.launchFileRuntime(result, configurationPath: path, label: "example") == .stopped)
        #expect(BackgroundInventory.launchFileRuntime(
            result, configurationPath: "/Library/LaunchDaemons/other.plist", label: "example"
        ) == .pathMismatch)
        let unrecognized = ProcessResult(status: 0, output: "unrecognized output", error: "")
        #expect(BackgroundInventory.launchFileRuntime(unrecognized, configurationPath: path, label: "example") == nil)
    }

    @Test func serviceAbsenceIsDifferentFromAnUnavailableDomainOrMismatchedDiagnostic() {
        let path = "/Library/LaunchAgents/example.agent.plist"
        let absent = ProcessResult(status: 113, output: "", error: """
        Bad request.
        Could not find service "example.agent" in domain for user gui: 501
        """)
        let unavailable = ProcessResult(status: 112, output: "", error: """
        Bad request.
        Could not find domain for user gui: 501
        """)
        #expect(BackgroundInventory.launchFileRuntime(absent, configurationPath: path, label: "example.agent") == .notLoaded)
        #expect(BackgroundInventory.launchFileRuntime(absent, configurationPath: path, label: "other.agent") == nil)
        #expect(BackgroundInventory.launchFileRuntime(unavailable, configurationPath: path, label: "example.agent") == nil)
    }

    @Test func appJobEvidenceRequiresTheCurrentPIDAndAnApplicationJob() {
        let services = """
        \tservices = {
        \t\t 123 - \tapplication.org.example.app.12.13
        \t\t   - 0 \tapplication.org.example.old.14.15
        \t\t 234 - \torg.example.launch-agent
        \t}
        \tother = {
        \t\t 345 - \tapplication.org.example.unverified.16.17
        \t}
        """
        let jobs = BackgroundInventory.applicationJobLabels(services)
        #expect(jobs.map(\.label) == ["application.org.example.app.12.13"])
        #expect(jobs.map(\.pid) == [123])
        let launchProgram = "/Applications/Example.app/Contents/MacOS/Launcher"
        let output = """
        gui/501/application.org.example.app.12.13 = {
        \tpath = (submitted by runningboardd.42)
        \ttype = Submitted
        \tprogram = \(launchProgram)
        \tpid = 123
        \tproperties = abandon process group | app | has LWCR
        }
        """
        let result = ProcessResult(status: 0, output: output, error: "")
        #expect(BackgroundInventory.launchApplicationProgram(result, pid: 123) == launchProgram)
        #expect(BackgroundInventory.launchApplicationProgram(result, pid: 234) == nil)
        let agent = ProcessResult(status: 0, output: output.replacingOccurrences(of: "runningboardd", with: "smd"), error: "")
        #expect(BackgroundInventory.launchApplicationProgram(agent, pid: 123) == nil)
    }

    @Test func emptyLaunchConfigurationsStayDistinctFromUnreadableServicesAndResidues() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let agents = environment.backgroundRoots[0]
        let empty = agents.appendingPathComponent("empty.plist")
        let placeholder = agents.appendingPathComponent("placeholder.plist")
        let invalid = agents.appendingPathComponent("invalid.plist")
        try Data().write(to: empty)
        try PropertyListSerialization.data(fromPropertyList: [String: String](), format: .xml, options: 0).write(to: placeholder)
        try Data("invalid plist".utf8).write(to: invalid)

        let items = BackgroundInventory.applications(
            files: BackgroundService(environment).scan().items, snapshot: nil, uid: environment.uid, home: environment.home
        )
        for path in [empty.path, placeholder.path] {
            let row = try #require(items.first { $0.files.first?.path == path })
            #expect(row.files.first?.state == .emptyConfiguration && row.runtime == .noService)
            #expect(row.residue == nil)
        }
        #expect(items.first { $0.files.first?.path == invalid.path }?.runtime == .unknown)
    }

    @Test func runningAppKeepsItsLaunchItemStateSeparate() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let first = environment.home.appendingPathComponent("Applications/Example.app")
        let second = environment.home.appendingPathComponent("Applications/Other/Example.app")
        let firstProgram = try makeApp(at: first)
        let secondProgram = try makeApp(at: second)
        let helper = secondProgram.deletingLastPathComponent().appendingPathComponent("Helper")
        try FileManager.default.copyItem(at: secondProgram, to: helper)
        let firstAgent = try fixture.agent("org.example.first.plist", program: firstProgram.path)
        let secondAgent = try fixture.agent("org.example.second.plist", program: secondProgram.path)

        let rows = BackgroundInventory.applications(
            files: BackgroundService(environment).scan().items, snapshot: nil, uid: environment.uid, home: environment.home,
            fileJobStates: [firstAgent.path: .notLoaded, secondAgent.path: .notLoaded],
            runningExecutablePaths: Set([firstProgram, helper].map { $0.resolvingSymlinksInPath().path })
        )
        let running = try #require(rows.first { $0.application == first.path })
        let other = try #require(rows.first { $0.application == second.path })
        #expect(running.isApplicationRunning && running.runtime == .running)
        #expect(running.services.map(\.runtime) == [.notLoaded])
        #expect(!other.isApplicationRunning && other.runtime == .notLoaded)
    }

    @Test func appRuntimeRecognizesItsEmbeddedLoginItemAndRequiresItsActualExecutable() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let app = environment.home.appendingPathComponent("Applications/Example.app")
        _ = try makeApp(at: app)
        let helper = try makeApp(at: app.appendingPathComponent("Contents/Library/LoginItems/Helper.app"),
                                 identifier: "org.example.running-app.helper")
        let process = helper.deletingLastPathComponent().appendingPathComponent("UnrelatedExecutable")
        try FileManager.default.copyItem(at: helper, to: process)
        let registration = record("2.example.app", type: "app", parent: "", path: app.absoluteString, uid: Int(environment.uid))
        let state = snapshot(registration)

        let helperPath = helper.resolvingSymlinksInPath().path
        let observations: [(Set<String>?, BackgroundRuntime)] = [
            (nil, .unknown), ([process.resolvingSymlinksInPath().path], .notObserved), ([helperPath], .running)
        ]
        for (paths, runtime) in observations {
            let row = try #require(BackgroundInventory.applications(
                files: [], snapshot: state, uid: environment.uid, home: environment.home, runningExecutablePaths: paths
            ).first)
            #expect(row.runtime == runtime && !row.isApplicationRunning)
            #expect(row.runningLoginItems == (runtime == .running ? [helperPath] : []))
        }
    }

    @Test(arguments: [true, false])
    func aRegisteredHelperRunningOutsideItsAppRequiresAnExplicitOwner(childNamesParent: Bool) throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let path = environment.home.appendingPathComponent("Applications/Owner.app")
        let helper = environment.home.appendingPathComponent("Applications/Helper.app")
        let other = environment.home.appendingPathComponent("Applications/Other.app")
        let launcher = try makeApp(at: path, identifier: "org.example.owner")
        let helperExecutable = try makeApp(at: helper, identifier: "org.example.helper")
        let otherExecutable = try makeApp(at: other, identifier: "org.example.other")
        let file = try fixture.agent("org.example.owner.plist", program: launcher.path)
        let uid = Int(environment.uid)
        let owner = record("2.org.example.owner", type: "app", parent: "", path: path.absoluteString, uid: uid, bundle: "org.example.owner")
        let embedded = childNamesParent ? "" : "\nEmbedded Item Identifiers:\n #1: 2.org.example.helper\n"
        let child = record("2.org.example.helper", type: "app", parent: childNamesParent ? "2.org.example.owner" : "",
                           path: helper.absoluteString, uid: uid, bundle: "org.example.helper")
        let unrelated = record("2.org.example.other", type: "app", parent: "", path: other.absoluteString,
                               uid: uid, bundle: "org.example.other")
        let conflict = record("another.helper", type: "login item", parent: "2.org.example.owner",
                              path: helper.absoluteString, uid: uid, program: otherExecutable.path)
        let rows = BackgroundInventory.applications(
            files: BackgroundService(environment).scan().items, snapshot: snapshot(owner + embedded + child + unrelated + conflict),
            uid: environment.uid, home: environment.home, fileJobStates: [file.path: .notLoaded],
            runningExecutablePaths: Set([helperExecutable, otherExecutable].map { $0.resolvingSymlinksInPath().path })
        )
        let item = try #require(rows.first { $0.application == path.path })
        #expect(item.runtime == .running && item.mainProcessState == .notObserved)
        #expect(item.runningRegisteredHelpers.map(\.registration.identifier) == ["2.org.example.helper"])
        #expect(item.services.contains { $0.runtime == .notLoaded })
        #expect(item.files.map(\.path) == [file.path])
        #expect(rows.first { $0.application == helper.path }?.isApplicationRunning == true)
    }

    private func makeApp(at app: URL, identifier: String = "org.example.running-app") throws -> URL {
        let program = app.appendingPathComponent("Contents/MacOS/Example")
        try FileSafety.makeDirectory(program.deletingLastPathComponent())
        let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Example"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: program.path)
        return program
    }

    @Test func metadataRecordsKeepTheAppServiceStateVisible() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let appPath = environment.home.appendingPathComponent("Applications/Example.app")
        let file = try fixture.agent("example.service.plist", program: appPath.appendingPathComponent("Contents/MacOS/Helper").path)
        let report = BackgroundService(environment).scan()
        let owner = record("2.example.app", type: "app (0x2)", parent: "", path: appPath.absoluteString, uid: Int(environment.uid))
        let activity = record("8192.example.activity", uid: Int(environment.uid))

        for state in [BackgroundRuntime.stopped, .notLoaded] {
            let groups = BackgroundInventory.applications(
                files: report.items, snapshot: snapshot(owner + activity), uid: environment.uid, home: environment.home,
                fileJobStates: [file.path: state]
            )
            let item = try #require(groups.first)
            #expect(groups.count == 1 && item.registrations.contains { $0.identifier == "8192.example.activity" })
            #expect(item.runtime == state)
        }
    }
    @Test func missingChildTimeDoesNotBorrowParentTimeAndFutureTimeIsRejected() {
        for date in ["(null)", "2099-01-01 12:00:00+00:00"] {
            let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(app + record("8192.example.app", last: date)), uid: 501, home: home)
            #expect(groups.first?.lastActivity == nil)
        }
    }
    @Test func unknownReportFormatFailsClosed() throws {
        let f = try FixtureContainer()
        try Data("unexpected output".utf8).write(to: f.environment.home.appendingPathComponent("background-registrations.txt"))
        #expect(throws: (any Error).self) { _ = try BackgroundService(f.environment).systemSnapshot() }
    }
    @Test func authorizationFailuresAreDistinguishedWithoutGuessing() {
        let cases: [(String, BackgroundReadFailure)] = [
            ("Error Domain=NSOSStatusErrorDomain Code=-60006", .canceled),
            ("Error Domain=NSOSStatusErrorDomain Code=-60005", .denied),
            ("Error Domain=NSOSStatusErrorDomain Code=-60007", .interactionUnavailable),
            ("Error Domain=NSOSStatusErrorDomain Code=-600060", .queryFailed),
            ("authorization failed", .queryFailed), ("", .queryFailed)
        ]
        for (message, expected) in cases {
            #expect(BackgroundService.registrationFailure(ProcessResult(status: 1, output: "", error: message)) == expected)
        }
    }

    @Test func resetRequiresAConfirmedSystemResult() throws {
        let success = ProcessResult(status: 0, output: "", error: "sfltool[123] Database reset.")
        try BackgroundService.checkRegistrationReset(success)

        let failure = ProcessResult(status: 0, output: "", error: "sfltool[123] Error resetting the database: Code=-50")
        do {
            try BackgroundService.checkRegistrationReset(failure)
            Issue.record("The system reported a failure despite exiting successfully.")
        } catch let error as MaintenanceFailure {
            #expect(error.localizedDescription.contains("Code=-50"))
        }
        #expect(throws: MaintenanceFailure.self) {
            try BackgroundService.checkRegistrationReset(ProcessResult(status: 0, output: "", error: ""))
        }
    }

    @Test func resetHandlesCanceledAuthorizationAndUnavailablePrompt() throws {
        #expect(throws: CancellationError.self) {
            try BackgroundService.checkRegistrationReset(
                ProcessResult(status: 1, output: "", error: "Error obtaining right com.apple.auth.admin: Code=-60006")
            )
        }
        do {
            try BackgroundService.checkRegistrationReset(
                ProcessResult(status: 1, output: "", error: "Error obtaining right com.apple.auth.admin: Code=-60007")
            )
            Issue.record("The system could not present its authorization prompt.")
        } catch let error as MaintenanceFailure {
            #expect(error.localizedDescription == L10n.tr("授权窗口不可用"))
        }
    }

    @Test func legacyHelperAndItsLaunchConfigurationShareOneService() throws {
        let fixture = try FixtureContainer()
        let (bundle, configuration, helper) = try legacyService(fixture)
        let environment = fixture.environment
        let files = BackgroundService(environment).scan().items
        let local = BackgroundInventory.applications(files: files, snapshot: nil, uid: environment.uid, home: environment.home)
        let row = try #require(local.first)
        #expect(local.count == 1)
        #expect(row.application == bundle.path && row.name == "Legacy Example")
        #expect(row.services.count == 1)
        #expect(row.services.first?.kind == .daemon)
        #expect(Set(row.files.map(\.path)) == [configuration.path, helper.path])
        #expect(row.files.map(\.manageable) == [true, true])

        let text = record("2.example.legacy", type: "app", parent: "", status: "[disabled, allowed]",
                          path: bundle.absoluteString, uid: Int(environment.uid)) +
            record("16.example.helper", type: "legacy daemon", parent: "2.example.legacy",
                   path: configuration.absoluteString, uid: -2)
        let registered = BackgroundInventory.applications(files: files, snapshot: snapshot(text), uid: environment.uid, home: environment.home)
        #expect(registered.map(\.id) == [row.id])
        #expect(registered.first?.services.map(\.id) == row.services.map(\.id))
        #expect(registered.first?.files.count == 2)
        #expect(registered.first?.permission == .allowed)
    }

    @Test func aDeclarationWithoutAMatchingHelperDoesNotIdentifyTheOwner() throws {
        let fixture = try FixtureContainer()
        let (_, _, helper) = try legacyService(fixture)
        try Data("different helper".utf8).write(to: helper)
        let environment = fixture.environment
        let files = BackgroundService(environment).scan().items
        let rows = BackgroundInventory.applications(files: files, snapshot: nil, uid: environment.uid, home: environment.home)
        #expect(rows.count == 1 && rows.first?.services.count == 1)
        #expect(rows.first?.files.count == 2)
        #expect(rows.first?.application == nil)
    }

    @Test func aBundledHelperSharesTheLaunchDaemonAndItsAppsRecords() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let label = "com.example.service"
        let helper = environment.library.appendingPathComponent("PrivilegedHelperTools/\(label).bundle")
        let executable = helper.appendingPathComponent("Contents/MacOS/example-service")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("synthetic helper".utf8).write(to: executable)
        let configuration = environment.library.appendingPathComponent("LaunchDaemons/\(label).plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": label, "ProgramArguments": [executable.path]],
                                           format: .xml, options: 0).write(to: configuration)
        let service = BackgroundService(environment)

        let localRows = BackgroundInventory.applications(files: service.scan().items, snapshot: nil, uid: environment.uid, home: environment.home)
        let local = try #require(localRows.first)
        #expect(localRows.count == 1)
        #expect(Set(local.files.map(\.path)) == [configuration.path, helper.path])
        #expect(local.files.first { $0.path == helper.path }?.manageable == false)

        let application = environment.home.appendingPathComponent("Applications/Example.app")
        try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
        let appID = "2.example.app"
        let daemonID = "16." + label
        let activityID = "8192.example.app"
        let records = record(appID, type: "app", parent: "", path: application.absoluteString, uid: Int(environment.uid))
            + record(daemonID, type: "legacy daemon", parent: appID, path: configuration.absoluteString, uid: -2)
            + record(activityID, parent: appID, uid: Int(environment.uid))
        let rows = BackgroundInventory.applications(
            files: service.scan().items, snapshot: snapshot(records, systemJobs: [label: true]),
            uid: environment.uid, home: environment.home
        )
        let item = try #require(rows.first)
        #expect(rows.count == 1 && item.application == application.path)
        #expect(item.services.first(where: { $0.kind == .daemon })?.files.count == 2)
        #expect(Set(item.registrations.map(\.identifier)) == [appID, daemonID, activityID])
        #expect(item.permission == .allowed && item.runtime == .running && item.residue == nil)

        let secondary = executable.deletingLastPathComponent().appendingPathComponent("secondary-service")
        try Data("second synthetic helper".utf8).write(to: secondary)
        _ = try fixture.agent("com.example.secondary.plist", program: secondary.path)
        let ambiguous = BackgroundInventory.applications(files: service.scan().items, snapshot: nil, uid: environment.uid, home: environment.home)
        #expect(ambiguous.count == 3 && ambiguous.allSatisfy { $0.files.count == 1 })
    }

    @Test func sameLabelInDifferentDomainsRemainsTwoServices() throws {
        let fixture = try FixtureContainer()
        let environment = fixture.environment
        let (_, _, helper) = try legacyService(fixture)
        _ = try fixture.agent("example.helper.plist", program: helper.path)
        let files = BackgroundService(environment).scan().items
        let rows = BackgroundInventory.applications(files: files, snapshot: nil, uid: environment.uid, home: environment.home)
        let services = rows.flatMap(\.services)
        #expect(services.filter { $0.name == "example.helper" }.count == 3)
        #expect(Set(services.map(\.kind)) == [.agent, .daemon, .helper])
        #expect(Set(services.flatMap(\.files).map(\.id)).count == files.count)
        #expect(services.flatMap(\.files).count == files.count)
    }

    @Test func bundleOnlyServiceAndUnrecognizedRecordsRemainReadable() {
        let bundleService = record("8.example.embedded", type: "agent", path: "Contents/Library/LaunchAgents/example.plist")
        let unknownService = record("future", type: "new service (0x100000)")
        let state = snapshot(app + bundleService + unknownService)
        let groups = BackgroundInventory.applications(files: [], snapshot: state, uid: 501, home: home)
        #expect(groups.count == 1)
        #expect(groups.first?.services.first?.kind == .agent)
        #expect(groups.first?.files.isEmpty == true)
        #expect(BackgroundInventory.relevant(state.registrations, uid: 501).last?.categoryTitle == "new service (0x100000)")
    }

    @Test func currentUserDeveloperRegistrationAppearsAsItsOwnItem() {
        let identifier = "org.example.developer"
        let current = record(identifier, type: "developer", parent: "", status: "[disabled, allowed, not notified] (0x2)",
                             last: "(null)", name: "Example Developer")
        let shared = record(identifier, type: "developer", parent: "", uid: -2, name: "Example Developer")
        let state = snapshot(current + shared + app + record("8192.example.app", name: "Example Developer"))
        let rows = BackgroundInventory.applications(files: [], snapshot: state, uid: 501, home: home)
        let developer = rows.first { $0.services.first?.kind == .developer }
        #expect(rows.count == 2)
        #expect(developer?.name == "Example Developer")
        #expect(developer?.application == nil)
        #expect(developer?.permission == .blocked)
        #expect(developer?.hasBackgroundPermissionRecords == true)
        #expect(developer?.runtime == .noService)
        #expect(developer?.lastActivity == nil)
        #expect(developer?.services.first?.registrations.first?.registeredEnabled == false)
        #expect(Set(developer?.registrations.compactMap(\.uid) ?? []) == [501, -2])
    }

    @Test func systemAndSharedDeveloperRecordsFormOneItemPerIdentity() {
        let names = ["Adobe Creative Cloud", "Microsoft Office Licensing"]
        let text = names.map { name in
            record(name, type: "developer", parent: "", uid: -2, name: name)
                + record(name, type: "developer", parent: "", uid: 0, name: name)
        }.joined()
        let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(text), uid: 501, home: home)
        #expect(groups.map(\.name) == names)
        #expect(groups.allSatisfy { $0.permission == .unknown && $0.services.isEmpty })
        #expect(groups.allSatisfy { Set($0.registrations.compactMap(\.uid)) == [-2, 0] })
    }

    @Test func sameDeveloperNamesWithDifferentIdentifiersStaySeparate() {
        let first = record("first-team", type: "developer", parent: "", uid: 0, name: "Same Name")
        let second = record("second-team", type: "developer", parent: "", uid: -2, name: "Same Name")
        let groups = BackgroundInventory.applications(files: [], snapshot: snapshot(first + second), uid: 501, home: home)
        #expect(groups.count == 2 && groups.allSatisfy { $0.registrations.count == 1 })
    }

    @Test func namelessRecordsShowTheirFileOrIdentifierAndExposeTheRecordUUID() throws {
        let uuid = "0DDB530A-6125-4983-A70E-F2121A28CACE"
        let text = record("", type: "app extension", parent: "", path: "file:///Applications/Example.app/Contents/PlugIns/Example.appex",
                          name: "(null)").replacingOccurrences(of: "UUID: \n", with: "UUID: \(uuid)\n")
        let item = try #require(BackgroundInventory.parse(text).first)
        #expect(item.displayTitle == "Example.appex")
        #expect(item.recordUUID == uuid)
        let identifierOnly = try #require(BackgroundInventory.parse(record("128.example", type: "app extension", parent: "", name: "(null)")).first)
        #expect(identifierOnly.displayTitle == "128.example" && identifierOnly.recordUUID == nil)
    }

    @Test func disabledAppRemainsVisibleWithOnlyAnOpenAtLoginRegistration() throws {
        let blocked = record("2.example.blocked", type: "app (0x2)", parent: "",
                             status: "[disabled, disallowed, not notified] (0)", path: "file:///Applications/Example.app")
        let login = record("example.login", type: "login item", parent: "2.example.blocked")
        let rows = BackgroundInventory.applications(files: [], snapshot: snapshot(blocked + login), uid: 501, home: home)
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(row.permission == .blocked)
        #expect(row.services.map(\.kind).contains(.loginItem))
        #expect(row.lastActivity == nil)
        #expect(row.runtime == .noService)
    }

    private func legacyService(_ fixture: FixtureContainer) throws -> (URL, URL, URL) {
        let environment = fixture.environment
        let label = "example.helper"
        let bundle = environment.home.appendingPathComponent("Applications/Legacy Example.app")
        let contents = bundle.appendingPathComponent("Contents")
        let embedded = contents.appendingPathComponent("Library/LaunchServices").appendingPathComponent(label)
        try FileManager.default.createDirectory(at: embedded.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "example.legacy", "CFBundleName": "Legacy Example", "CFBundlePackageType": "APPL",
            "SMPrivilegedExecutables": [label: "identifier \"example.helper\""]
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let helper = environment.library.appendingPathComponent("PrivilegedHelperTools").appendingPathComponent(label)
        let bytes = Data("test helper".utf8)
        try bytes.write(to: embedded)
        try bytes.write(to: helper)
        let configuration = environment.library.appendingPathComponent("LaunchDaemons").appendingPathComponent(label + ".plist")
        try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": helper.path], format: .xml, options: 0)
            .write(to: configuration)
        return (bundle, configuration, helper)
    }
}
