import Foundation
import SwiftData

/// Builds gap-free history series from stored snapshots.
///
/// Two things can punch holes in a history chart without the real numbers having changed:
/// - A refresh where the server answered with an empty list, stored as a reading of zero.
/// - A day where only some customers were refreshed, so the rest are missing from that day's sum.
///
/// Nothing is deleted from the store. Suspect readings are only left out of the series,
/// and the last valid reading is carried forward until the next one.
enum SnapshotHistory {
    /// Raised whenever existing snapshots are rewritten in place (sync pull, customer ID change).
    /// Lets cached, derived data notice changes that leave the number of snapshots unchanged.
    static var dataGeneration = 0

    /// One day in an aggregated history series.
    struct Day {
        /// Start of the day.
        let day: Date
        /// The most recent capture that actually happened on this day.
        let latestCapture: Date
        /// One snapshot per server+customer: the latest valid reading on or before this day.
        let snapshots: [CustomerControllerSnapshot]
    }

    /// Finds zero readings that sit between two non-zero readings of similar size.
    ///
    /// A customer that really dropped to zero and started over would come back with small numbers.
    /// A zero followed by a reading of at least half the previous level is treated as a failed reading.
    /// A zero at the very end of the series is kept, because nothing confirms it either way yet.
    /// - Parameter totals: Module totals for one customer, ordered by capture time.
    /// - Returns: Indices of the readings to leave out.
    nonisolated static func suspectZeroIndices(totals: [Int]) -> Set<Int> {
        // nextNonZero[i] is the first non-zero value after index i, if any.
        var nextNonZero = [Int?](repeating: nil, count: totals.count)
        var upcoming: Int?
        for index in totals.indices.reversed() {
            nextNonZero[index] = upcoming
            if totals[index] > 0 { upcoming = totals[index] }
        }

        var suspects: Set<Int> = []
        var previousNonZero: Int?
        for (index, total) in totals.enumerated() {
            if total > 0 {
                previousNonZero = total
            } else if let previousNonZero, let next = nextNonZero[index], next * 2 >= previousNonZero {
                suspects.insert(index)
            }
        }
        return suspects
    }

    /// Total number of modules recorded in a snapshot, including types that are hidden in the tables.
    @MainActor
    static func moduleTotal(_ snapshot: CustomerControllerSnapshot) -> Int {
        guard let data = snapshot.moduleCountsJSON?.data(using: .utf8),
              let counts = try? JSONDecoder().decode([String: Int].self, from: data) else { return 0 }
        return counts.values.reduce(0, +)
    }

    /// Snapshots grouped per server+customer, ordered by capture time, without suspect zero readings.
    @MainActor
    static func validHistoryByCustomer(_ snapshots: [CustomerControllerSnapshot]) -> [String: [CustomerControllerSnapshot]] {
        let grouped = Dictionary(grouping: snapshots, by: { "\($0.serverId.uuidString)|\($0.customerId)" })
        return grouped.mapValues { group in
            let ordered = group.sorted { $0.capturedAt < $1.capturedAt }
            let suspects = suspectZeroIndices(totals: ordered.map(moduleTotal))
            guard suspects.isEmpty == false else { return ordered }
            return ordered.enumerated().compactMap { suspects.contains($0.offset) ? nil : $0.element }
        }
    }

    /// History for a single customer without suspect zero readings, ordered by capture time.
    @MainActor
    static func validHistory(_ snapshots: [CustomerControllerSnapshot]) -> [CustomerControllerSnapshot] {
        validHistoryByCustomer(snapshots).values
            .flatMap { $0 }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    /// One entry per day that has data, each holding the latest valid reading per customer.
    ///
    /// A customer counts from its first to its last reading. On days in between without a reading
    /// of its own, the previous reading is carried forward.
    @MainActor
    static func dailySeries(_ snapshots: [CustomerControllerSnapshot], calendar: Calendar = .current) -> [Day] {
        let historyByCustomer = validHistoryByCustomer(snapshots)

        var latestCaptureByDay: [Date: Date] = [:]
        for history in historyByCustomer.values {
            for snapshot in history {
                let day = calendar.startOfDay(for: snapshot.capturedAt)
                if let existing = latestCaptureByDay[day], existing >= snapshot.capturedAt { continue }
                latestCaptureByDay[day] = snapshot.capturedAt
            }
        }

        let days = latestCaptureByDay.keys.sorted()
        guard days.isEmpty == false else { return [] }
        let indexByDay = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element, $0.offset) })
        var buckets = [[CustomerControllerSnapshot]](repeating: [], count: days.count)

        for history in historyByCustomer.values {
            guard let first = history.first, let last = history.last,
                  let firstIndex = indexByDay[calendar.startOfDay(for: first.capturedAt)],
                  let lastIndex = indexByDay[calendar.startOfDay(for: last.capturedAt)] else { continue }

            var position = 0
            for dayIndex in firstIndex...lastIndex {
                // Advance to the last reading taken on or before this day.
                while position + 1 < history.count,
                      calendar.startOfDay(for: history[position + 1].capturedAt) <= days[dayIndex] {
                    position += 1
                }
                buckets[dayIndex].append(history[position])
            }
        }

        return days.enumerated().map { index, day in
            Day(day: day, latestCapture: latestCaptureByDay[day] ?? day, snapshots: buckets[index])
        }
    }
}
