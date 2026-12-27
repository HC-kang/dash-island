import Foundation

struct Account: Identifiable, Equatable, Codable, Sendable {
    let id: AccountID
    var vendorID: VendorID
    var label: String
    var credentialRef: CredentialRef
    var sortIndex: Int
    var createdAt: Date
    var lastAuthenticatedAt: Date?

    /// Readings and calls from before this belong to an earlier login.
    var loginStart: Date { lastAuthenticatedAt ?? createdAt }
    /// Key of this account in the dashboard book and in exported rows.
    var dashboardID: String { DashboardBook.key(vendorID, id) }
}
