import CoreWLAN
import Foundation
import Testing
import TestFixtures
@testable import MacPrefCore

@Suite("Saved Wi-Fi networks")
struct WiFiServiceTests {
    private func network(_ name: String = "Example", interface: String = "en0", security: CWSecurity = .wpa2Personal, autoJoin: Bool? = true, managed: Bool = false, supported: Bool = true, current: Bool = false) -> SavedWiFiNetwork {
        SavedWiFiNetwork(interfaceName: interface, ssid: Data(name.utf8), name: name, security: security.rawValue, autoJoin: autoJoin, supportsAutoJoin: supported, managed: managed, isCurrent: current)
    }

    @Test func inventoryIncludesDisabledAndUnavailableNetworksAndSortsCurrentFirst() throws {
        let backend = MemoryWiFiBackend([network("Zulu", current: true), network("Bravo", autoJoin: false), network("Alpha", autoJoin: nil, supported: false)])
        let snapshot = try WiFiService(backend: backend).snapshot()
        #expect(snapshot.networks.map(\.name) == ["Zulu", "Alpha", "Bravo"])
        #expect(snapshot.networks[1].autoJoin == nil)
        #expect(snapshot.networks[2].autoJoin == false)
        #expect(backend.applied == 0)
    }

    @Test func identityUsesSSIDBytesSecurityAndInterfaceRatherThanDisplayName() {
        let base = network("Shared")
        let variants = [base, network("Shared", interface: "en1"), network("Shared", security: .wpa3Personal)]
        #expect(Set(variants.map(\.id)).count == 3)
        let renamed = SavedWiFiNetwork(interfaceName: base.interfaceName, ssid: base.ssid, name: "Different display name", security: base.security, autoJoin: true)
        #expect(renamed.id == base.id)
        let binary = SavedWiFiNetwork(interfaceName: "en0", ssid: Data([0xff, 0xfe]), name: "Binary", security: 4, autoJoin: true)
        #expect(binary.canChangeAutoJoin)
        #expect(binary.id != base.id)
    }

    @Test func singleChangePreservesSameNameOnOtherInterfaceAndSecurityType() throws {
        let target = network("Shared")
        let others = [network("Shared", interface: "en1"), network("Shared", security: .wpa3Personal), network("Other", autoJoin: false)]
        let backend = MemoryWiFiBackend([target] + others)
        let edit = try WiFiService(backend: backend).setAutoJoin([target], enabled: false)
        #expect(edit.warnings.isEmpty)
        let after = try #require(edit.snapshot)
        #expect(after.networks.first { $0.id == target.id }?.autoJoin == false)
        #expect(others.allSatisfy { other in after.networks.first { $0.id == other.id } == other })
        #expect(backend.applied == 1)
    }

    @Test func staleMissingAndDuplicateNetworksNeverReachWrite() {
        let target = network()
        for values in [[network(autoJoin: false)], [], [target, target]] {
            let backend = MemoryWiFiBackend(values)
            #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: backend).setAutoJoin([target], enabled: false) }
            #expect(backend.applied == 0)
        }
    }

    @Test func managedUnknownUnsupportedAndInvalidSSIDAreReadOnly() {
        let unknownID = SavedWiFiNetwork(interfaceName: "en0", ssid: Data(), name: "Unknown", security: 4, autoJoin: true, unidentifiedIndex: 0)
        let tooLong = SavedWiFiNetwork(interfaceName: "en0", ssid: Data(repeating: 65, count: 33), name: "Long", security: 4, autoJoin: true)
        let values = [network(managed: true), network(autoJoin: nil), network(supported: false), unknownID, tooLong]
        for value in values {
            #expect(!value.canChangeAutoJoin)
            let backend = MemoryWiFiBackend([value])
            #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: backend).setAutoJoin([value], enabled: false) }
            #expect(backend.applied == 0)
        }
    }

    @Test func unchangedValueDoesNotRequestWrite() throws {
        let target = network()
        let backend = MemoryWiFiBackend([target])
        #expect(try WiFiService(backend: backend).setAutoJoin([target], enabled: true).snapshot?.networks == [target])
        #expect(backend.applied == 0)
    }

    @Test func deniedWriteAndReadFailuresPropagate() {
        let target = network()
        let denied = MemoryWiFiBackend([target]); denied.denyWrite = true
        #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: denied).setAutoJoin([target], enabled: false) }
        #expect(denied.value.networks == [target])
        let unreadable = MemoryWiFiBackend([target]); unreadable.denyRead = true
        #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: unreadable).snapshot() }
        #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: unreadable).setAutoJoin([target], enabled: false) }
        #expect(unreadable.applied == 0)
    }

    @Test func unverifiedWriteCannotReportSuccess() throws {
        let target = network()
        for disappear in [false, true] {
            let backend = MemoryWiFiBackend([target]); backend.ignoreWrite = !disappear; backend.disappearAfterWrite = disappear
            let edit = try WiFiService(backend: backend).setAutoJoin([target], enabled: false)
            #expect(!edit.warnings.isEmpty && edit.changed.isEmpty)
            #expect(backend.applied == 1)
        }
        let backend = MemoryWiFiBackend([target]); backend.denyReadAfterWrite = true
        let edit = try WiFiService(backend: backend).setAutoJoin([target], enabled: false)
        #expect(!edit.warnings.isEmpty && edit.changed.isEmpty && edit.snapshot == nil)
        #expect(backend.applied == 1)
    }

    @Test func emptyInventoryAndPoweredOffInterfaceRemainDistinct() throws {
        let backend = MemoryWiFiBackend([])
        let empty = try WiFiService(backend: backend).snapshot()
        #expect(empty.interfaces.count == 1)
        backend.value = WiFiSnapshot(networks: [network()], interfaces: [WiFiInterfaceStatus(name: "en0", powerOn: false)])
        let off = try WiFiService(backend: backend).snapshot()
        #expect(off.interfaces.first?.powerOn == false)
        #expect(off.networks.count == 1)
        backend.value = WiFiSnapshot(networks: [], interfaces: [])
        #expect(try WiFiService(backend: backend).snapshot().interfaces.isEmpty)
    }

    @Test func redactedIdentitiesAreNotAnEmptyInventoryOrEditableTargets() throws {
        let hidden = SavedWiFiNetwork(interfaceName: "en0", ssid: Data(), name: "Hidden by macOS", security: 4, autoJoin: true, unidentifiedIndex: 0)
        let backend = MemoryWiFiBackend([hidden])
        let snapshot = try WiFiService(backend: backend).snapshot()
        #expect(snapshot.networks.count == 1)
        #expect(snapshot.networkIdentitiesUnavailable)
        #expect(!snapshot.networks[0].canChangeAutoJoin)
        #expect(!WiFiSnapshot(networks: [], interfaces: []).networkIdentitiesUnavailable)
        #expect(!WiFiSnapshot(networks: [hidden, network()], interfaces: []).networkIdentitiesUnavailable)
    }

    @Test func unknownSecurityDoesNotAppearAsAnOpenNetwork() {
        #expect(network(security: .none).securityTitle == L10n.tr("开放网络"))
        let unknown = SavedWiFiNetwork(interfaceName: "en0", ssid: Data("Unknown".utf8), name: "Unknown", security: -1, autoJoin: true)
        #expect(unknown.securityTitle == L10n.tr("安全类型未知"))
        #expect(unknown.securityTitle != network(security: .none).securityTitle)
    }

    @Test func fixtureRoundTripPersistsOnlyTheSelectedNetwork() throws {
        let fixture = try FixtureContainer()
        try fixture.wifiNetworks()
        let service = WiFiService(fixture.environment)
        let before = try service.snapshot()
        let target = try #require(before.networks.first { $0.name == "Travel Hotspot" })
        let edit = try service.setAutoJoin([target], enabled: true)
        #expect(edit.warnings.isEmpty)
        let after = try #require(edit.snapshot)
        #expect(after.networks.first { $0.id == target.id }?.autoJoin == true)
        #expect(after.networks.filter { $0.id != target.id } == before.networks.filter { $0.id != target.id })
        #expect(try WiFiService(fixture.environment).snapshot().networks == after.networks)
        let restored = try service.undoAutoJoin(edit.changed)
        #expect(restored.warnings.isEmpty && restored.snapshot?.networks == before.networks)
    }

    @Test func removalMatchesOnlyTheSelectedProfileAndDoesNotRequireAutoJoinSupport() throws {
        let target = network("Shared", autoJoin: nil, supported: false)
        let others = [network("Shared", interface: "en1"), network("Shared", security: .wpa3Personal), network("Other")]
        let backend = MemoryWiFiBackend([target] + others)
        let service = WiFiService(backend: backend)
        #expect(target.canRemoveFromList && !target.canChangeAutoJoin)
        let edit = try service.removeSavedNetwork(target)
        #expect(Set(edit.snapshot?.networks.map(\.id) ?? []) == Set(others.map(\.id)))
        #expect(edit.changed.isEmpty && edit.warnings.isEmpty)
        #expect(backend.value.networks == others && backend.applied == 1)
    }

    @Test func removalRejectsMissingDuplicateAndManagedProfilesBeforeAuthorization() {
        let target = network()
        let managed = network(managed: true)
        let unknown = SavedWiFiNetwork(interfaceName: "en0", ssid: target.ssid, name: target.name, security: target.security, autoJoin: true, managed: nil)
        let redacted = SavedWiFiNetwork(interfaceName: "en0", ssid: Data(), name: "Hidden", security: target.security, autoJoin: true, unidentifiedIndex: 0)
        for (requested, stored) in [(target, []), (target, [target, target]), (target, [managed]), (unknown, [unknown]), (redacted, [redacted])] {
            let backend = MemoryWiFiBackend(stored)
            #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: backend).removeSavedNetwork(requested) }
            #expect(backend.authorizations == 0 && backend.applied == 0)
        }
    }

    @Test func removalReadsBackTheChangeAndPersistsAcrossServiceInstances() throws {
        let fixture = try FixtureContainer()
        try fixture.wifiNetworks()
        let service = WiFiService(fixture.environment)
        let before = try service.snapshot()
        let target = try #require(before.networks.first { $0.name == "Travel Hotspot" })
        let after = try #require(try service.removeSavedNetwork(target).snapshot)
        #expect(after.networks == before.networks.filter { $0.id != target.id })
        #expect(try WiFiService(fixture.environment).snapshot().networks == after.networks)

        let backend = MemoryWiFiBackend([target])
        backend.ignoreWrite = true
        #expect(throws: MaintenanceFailure.self) { try WiFiService(backend: backend).removeSavedNetwork(target) }
        #expect(backend.value.networks == [target] && backend.applied == 1)
    }

    @Test func removalValidatesTheWholeBatchThenCommitsOncePerInterface() throws {
        let a = network("Same"), b = network("Legacy", autoJoin: nil, supported: false)
        let c = network("Same", interface: "en1")
        let keep = network("Same", security: .wpa3Personal)
        let backend = MemoryWiFiBackend([a, b, c, keep])
        backend.value = WiFiSnapshot(networks: backend.value.networks,
                                     interfaces: ["en0", "en1"].map { WiFiInterfaceStatus(name: $0, powerOn: true) })
        let service = WiFiService(backend: backend)
        #expect(throws: MaintenanceFailure.self) { try service.removeSavedNetworks([a, a]) }
        #expect(throws: MaintenanceFailure.self) { try service.removeSavedNetworks([a, network("Missing", interface: "en1")]) }
        #expect(backend.authorizations == 0 && backend.applied == 0)
        backend.failingInterface = "en1"
        let edit = try service.removeSavedNetworks([c, b, a])
        #expect(backend.authorizations == 1 && backend.applied == 1)
        #expect(edit.removedIDs == [a.id, b.id])
        #expect(!edit.warnings.isEmpty && backend.value.networks == [c, keep])
    }

    @Test func fixtureRejectsLinksAndMalformedDataInsteadOfShowingEmpty() throws {
        let fixture = try FixtureContainer()
        let url = fixture.environment.home.appendingPathComponent("wifi-networks.json")
        try Data("not JSON".utf8).write(to: url)
        #expect(throws: (any Error).self) { try WiFiService(fixture.environment).snapshot() }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: fixture.environment.home.appendingPathComponent(".macpref-fixture"))
        #expect(throws: MaintenanceFailure.self) { try WiFiService(fixture.environment).snapshot() }
    }

    @Test func coreWLANEditorCopiesOnlyTargetAndPreservesConfiguration() throws {
        // Synthetic CoreWLAN objects only: never commit to a real interface.
        func profile(_ name: String, security: CWSecurity = .wpa2Personal) throws -> CWMutableNetworkProfile {
            let value = CWMutableNetworkProfile()
            value.ssidData = Data(name.utf8); value.security = security
            try WiFiProfileAccess.setAutoJoin(true, on: value)
            return value
        }
        let target = try profile("Shared"), third = try profile("Third", security: .none), other = try profile("Other")
        let configuration = CWMutableConfiguration()
        configuration.networkProfiles = NSOrderedSet(array: [other, target, third])
        configuration.requireAdministratorForAssociation = true
        configuration.requireAdministratorForPower = true
        configuration.rememberJoinedNetworks = false
        let network = WiFiProfileAccess.network(target, interface: "en0", currentSSID: nil, index: 1)
        #expect(network.canChangeAutoJoin)
        let edited = try WiFiProfileAccess.editing(configuration, interface: "en0", changes: [WiFiAutoJoinChange(network: network, enabled: false)])
        let profiles = try #require(edited.networkProfiles.array as? [CWNetworkProfile])
        try #require(profiles.count == 3)
        #expect(profiles.map(\.ssidData) == [other.ssidData, target.ssidData, third.ssidData])
        #expect(profiles.map(\.security) == [other.security, target.security, third.security])
        #expect(WiFiProfileAccess.autoJoin(profiles[0]) == true)
        #expect(WiFiProfileAccess.autoJoin(profiles[1]) == false)
        #expect(WiFiProfileAccess.autoJoin(profiles[2]) == true)
        #expect(WiFiProfileAccess.autoJoin(target) == true)
        #expect(profiles[0] === other && profiles[2] === third && profiles[1] !== target)
        #expect(edited.requireAdministratorForAssociation && edited.requireAdministratorForPower)
        #expect(!edited.rememberJoinedNetworks)
        let thirdNetwork = WiFiProfileAccess.network(third, interface: "en0", currentSSID: nil, index: 2)
        let batch = try WiFiProfileAccess.editing(configuration, interface: "en0", changes: [network, thirdNetwork].map { WiFiAutoJoinChange(network: $0, enabled: false) })
        let batchProfiles = try #require(batch.networkProfiles.array as? [CWNetworkProfile])
        #expect(batchProfiles.map(WiFiProfileAccess.autoJoin) == [true, false, false])
        #expect(batchProfiles.map(\.ssidData) == profiles.map(\.ssidData))
        #expect(batchProfiles.first === other)
        #expect(WiFiProfileAccess.autoJoin(target) == true && WiFiProfileAccess.autoJoin(third) == true)
    }

    @Test func editorRejectsChangesSinceLastRead() throws {
        let profile = CWMutableNetworkProfile(); profile.ssidData = Data("Example".utf8); profile.security = .wpa2Personal
        try WiFiProfileAccess.setAutoJoin(true, on: profile)
        let previous = WiFiProfileAccess.network(profile, interface: "en0", currentSSID: nil, index: 0)
        let configuration = CWMutableConfiguration(); configuration.networkProfiles = NSOrderedSet(object: profile)
        try WiFiProfileAccess.setAutoJoin(false, on: profile)
        #expect(throws: MaintenanceFailure.self) { try WiFiProfileAccess.editing(configuration, interface: "en0", changes: [WiFiAutoJoinChange(network: previous, enabled: false)]) }
    }

    @Test func coreWLANRemovalPreservesOtherProfilesAndInterfaceSettings() throws {
        let first = CWMutableNetworkProfile(), target = CWMutableNetworkProfile(), last = CWMutableNetworkProfile()
        first.ssidData = Data("First".utf8)
        target.ssidData = Data("Target".utf8)
        last.ssidData = Data("Last".utf8)
        let configuration = CWMutableConfiguration()
        configuration.networkProfiles = NSOrderedSet(array: [first, target, last])
        configuration.rememberJoinedNetworks = false
        configuration.requireAdministratorForPower = true
        let saved = WiFiProfileAccess.network(target, interface: "en0", currentSSID: nil, index: 1)

        let edited = try WiFiProfileAccess.removing([saved], from: configuration)
        #expect(edited.networkProfiles.array as? [CWNetworkProfile] == [first, last])
        #expect(configuration.networkProfiles.count == 3)
        #expect(!edited.rememberJoinedNetworks && edited.requireAdministratorForPower)
        configuration.networkProfiles = NSOrderedSet(object: target)
        #expect(try WiFiProfileAccess.removing([saved], from: configuration).networkProfiles.count == 0)
    }

    @Test func batchUsesOneAuthorizationAndOneCommitPerInterfaceAndUndoesOnlyActualChanges() throws {
        let first = network("Lobby"), second = network("Hotel"), third = network("Lobby", interface: "en1")
        let alreadyOff = network("Cafe", autoJoin: false), other = network("Office", managed: true)
        let originals = [first, second, third, alreadyOff, other]
        let backend = MemoryWiFiBackend(originals), service = WiFiService(backend: backend)
        let edit = try service.setAutoJoin([first, second, third, alreadyOff], enabled: false)
        #expect(edit.warnings.isEmpty)
        #expect(Set(edit.changed.map(\.id)) == Set([first.id, second.id, third.id]))
        #expect(backend.authorizations == 1 && backend.applied == 2)
        #expect(backend.value.networks.last == other)
        let undo = try service.undoAutoJoin(edit.changed)
        #expect(undo.changed.count == 3 && undo.warnings.isEmpty)
        #expect(backend.authorizations == 2 && backend.applied == 4)
        #expect(backend.value.networks == originals)
    }

    @Test func invalidBatchFailsBeforeAuthorizationOrMutation() throws {
        let target = network(), other = network("Other"), managed = network("Managed", managed: true)
        let backend = MemoryWiFiBackend([target, other, managed])
        let service = WiFiService(backend: backend)
        for request in [[target, target], [target, network("Missing")], [target, network("Other", autoJoin: false)], [target, managed]] {
            #expect(throws: MaintenanceFailure.self) { try service.setAutoJoin(request, enabled: false) }
        }
        #expect(try service.setAutoJoin([target, other], enabled: true).changed.isEmpty)
        #expect(backend.authorizations == 0 && backend.applied == 0)
    }

    @Test func undoSkipsExternallyChangedAndRemovedProfilesAndRestoresOtherTargets() throws {
        let first = network("First"), second = network("Second"), third = network("Third")
        let backend = MemoryWiFiBackend([first, second, third]), service = WiFiService(backend: backend)
        let edit = try service.setAutoJoin([first, second, third], enabled: false)
        backend.value.networks[0].autoJoin = true
        backend.value.networks.removeLast()
        let undo = try service.undoAutoJoin(edit.changed)
        #expect(undo.changed.map(\.id) == [second.id])
        #expect(undo.skippedUndoIDs == [first.id, third.id])
        #expect(undo.warnings.count == 2)
        #expect(backend.value.networks == [first, second])
    }

    @Test func partialCommitKeepsUndoForVerifiedInterfacesOnly() throws {
        let first = network("First"), second = network("Second", interface: "en1"), third = network("Third", interface: "en2")
        let backend = MemoryWiFiBackend([first, second, third]), service = WiFiService(backend: backend)
        backend.failingInterface = "en1"
        let edit = try service.setAutoJoin([third, second, first], enabled: false)
        #expect(edit.changed.map(\.id) == [first.id])
        #expect(edit.warnings.count == 1 && backend.applied == 1)
        #expect(backend.value.networks.map(\.autoJoin) == [false, true, true])
        #expect(try service.undoAutoJoin(edit.changed).warnings.isEmpty)
        #expect(backend.value.networks == [first, second, third])
    }

    @Test func partialReadbackCreatesUndoOnlyForMatchingTargets() throws {
        let first = network("First"), second = network("Second")
        let backend = MemoryWiFiBackend([first, second])
        backend.ignoreID = second.id
        let edit = try WiFiService(backend: backend).setAutoJoin([first, second], enabled: false)
        #expect(edit.changed.map(\.id) == [first.id] && edit.warnings.count == 1)
        #expect(edit.warnings.first?.contains(second.name) == true)
    }

    @Test func fixtureBatchCanBeUndoneAfterCreatingAnotherService() throws {
        let fixture = try FixtureContainer()
        try fixture.wifiNetworks()
        let service = WiFiService(fixture.environment), before = try service.snapshot()
        let targets = before.networks.filter { $0.canChangeAutoJoin && $0.autoJoin == false }
        try #require(targets.count >= 2)
        let edit = try service.setAutoJoin(targets, enabled: true)
        #expect(edit.changed.count == targets.count && edit.warnings.isEmpty)
        let undo = try WiFiService(fixture.environment).undoAutoJoin(edit.changed)
        #expect(undo.warnings.isEmpty && undo.snapshot?.networks == before.networks)
    }
}

private final class MemoryWiFiBackend: WiFiBackend {
    var value: WiFiSnapshot
    var applied = 0
    var authorizations = 0
    var failingInterface: String?, ignoreID: String?
    var denyRead = false, denyWrite = false, ignoreWrite = false, disappearAfterWrite = false, denyReadAfterWrite = false
    init(_ networks: [SavedWiFiNetwork]) { value = WiFiSnapshot(networks: networks, interfaces: [WiFiInterfaceStatus(name: "en0", powerOn: true)]) }
    func read() throws -> WiFiSnapshot {
        if denyRead || (denyReadAfterWrite && applied > 0) { throw MaintenanceFailure("Read denied") }
        return value
    }
    func authorizedWriter() throws -> ([WiFiAutoJoinChange]) throws -> Void {
        authorizations += 1
        if denyWrite { throw MaintenanceFailure("Write denied") }
        return { [self] changes in
            if let failingInterface, changes.first?.network.interfaceName == failingInterface { throw MaintenanceFailure("Write failed") }
            applied += 1
            if disappearAfterWrite { value.networks.removeAll(); return }
            for change in changes where !ignoreWrite && change.network.id != ignoreID {
                if let index = value.networks.firstIndex(where: { $0.id == change.network.id }) { value.networks[index].autoJoin = change.enabled }
            }
        }
    }
    func authorizedRemover() throws -> ([SavedWiFiNetwork]) throws -> Void {
        authorizations += 1
        if denyWrite { throw MaintenanceFailure("Write denied") }
        return { [self] targets in
            if let failingInterface, targets.first?.interfaceName == failingInterface { throw MaintenanceFailure("Write failed") }
            applied += 1
            let ids = Set(targets.map(\.id))
            if !ignoreWrite { value.networks.removeAll { ids.contains($0.id) && $0.id != ignoreID } }
        }
    }
}
