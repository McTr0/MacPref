import Foundation
import Testing
@testable import MacPrefCore

@Suite("Open With catalog")
struct AssociationCatalogTests {
    let viewer = ApplicationOption(url: URL(fileURLWithPath: "/Applications/Viewer.app"), name: "Viewer")
    let another = ApplicationOption(url: URL(fileURLWithPath: "/Applications/Archive/Viewer.app"), name: "Viewer")

    @Test func discoversSuffixesAcrossDeclarationsAndDropsWildcards() {
        let metadata: [String: Any] = [
            "CFBundleDocumentTypes": [["CFBundleTypeExtensions": [".JPG", "text", "*", "bad/path", ""]]],
            "UTExportedTypeDeclarations": [["UTTypeTagSpecification": ["public.filename-extension": "JPEG"]]],
            "UTImportedTypeDeclarations": [["UTTypeTagSpecification": ["public.filename-extension": ["jpg", "yml"]]]]
        ]
        #expect(AssociationService.declaredExtensions(in: metadata) == ["jpg", "jpeg", "text", "yml"])
    }

    @Test func aliasesAndDuplicateCandidatesCountOnceAndCopiesStaySeparate() throws {
        let photo = AssociationInfo(fileExtension: "jpeg", typeIdentifier: "public.jpeg", current: viewer.url,
                                    applications: [another, viewer, viewer], aliases: ["jpg", "jpeg", "jpg"])
        let pdf = AssociationInfo(fileExtension: "pdf", typeIdentifier: "com.adobe.pdf", current: nil,
                                  applications: [viewer, another])
        let catalog = AssociationCatalog(types: [pdf, photo, photo])
        #expect(photo.extensions == ["jpeg", "jpg"])
        #expect(catalog.types.count == 2 && catalog.applications.count == 2)
        let row = try #require(catalog.applications.first { $0.id == viewer.id })
        #expect(row.defaultCount == 1 && row.supportedCount == 2)
        #expect(row.types.first?.id == photo.id)
        #expect(catalog.applications.first { $0.id == another.id }?.defaultCount == 0)

        let changed = AssociationInfo(fileExtension: "pdf", typeIdentifier: pdf.id, current: another.url,
                                      applications: [viewer, another])
        let updated = catalog.replacing(changed)
        #expect(updated.applications.allSatisfy { $0.defaultCount == 1 && $0.supportedCount == 2 })
        #expect(updated.applications.first { $0.id == another.id }?.types.first?.id == pdf.id)
    }

    @MainActor @Test func externalChangesBlockTheWriteAndUnverifiedWritesFail() async throws {
        var current: URL? = viewer.url
        var attempts = 0
        do {
            try await AssociationService.changeDefault(from: nil, to: another.url, read: { current }) { attempts += 1 }
            Issue.record("A stale default was accepted")
        } catch is MaintenanceFailure {}
        #expect(attempts == 0)
        do {
            try await AssociationService.changeDefault(from: viewer.url, to: another.url, read: { current }) { attempts += 1 }
            Issue.record("An unchanged default was accepted")
        } catch is MaintenanceFailure {}
        #expect(attempts == 1)
        try await AssociationService.changeDefault(from: viewer.url, to: another.url, read: { current }) {
            current = another.url
        }
        #expect(current == another.url)
    }
}
