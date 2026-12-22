import Foundation
import SwiftData
import Testing
@testable import GridLight_Billing_App

@MainActor
struct CustomerIdentityReconcilerTests {
    private let serverA = UUID()
    private let serverB = UUID()
    private let oldDay = Date(timeIntervalSince1970: 1_700_000_000)
    private let newDay = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            GLServerConfig.self,
            CustomerControllerSnapshot.self,
            Partner.self,
            PartnerCustomerMembership.self,
            BillingCustomer.self,
            NodeLocation.self,
            DeletedRecord.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return ModelContext(container)
    }

    private func snapshot(_ server: UUID, _ id: Int, _ name: String?, _ date: Date) -> CustomerControllerSnapshot {
        CustomerControllerSnapshot(
            serverId: server,
            serverName: "Server",
            customerId: id,
            customerName: name,
            controllerCount: 1,
            capturedAt: date
        )
    }

    @Test func duplicateNamesAreNotMapped() {
        let ids = CustomerIdentityReconciler.currentIdsByName(latest: [
            (customerId: 1, customerName: "Alpha"),
            (customerId: 2, customerName: " alpha "),
            (customerId: 3, customerName: "Beta"),
            (customerId: 4, customerName: nil),
        ])
        #expect(ids.count == 1)
        #expect(ids[CustomerIdentityReconciler.nameKey("BETA") ?? ""] == 3)
    }

    @Test func historyFollowsNewIdIncludingSwappedIds() throws {
        let context = try makeContext()
        // Old IDs: Alpha = 13, Beta = 20. New IDs are swapped/reused: Alpha = 20, Beta = 13.
        let oldAlpha = snapshot(serverA, 13, "Alpha", oldDay)
        let oldBeta = snapshot(serverA, 20, "Beta", oldDay)
        let newAlpha = snapshot(serverA, 20, "alpha", newDay)
        let newBeta = snapshot(serverA, 13, "Beta", newDay)
        // Same name and ID on another server must not be touched.
        let otherServer = snapshot(serverB, 13, "Alpha", oldDay)
        // No name: cannot be matched, stays as it is.
        let unnamed = snapshot(serverA, 13, nil, oldDay)
        for item in [oldAlpha, oldBeta, newAlpha, newBeta, otherServer, unnamed] {
            context.insert(item)
        }

        let membership = PartnerCustomerMembership(
            partnerId: UUID(), partnerName: "Partner",
            serverId: serverA, serverName: "Server",
            customerId: 13, customerName: "Alpha"
        )
        context.insert(membership)

        let billing = BillingCustomer(
            economicCustomerNumber: 1, economicCustomerName: "Alpha ApS",
            linkedServerId: serverA, linkedServerName: "Server",
            linkedCustomerId: 13, linkedCustomerName: "Alpha"
        )
        context.insert(billing)

        let updated = CustomerIdentityReconciler.reconcile(modelContext: context)

        #expect(updated == 4)
        #expect(oldAlpha.customerId == 20)
        #expect(oldBeta.customerId == 13)
        #expect(newAlpha.customerId == 20)
        #expect(newBeta.customerId == 13)
        #expect(otherServer.customerId == 13)
        #expect(unnamed.customerId == 13)
        #expect(membership.customerId == 20)
        #expect(billing.linkedCustomerId == 20)

        // Running again changes nothing.
        #expect(CustomerIdentityReconciler.reconcile(modelContext: context) == 0)
    }
}
