import Foundation
import SwiftData

/// Keeps stored history together when a server hands out new customer IDs.
///
/// History, partner memberships and billing links are all keyed on `serverId + customerId`.
/// When the IDs change on the server, the same customer would otherwise appear twice:
/// once under the old ID (with all the history) and once under the new ID.
///
/// The customer name is treated as the stable identity within a server. The most recent
/// refresh of a server defines which ID currently belongs to each name, and every older
/// record on that server carrying the same name is moved to that ID.
enum CustomerIdentityReconciler {
    /// Comparison key for a customer name: trimmed and case/diacritic-insensitive.
    nonisolated static func nameKey(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), trimmed.isEmpty == false else {
            return nil
        }
        return trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Builds the name → current ID table from the customers seen in the latest refresh of one server.
    /// Names shared by more than one ID are left out, because they cannot be mapped safely.
    nonisolated static func currentIdsByName(latest: [(customerId: Int, customerName: String?)]) -> [String: Int] {
        var idsByName: [String: Set<Int>] = [:]
        for entry in latest {
            guard let key = nameKey(entry.customerName) else { continue }
            idsByName[key, default: []].insert(entry.customerId)
        }
        return idsByName.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    /// Moves snapshots, partner memberships and billing links to the current customer ID.
    /// Safe to run repeatedly; it only touches records whose ID differs from the current one.
    /// - Returns: The number of records that were updated.
    @MainActor
    @discardableResult
    static func reconcile(modelContext: ModelContext) -> Int {
        let snapshots = (try? modelContext.fetch(FetchDescriptor<CustomerControllerSnapshot>())) ?? []
        guard snapshots.isEmpty == false else { return 0 }

        // The newest refresh per server defines the current IDs. All snapshots from one
        // refresh share the same timestamp, so that set is the server's current customer list.
        var currentIdsByServer: [UUID: [String: Int]] = [:]
        for (serverId, serverSnapshots) in Dictionary(grouping: snapshots, by: \.serverId) {
            guard let latestCapture = serverSnapshots.map(\.capturedAt).max() else { continue }
            let latest = serverSnapshots
                .filter { $0.capturedAt == latestCapture }
                .map { (customerId: $0.customerId, customerName: $0.customerName) }
            currentIdsByServer[serverId] = currentIdsByName(latest: latest)
        }

        func currentId(serverId: UUID?, name: String?) -> Int? {
            guard let serverId, let key = nameKey(name) else { return nil }
            return currentIdsByServer[serverId]?[key]
        }

        var updated = 0

        for snapshot in snapshots {
            guard let id = currentId(serverId: snapshot.serverId, name: snapshot.customerName),
                  snapshot.customerId != id else { continue }
            snapshot.customerId = id
            updated += 1
        }

        let memberships = (try? modelContext.fetch(FetchDescriptor<PartnerCustomerMembership>())) ?? []
        for membership in memberships {
            guard let id = currentId(serverId: membership.serverId, name: membership.customerName),
                  membership.customerId != id else { continue }
            membership.customerId = id
            membership.updatedAt = Date()
            updated += 1
        }

        let billingCustomers = (try? modelContext.fetch(FetchDescriptor<BillingCustomer>())) ?? []
        for billingCustomer in billingCustomers {
            guard billingCustomer.linkedCustomerId != nil,
                  let id = currentId(serverId: billingCustomer.linkedServerId, name: billingCustomer.linkedCustomerName),
                  billingCustomer.linkedCustomerId != id else { continue }
            billingCustomer.linkedCustomerId = id
            billingCustomer.updatedAt = Date()
            updated += 1
        }

        if updated > 0 {
            SnapshotHistory.dataGeneration += 1
        }

        #if DEBUG
        if updated > 0 {
            print("CustomerIdentityReconciler moved \(updated) record(s) to new customer IDs")
        }
        #endif

        return updated
    }
}
