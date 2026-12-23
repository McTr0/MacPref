import Foundation
import Testing
import TestFixtures
@testable import MacPrefApp
@testable import MacPrefCore

@MainActor
@Suite("Open With navigation")
struct AssociationBrowserTests {
    let viewer = ApplicationOption(url: URL(fileURLWithPath: "/Applications/Viewer.app"),
                                   name: "Viewer", bundleIdentifier: "local.example.Reader")
    let editor = ApplicationOption(url: URL(fileURLWithPath: "/Applications/Editor.app"), name: "Editor")
    var catalog: AssociationCatalog {
        AssociationCatalog(types: [
            AssociationInfo(fileExtension: "jpeg", typeIdentifier: "public.jpeg", current: viewer.url,
                            applications: [viewer, editor], aliases: ["jpg", "jpe"], typeName: "JPEG image"),
            AssociationInfo(fileExtension: "psd", typeIdentifier: "example.psd", current: nil,
                            applications: [viewer], typeName: "Image")
        ])
    }

    @Test func searchingFiltersAndAppNavigationAreIndependent() async throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.associations)
        let data = catalog
        await model.loadAssociations { _ in data }
        #expect(model.canSearch && model.canReloadCurrentList)
        model.openWith.typeFilter = .unassigned
        #expect(model.openWith.types(for: nil).map(\.fileExtension) == ["psd"])
        model.findFileType(" .JPG ")
        #expect(model.openWith.types(for: nil).map(\.fileExtension) == ["jpeg"])
        #expect(model.confirmation == nil && model.openWith.typeFilter == .all)
        model.associationView = .applications
        model.openWith.appQuery = "reader"
        #expect(model.openWith.apps.map(\.id) == [viewer.id])
        model.showTypes(for: viewer)
        #expect(model.associationDetail == viewer && model.canReloadCurrentList)
        #expect(model.openWith.types(for: viewer).count == 2)
        model.openWith.detailFilter = .assigned
        #expect(model.openWith.types(for: model.associationDetail).map(\.id) == ["public.jpeg"])
        model.openWith.detailFilter = .unassigned
        model.openWith.detailQuery = "image"
        #expect(model.openWith.types(for: viewer).map(\.id) == ["example.psd"])
        model.openWith.detailApplication = nil
        #expect(model.openWith.appQuery == "reader" && model.openWith.typeQuery == ".jpg")
        model.openWith.appQuery = ""
        model.openWith.appFilter = .unassigned
        #expect(model.openWith.apps.map(\.id) == [editor.id])
    }

    @Test func confirmationUsesExactlyTheSelectedTypeAndTarget() throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.associations)
        model.openWith.catalog = catalog
        let row = try #require(catalog.types.first { $0.id == "public.jpeg" })
        #expect(row.menuApplications(preferred: editor).map(\.id) == [editor.id, viewer.id])
        #expect(row.menuApplications(preferred: viewer).map(\.id) == [viewer.id, editor.id])
        #expect(row.menuApplications(preferred: nil) == row.applications)
        model.proposeDefault(for: row, application: viewer.url)
        #expect(model.confirmation == nil)
        model.proposeDefault(for: row, application: editor.url)
        guard case .association(let requested, let application) = model.confirmation else {
            Issue.record("No confirmation for the proposed app")
            return
        }
        #expect(requested.extensions == ["jpeg", "jpe", "jpg"])
        #expect(requested.current == viewer.url && application == editor.url)
        #expect(!model.busy && model.openWith.apps.first { $0.id == editor.id }?.defaultCount == 0)
    }

    @Test func removingModulesLeavesAReadOnlyListThenClosesAppDetail() throws {
        let fixture = try FixtureContainer()
        let model = AppState(previewEnvironment: fixture.environment)
        model.go(.associations)
        model.openWith.catalog = catalog
        model.showTypes(for: viewer)
        model.changeModule(.changeDefault, installing: false, expected: model.modules.installed)
        model.proposeDefault(for: try #require(catalog.types.first), application: editor.url)
        #expect(model.canSearch && model.confirmation == nil && !model.canChangeDefaultApplication)
        model.changeModule(.fileDefaults, installing: false, expected: model.modules.installed)
        #expect(model.openWith.catalog == nil && model.associationDetail == nil)
        model.showTypes(for: viewer)
        #expect(model.associationDetail == nil)
    }
}
