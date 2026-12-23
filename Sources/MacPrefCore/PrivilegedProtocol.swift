import Foundation

public struct PrivilegedRequest: Codable {
    public enum Action: String, Codable { case quarantine, restore }
    public let action: Action
    public let userID: UInt32
    public let items: [BackgroundItem]
    public let recordID: String?
    public let language: String?
    public init(action: Action, userID: UInt32, items: [BackgroundItem] = [], recordID: String? = nil, language: String = L10n.language) {
        self.action = action; self.userID = userID; self.items = items; self.recordID = recordID
        self.language = L10n.resolve([language])
    }
}
public struct PrivilegedResponse: Codable {
    public let outcome: MaintenanceOutcome?
    public let error: String?
    public init(outcome: MaintenanceOutcome? = nil, error: String? = nil) {
        self.outcome = outcome
        self.error = error
    }
}
