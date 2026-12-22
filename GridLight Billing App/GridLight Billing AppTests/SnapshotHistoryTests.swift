import Foundation
import SwiftData
import Testing
@testable import GridLight_Billing_App

@MainActor
struct SnapshotHistoryTests {
    private let server = UUID()
    private let calendar = Calendar.current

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

    private func day(_ offset: Int) -> Date {
        let base = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000))
        return calendar.date(byAdding: .day, value: offset, to: base)?.addingTimeInterval(3600) ?? base
    }

    private func snapshot(customer: Int, modules: Int, day offset: Int) -> CustomerControllerSnapshot {
        CustomerControllerSnapshot(
            serverId: server,
            serverName: "Server",
            customerId: customer,
            customerName: "Customer \(customer)",
            controllerCount: modules,
            moduleCountsJSON: ModuleClassifier.encodeCountsJSON(modules > 0 ? [.amsCPU: modules] : [:]),
            capturedAt: day(offset)
        )
    }

    private func total(_ entry: SnapshotHistory.Day) -> Int {
        entry.snapshots.reduce(0) { $0 + SnapshotHistory.moduleTotal($1) }
    }

    @Test func zeroBetweenSimilarReadingsIsSuspect() {
        #expect(SnapshotHistory.suspectZeroIndices(totals: [4300, 0, 4350]) == [1])
        #expect(SnapshotHistory.suspectZeroIndices(totals: [4300, 0, 0, 4500]) == [1, 2])
    }

    @Test func genuineZerosAreKept() {
        // Trailing zero: nothing confirms it is wrong yet.
        #expect(SnapshotHistory.suspectZeroIndices(totals: [4300, 0]).isEmpty)
        // Leading zero: the customer simply had nothing at first.
        #expect(SnapshotHistory.suspectZeroIndices(totals: [0, 10, 20]).isEmpty)
        // Dropped to zero and started over small.
        #expect(SnapshotHistory.suspectZeroIndices(totals: [4300, 0, 12]).isEmpty)
    }

    @Test func dailySeriesFillsHoles() throws {
        let context = try makeContext()
        let items = [
            snapshot(customer: 1, modules: 100, day: 0),
            snapshot(customer: 2, modules: 50, day: 0),
            // Day 1: customer 1 reads zero, customer 2 was not refreshed at all.
            snapshot(customer: 1, modules: 0, day: 1),
            snapshot(customer: 1, modules: 110, day: 2),
            snapshot(customer: 2, modules: 55, day: 2),
            // Customer 2 disappears after day 2 and must not be carried further.
            snapshot(customer: 1, modules: 120, day: 3),
        ]
        items.forEach { context.insert($0) }

        let series = SnapshotHistory.dailySeries(items, calendar: calendar)

        // Day 1 has no valid reading of its own left, so it is not a point in the series.
        #expect(series.map(total) == [150, 165, 120])

        // A valid reading on a day where another customer is missing carries that customer forward.
        let partial = items + [snapshot(customer: 3, modules: 7, day: 1)]
        let partialSeries = SnapshotHistory.dailySeries(partial, calendar: calendar)
        #expect(partialSeries.map(total) == [150, 157, 165, 120])
    }
}
