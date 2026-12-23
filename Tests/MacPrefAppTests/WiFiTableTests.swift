import AppKit
import MacPrefCore
import SwiftUI
import TestFixtures
import Testing
@testable import MacPrefApp

@MainActor
@Test func autoJoinCellLaysOutWithoutItsPage() async throws {
    let fixture = try FixtureContainer()
    try fixture.wifiNetworks()
    let model = AppState(previewEnvironment: fixture.environment)
    await model.loadWiFi()
    let editable = model.wifiSnapshot?.networks.first(where: \.canChangeAutoJoin)
    let network = try #require(editable)

    let host = NSHostingView(rootView: WiFiAutoJoinCell(model: model, network: network))
    let size = host.fittingSize
    #expect(size.width > 0 && size.height > 0)
}

@MainActor
@Test func wifiChangesUpdateTheListWithoutAnAlert() async throws {
    let fixture = try FixtureContainer()
    try fixture.wifiNetworks()
    let model = AppState(previewEnvironment: fixture.environment)
    await model.loadWiFi()
    let before = try #require(model.wifiSnapshot?.networks)
    let target = try #require(before.first { $0.name == "Travel Hotspot" })

    model.setWiFiAutoJoin([target], enabled: true)
    #expect(model.busy && model.maintenanceArea == nil)
    await waitForWiFiChange(model)
    #expect(model.actionIssue == nil)
    let updated = try #require(model.wifiSnapshot?.networks.first { $0.id == target.id })
    #expect(updated.autoJoin == true)
    #expect(model.lastWiFiChanges == [updated])

    model.undoWiFiAutoJoin()
    await waitForWiFiChange(model)
    #expect(model.actionIssue == nil)
    #expect(model.wifiSnapshot?.networks == before && model.lastWiFiChanges.isEmpty)

    model.setWiFiAutoJoin([target], enabled: true)
    await waitForWiFiChange(model)
    model.selectedWiFiIDs.insert(target.id)
    model.requestWiFiRemoval([updated])
    let confirmation = try #require(model.confirmation)
    #expect(try WiFiService(fixture.environment).snapshot().networks.contains { $0.id == target.id })
    model.execute(confirmation)
    await waitForWiFiChange(model)
    #expect(model.actionIssue == nil)
    #expect(model.confirmation == nil && model.lastWiFiChanges.isEmpty && model.selectedWiFiIDs.isEmpty)
    #expect(model.wifiSnapshot?.networks == before.filter { $0.id != target.id })
}

@MainActor
@Test func removalRequiresItsOwnInstalledModule() async throws {
    let fixture = try FixtureContainer()
    try fixture.wifiNetworks()
    let model = AppState(previewEnvironment: fixture.environment)
    await model.loadWiFi()
    let target = try #require(model.wifiSnapshot?.networks.first { $0.name == "Travel Hotspot" })
    model.changeModule(.wifiRemoval, installing: false, expected: model.modules.installed)

    model.requestWiFiRemoval([target])
    #expect(model.confirmation == nil && model.has(.wifiAutoJoin))
    model.execute(.removeWiFi([target]))
    #expect(!model.busy)
    #expect(try WiFiService(fixture.environment).snapshot().networks.contains(target))
}

@MainActor
@Test func removingCheckedNetworksIsIndependentOfAutoJoinAndFocus() async throws {
    let fixture = try FixtureContainer()
    try fixture.wifiNetworks()
    let model = AppState(previewEnvironment: fixture.environment)
    await model.loadWiFi()
    model.changeModule(.wifiAutoJoin, installing: false, expected: model.modules.installed)
    let before = try #require(model.wifiSnapshot?.networks)
    let targets = before.filter { $0.name == "Travel Hotspot" || $0.name == "Legacy Network" }
    let managed = try #require(before.first { $0.managed == true })
    #expect(targets.count == 2 && !model.canSelectWiFi(managed))
    model.focusedWiFiID = before.first?.id
    model.selectedWiFiIDs = Set(targets.map(\.id))
    model.requestWiFiRemoval(targets + [managed])
    #expect(model.confirmation == nil)
    model.requestWiFiRemoval(model.selectedWiFiNetworks)
    let confirmation = try #require(model.confirmation)
    #expect(try WiFiService(fixture.environment).snapshot().networks == before)
    model.execute(confirmation)
    await waitForWiFiChange(model)
    #expect(model.actionIssue == nil && model.selectedWiFiIDs.isEmpty)
    #expect(model.wifiSnapshot?.networks == before.filter { !targets.contains($0) })
}

@MainActor
private func waitForWiFiChange(_ model: AppState) async {
    for _ in 0..<200 where model.busy {
        try? await Task.sleep(for: .milliseconds(10))
    }
    #expect(!model.busy)
}
