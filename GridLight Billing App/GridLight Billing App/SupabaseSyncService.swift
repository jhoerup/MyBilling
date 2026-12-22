import Foundation
import SwiftData
import Observation

enum SupabaseConfig {
    nonisolated static let defaultProjectURL = "https://gxhhqbiymmgwlezzgiru.supabase.co"
    nonisolated static let defaultPublishableKey = "sb_publishable_yv79mlxea-if78mg9EHB7w_oAF7YKjA"

    nonisolated static var projectURL: URL? {
        let fromEnv = ProcessInfo.processInfo.environment["SUPABASE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (fromEnv?.isEmpty == false) ? (fromEnv ?? defaultProjectURL) : defaultProjectURL
        return URL(string: value)
    }

    nonisolated static var publishableKey: String {
        let fromEnv = ProcessInfo.processInfo.environment["SUPABASE_PUBLISHABLE_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (fromEnv?.isEmpty == false) ? (fromEnv ?? defaultPublishableKey) : defaultPublishableKey
    }

    // Optional: when set, use a real Supabase user JWT for RLS-protected tables.
    nonisolated static var accessToken: String? {
        let fromEnv = ProcessInfo.processInfo.environment["SUPABASE_ACCESS_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let fromEnv, fromEnv.isEmpty == false else { return nil }
        return fromEnv
    }

    nonisolated static var authorizationToken: String {
        accessToken ?? publishableKey
    }

    nonisolated static var isConfigured: Bool {
        projectURL != nil && publishableKey.isEmpty == false
    }
}

/// What the UI needs to know about sync: whether it works, and who is signed in.
@Observable
final class SupabaseSyncStatus {
    static let shared = SupabaseSyncStatus()

    var lastSuccessAt: Date?
    var lastError: String?
    var signedInEmail: String?
}

/// Names of the synced Supabase tables.
nonisolated enum SupabaseTable {
    static let servers = "gl_server_configs"
    static let partners = "partners"
    static let memberships = "partner_customer_memberships"
    static let snapshots = "customer_controller_snapshots"
    static let tombstones = "sync_tombstones"
}

actor SupabaseSyncService {
    static let shared = SupabaseSyncService()

    private enum UpsertResult {
        case ok
        /// The remote table lacks a column the app sends (the migration has not been run yet).
        case missingColumn
        case failed
    }

    private let session: URLSession = .shared
    private var lastFailure: String?
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        // Postgres returns fractional seconds for rows written outside the app
        // (SQL editor, column defaults). Plain .iso8601 cannot read those.
        dec.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                return date
            }
            if let date = try? Date(text, strategy: .iso8601) {
                return date
            }
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unreadable date: \(text)")
            )
        }
        return dec
    }()

    // MARK: – Entry points

    @MainActor
    func reconcileAll(modelContext: ModelContext) async {
        guard SupabaseConfig.isConfigured else { return }

        // If the remote data could not be read completely, pushing now would overwrite
        // newer remote rows with this device's older copy. Try again on the next round.
        guard await pullAll(modelContext: modelContext) else {
            await publishStatus()
            return
        }
        // The pull restores the customer IDs stored remotely. Re-apply the current IDs
        // before pushing, so the remote copy is corrected instead of overwriting local data.
        CustomerIdentityReconciler.reconcile(modelContext: modelContext)
        await syncAll(modelContext: modelContext)
    }

    @MainActor
    func syncAll(modelContext: ModelContext) async {
        guard SupabaseConfig.isConfigured else { return }

        let servers = (try? modelContext.fetch(FetchDescriptor<GLServerConfig>())) ?? []
        let partners = (try? modelContext.fetch(FetchDescriptor<Partner>())) ?? []
        let memberships = (try? modelContext.fetch(FetchDescriptor<PartnerCustomerMembership>())) ?? []
        let snapshots = (try? modelContext.fetch(FetchDescriptor<CustomerControllerSnapshot>())) ?? []
        let deleted = (try? modelContext.fetch(FetchDescriptor<DeletedRecord>())) ?? []
        #if DEBUG
        print("Supabase syncAll counts servers=\(servers.count) partners=\(partners.count) memberships=\(memberships.count) snapshots=\(snapshots.count) deleted=\(deleted.count)")
        #endif

        // Read every model object before the first await. A row deleted while a request
        // is in flight must not be touched afterwards.
        let tombstonePayload = deleted.map(TombstonePayload.init)
        let serverPayload = servers.map(ServerPayload.init)
        let partnerPayload = partners.map(PartnerPayload.init)
        let membershipPayload = memberships.map { MembershipPayload($0) }
        let snapshotPayload = snapshots.map { SnapshotPayload($0) }

        // Deletions go first, so no other device re-creates a row from its own copy.
        await pushTombstones(tombstonePayload)
        _ = await upsert(table: SupabaseTable.servers, rows: serverPayload)
        _ = await upsert(table: SupabaseTable.partners, rows: partnerPayload)
        await pushMemberships(membershipPayload)
        await pushSnapshots(snapshotPayload)
        await publishStatus()
    }

    @MainActor
    func syncServers(_ servers: [GLServerConfig]) async {
        guard SupabaseConfig.isConfigured else { return }
        let payload = servers.map(ServerPayload.init)
        _ = await upsert(table: SupabaseTable.servers, rows: payload)
        await publishStatus()
    }

    @MainActor
    func syncMemberships(_ memberships: [PartnerCustomerMembership]) async {
        guard SupabaseConfig.isConfigured else { return }
        let payload = memberships.map { MembershipPayload($0) }
        await pushMemberships(payload)
        await publishStatus()
    }

    // MARK: – Pull

    /// Merges the remote rows into the local store.
    /// - Returns: `false` if any table could not be read completely. Nothing is merged in that case.
    @MainActor
    @discardableResult
    func pullAll(modelContext: ModelContext) async -> Bool {
        guard SupabaseConfig.isConfigured else { return false }

        let fetchedTombstones: [TombstoneRemoteRow]? = await fetchAll(
            table: SupabaseTable.tombstones, order: "deleted_at.asc", missingTableIsEmpty: true
        )
        let fetchedServers: [ServerRemoteRow]? = await fetchAll(table: SupabaseTable.servers, order: "updated_at.asc")
        let fetchedPartners: [PartnerRemoteRow]? = await fetchAll(table: SupabaseTable.partners, order: "updated_at.asc")
        let fetchedMemberships: [MembershipRemoteRow]? = await fetchAll(table: SupabaseTable.memberships, order: "valid_from.asc")
        let fetchedSnapshots: [SnapshotRemoteRow]? = await fetchAll(table: SupabaseTable.snapshots, order: "captured_at.asc")
        guard let remoteTombstones = fetchedTombstones,
              let remoteServers = fetchedServers,
              let remotePartners = fetchedPartners,
              let remoteMemberships = fetchedMemberships,
              let remoteSnapshots = fetchedSnapshots else { return false }

        // Deletions: remember the ones made on other devices, then apply all of them locally.
        var deletedIds = Set(((try? modelContext.fetch(FetchDescriptor<DeletedRecord>())) ?? []).map(\.id))
        for row in remoteTombstones where deletedIds.contains(row.id) == false {
            modelContext.insert(DeletedRecord(id: row.id, tableName: row.table_name, deletedAt: row.deleted_at))
            deletedIds.insert(row.id)
        }

        var localServersById: [UUID: GLServerConfig] = [:]
        for row in (try? modelContext.fetch(FetchDescriptor<GLServerConfig>())) ?? [] {
            if deletedIds.contains(row.id) {
                try? Keychain.deleteAPIKey(serverId: row.id)
                modelContext.delete(row)
            } else {
                localServersById[row.id] = row
            }
        }
        for row in remoteServers where deletedIds.contains(row.id) == false {
            if let local = localServersById[row.id] {
                // A local change that has not been pushed yet must survive the pull.
                if local.updatedAt > row.updated_at { continue }
                local.name = row.name
                local.servicesRootURLString = row.services_root_url_string
                local.username = row.username
                local.isEnabled = row.is_enabled
                local.createdAt = row.created_at
                local.updatedAt = row.updated_at
            } else {
                modelContext.insert(
                    GLServerConfig(
                        id: row.id,
                        name: row.name,
                        servicesRootURLString: row.services_root_url_string,
                        username: row.username,
                        isEnabled: row.is_enabled,
                        createdAt: row.created_at,
                        updatedAt: row.updated_at
                    )
                )
            }
        }

        var localPartnersById: [UUID: Partner] = [:]
        for row in (try? modelContext.fetch(FetchDescriptor<Partner>())) ?? [] {
            if deletedIds.contains(row.id) {
                modelContext.delete(row)
            } else {
                localPartnersById[row.id] = row
            }
        }
        for row in remotePartners where deletedIds.contains(row.id) == false {
            if let local = localPartnersById[row.id] {
                if local.updatedAt > row.updated_at { continue }
                local.name = row.name
                local.createdAt = row.created_at
                local.updatedAt = row.updated_at
            } else {
                modelContext.insert(
                    Partner(
                        id: row.id,
                        name: row.name,
                        createdAt: row.created_at,
                        updatedAt: row.updated_at
                    )
                )
            }
        }

        var localMembershipsById: [UUID: PartnerCustomerMembership] = [:]
        for row in (try? modelContext.fetch(FetchDescriptor<PartnerCustomerMembership>())) ?? [] {
            if deletedIds.contains(row.id) {
                modelContext.delete(row)
            } else {
                localMembershipsById[row.id] = row
            }
        }
        for row in remoteMemberships where deletedIds.contains(row.id) == false {
            if let local = localMembershipsById[row.id] {
                if (local.updatedAt ?? .distantPast) > (row.updated_at ?? .distantPast) { continue }
                local.partnerId = row.partner_id
                local.partnerName = row.partner_name
                local.serverId = row.server_id
                local.serverName = row.server_name
                local.customerId = row.customer_id
                local.customerName = row.customer_name
                local.validFrom = row.valid_from
                local.validTo = row.valid_to
                local.updatedAt = row.updated_at ?? local.updatedAt
            } else {
                modelContext.insert(
                    PartnerCustomerMembership(
                        id: row.id,
                        partnerId: row.partner_id,
                        partnerName: row.partner_name,
                        serverId: row.server_id,
                        serverName: row.server_name,
                        customerId: row.customer_id,
                        customerName: row.customer_name,
                        validFrom: row.valid_from,
                        validTo: row.valid_to,
                        updatedAt: row.updated_at
                    )
                )
            }
        }

        var localSnapshotsById: [UUID: CustomerControllerSnapshot] = [:]
        for row in (try? modelContext.fetch(FetchDescriptor<CustomerControllerSnapshot>())) ?? [] {
            if deletedIds.contains(row.id) {
                modelContext.delete(row)
            } else {
                localSnapshotsById[row.id] = row
            }
        }
        for row in remoteSnapshots where deletedIds.contains(row.id) == false {
            if let local = localSnapshotsById[row.id] {
                local.serverId = row.server_id
                local.serverName = row.server_name
                local.customerId = row.customer_id
                local.customerName = row.customer_name
                local.controllerCount = row.controller_count
                local.moduleCountsJSON = row.module_counts_json
                local.cMeterCount = row.c_meter_count
                local.zMeterCount = row.z_meter_count
                // Absent until the migration has added the column; keep the local value then.
                if let estimated = row.estimated_meter_count {
                    local.estimatedMeterCount = estimated
                }
                local.capturedAt = row.captured_at
            } else {
                modelContext.insert(
                    CustomerControllerSnapshot(
                        id: row.id,
                        serverId: row.server_id,
                        serverName: row.server_name,
                        customerId: row.customer_id,
                        customerName: row.customer_name,
                        controllerCount: row.controller_count,
                        moduleCountsJSON: row.module_counts_json,
                        cMeterCount: row.c_meter_count,
                        zMeterCount: row.z_meter_count,
                        estimatedMeterCount: row.estimated_meter_count,
                        capturedAt: row.captured_at
                    )
                )
            }
        }

        SnapshotHistory.dataGeneration += 1

        #if DEBUG
        print("Supabase pullAll merged servers=\(remoteServers.count) partners=\(remotePartners.count) memberships=\(remoteMemberships.count) snapshots=\(remoteSnapshots.count) deleted=\(remoteTombstones.count)")
        #endif
        return true
    }

    // MARK: – Push helpers

    private func pushTombstones(_ rows: [TombstonePayload]) async {
        _ = await upsert(table: SupabaseTable.tombstones, rows: rows)
    }

    private func pushMemberships(_ rows: [MembershipPayload]) async {
        guard await upsert(table: SupabaseTable.memberships, rows: rows) == .missingColumn else { return }
        // The remote table has no updated_at column yet. Send the rows without it.
        let legacy = rows.map { row in
            var copy = row
            copy.includesUpdatedAt = false
            return copy
        }
        _ = await upsert(table: SupabaseTable.memberships, rows: legacy)
    }

    private func pushSnapshots(_ rows: [SnapshotPayload]) async {
        // Only a missing column leads to a retry with fewer fields. After a temporary failure
        // such a retry would store incomplete rows, and the next pull would copy them back.
        guard await upsert(table: SupabaseTable.snapshots, rows: rows) == .missingColumn else { return }
        let legacy = rows.map { row in
            var copy = row
            copy.includesEstimate = false
            return copy
        }
        _ = await upsert(table: SupabaseTable.snapshots, rows: legacy)
    }

    // MARK: – Status

    private func recordFailure(_ message: String) {
        // Keep the first failure of a round: it is usually the cause of the ones that follow.
        if lastFailure == nil { lastFailure = message }
    }

    private func takeFailure() -> String? {
        defer { lastFailure = nil }
        return lastFailure
    }

    @MainActor
    private func publishStatus() async {
        let failure = await takeFailure()
        let status = SupabaseSyncStatus.shared
        status.lastError = failure
        if failure == nil {
            status.lastSuccessAt = Date()
        }
        status.signedInEmail = await SupabaseAuth.shared.currentEmail()
    }

    private func failureMessage(table: String, statusCode: Int, body: String) -> String {
        switch statusCode {
        case 401, 403:
            return "Supabase refused access to \(table) (HTTP \(statusCode)). Sign in under Setup › Supabase sync."
        case 404 where table == SupabaseTable.tombstones:
            return "The table \(table) does not exist yet. Run SUPABASE_MIGRATION_2.sql in the Supabase SQL editor; until then deletions are not shared between devices."
        default:
            return "Supabase sync failed for \(table) (HTTP \(statusCode))."
        }
    }

    // MARK: – HTTP

    /// The token that identifies the caller: an explicit token from the environment,
    /// otherwise the signed-in user, otherwise the publishable key.
    private func bearerToken() async -> String {
        if let fromEnvironment = SupabaseConfig.accessToken { return fromEnvironment }
        if let fromSession = await SupabaseAuth.shared.validAccessToken() { return fromSession }
        return SupabaseConfig.publishableKey
    }

    private func upsert<T: Encodable>(table: String, rows: [T]) async -> UpsertResult {
        guard rows.isEmpty == false else { return .ok }
        guard let baseURL = SupabaseConfig.projectURL else { return .failed }

        let chunkSize = 400
        var offset = 0
        while offset < rows.count {
            let end = min(offset + chunkSize, rows.count)
            let chunk = Array(rows[offset..<end])
            let result = await upsertChunk(table: table, rows: chunk, baseURL: baseURL)
            if result != .ok {
                return result
            }
            offset = end
        }
        return .ok
    }

    private func upsertChunk<T: Encodable>(table: String, rows: [T], baseURL: URL) async -> UpsertResult {
        var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "on_conflict", value: "id")]
        guard let url = components?.url else { return .failed }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("resolution=merge-duplicates,return=minimal", forHTTPHeaderField: "Prefer")
        request.setValue(SupabaseConfig.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(await bearerToken())", forHTTPHeaderField: "Authorization")

        do {
            request.httpBody = try encoder.encode(rows)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                let message = String(data: data, encoding: .utf8) ?? "<non-utf8 response>"
                #if DEBUG
                print("Supabase upsert failed [\(table)] status=\(statusCode) body=\(message)")
                #endif
                // PGRST204: a column in the payload is unknown to the remote table.
                if message.contains("PGRST204") {
                    return .missingColumn
                }
                recordFailure(failureMessage(table: table, statusCode: statusCode, body: message))
                return .failed
            }
            return .ok
        } catch {
            #if DEBUG
            print("Supabase upsert error [\(table)]: \(error)")
            #endif
            recordFailure("Supabase could not be reached: \(error.localizedDescription)")
            return .failed
        }
    }

    /// Reads a whole table page by page. Returns `nil` if any page fails, so a partial
    /// result is never mistaken for the complete table.
    private func fetchAll<T: Decodable>(
        table: String,
        order: String,
        pageSize: Int = 1000,
        missingTableIsEmpty: Bool = false
    ) async -> [T]? {
        guard let baseURL = SupabaseConfig.projectURL else { return nil }
        var out: [T] = []
        var offset = 0

        while true {
            var components = URLComponents(url: baseURL.appendingPathComponent("rest/v1/\(table)"), resolvingAgainstBaseURL: false)
            components?.queryItems = [
                URLQueryItem(name: "select", value: "*"),
                // The id makes the order unique, so rows cannot be skipped or repeated between pages.
                URLQueryItem(name: "order", value: "\(order),id.asc"),
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(offset))
            ]
            guard let url = components?.url else { return nil }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(SupabaseConfig.publishableKey, forHTTPHeaderField: "apikey")
            request.setValue("Bearer \(await bearerToken())", forHTTPHeaderField: "Authorization")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
                    let message = String(data: data, encoding: .utf8) ?? "<non-utf8 response>"
                    #if DEBUG
                    print("Supabase fetch failed [\(table)] status=\(statusCode) body=\(message)")
                    #endif
                    if missingTableIsEmpty, statusCode == 404 {
                        return []
                    }
                    recordFailure(failureMessage(table: table, statusCode: statusCode, body: message))
                    return nil
                }

                let chunk = try decoder.decode([T].self, from: data)
                out.append(contentsOf: chunk)
                if chunk.count < pageSize { break }
                offset += pageSize
            } catch {
                #if DEBUG
                print("Supabase fetch error [\(table)]: \(error)")
                #endif
                recordFailure("Supabase could not be read (\(table)): \(error.localizedDescription)")
                return nil
            }
        }

        return out
    }
}

private struct TombstonePayload: Encodable {
    let id: UUID
    let table_name: String
    let deleted_at: Date

    init(_ record: DeletedRecord) {
        id = record.id
        table_name = record.tableName
        deleted_at = record.deletedAt
    }
}

private struct ServerPayload: Encodable {
    let id: UUID
    let name: String
    let services_root_url_string: String
    let username: String
    let is_enabled: Bool
    let created_at: Date
    let updated_at: Date

    init(_ server: GLServerConfig) {
        id = server.id
        name = server.name
        services_root_url_string = server.servicesRootURLString
        username = server.username
        is_enabled = server.isEnabled
        created_at = server.createdAt
        updated_at = server.updatedAt
    }
}

private struct PartnerPayload: Encodable {
    let id: UUID
    let name: String
    let created_at: Date
    let updated_at: Date

    init(_ partner: Partner) {
        id = partner.id
        name = partner.name
        created_at = partner.createdAt
        updated_at = partner.updatedAt
    }
}

private struct MembershipPayload: Encodable {
    let id: UUID
    let partner_id: UUID
    let partner_name: String
    let server_id: UUID
    let server_name: String
    let customer_id: Int
    let customer_name: String?
    let valid_from: Date
    let valid_to: Date?
    let updated_at: Date?
    /// `false` when the remote table has no updated_at column yet.
    var includesUpdatedAt = true

    private enum CodingKeys: String, CodingKey {
        case id, partner_id, partner_name, server_id, server_name
        case customer_id, customer_name, valid_from, valid_to, updated_at
    }

    init(_ membership: PartnerCustomerMembership) {
        id = membership.id
        partner_id = membership.partnerId
        partner_name = membership.partnerName
        server_id = membership.serverId
        server_name = membership.serverName
        customer_id = membership.customerId
        customer_name = membership.customerName
        valid_from = membership.validFrom
        valid_to = membership.validTo
        updated_at = membership.updatedAt
    }

    // Missing values are sent as explicit nulls. A bulk upsert is rejected when the rows
    // do not all carry the same keys.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(partner_id, forKey: .partner_id)
        try container.encode(partner_name, forKey: .partner_name)
        try container.encode(server_id, forKey: .server_id)
        try container.encode(server_name, forKey: .server_name)
        try container.encode(customer_id, forKey: .customer_id)
        try container.encode(customer_name, forKey: .customer_name)
        try container.encode(valid_from, forKey: .valid_from)
        try container.encode(valid_to, forKey: .valid_to)
        if includesUpdatedAt {
            try container.encode(updated_at, forKey: .updated_at)
        }
    }
}

private struct SnapshotPayload: Encodable {
    let id: UUID
    let server_id: UUID
    let server_name: String
    let customer_id: Int
    let customer_name: String?
    let controller_count: Int
    let module_counts_json: String?
    let c_meter_count: Int
    let z_meter_count: Int
    let estimated_meter_count: Int?
    let captured_at: Date
    /// `false` when the remote table has no estimated_meter_count column yet.
    var includesEstimate = true

    init(_ snapshot: CustomerControllerSnapshot) {
        id = snapshot.id
        server_id = snapshot.serverId
        server_name = snapshot.serverName
        customer_id = snapshot.customerId
        customer_name = snapshot.customerName
        controller_count = snapshot.controllerCount
        module_counts_json = snapshot.moduleCountsJSON
        c_meter_count = snapshot.cMeterCount ?? 0
        z_meter_count = snapshot.zMeterCount ?? 0
        estimated_meter_count = snapshot.estimatedMeterCount
        captured_at = snapshot.capturedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, server_id, server_name, customer_id, customer_name, controller_count
        case module_counts_json, c_meter_count, z_meter_count, estimated_meter_count, captured_at
    }

    // Missing values are sent as explicit nulls. A bulk upsert is rejected when the rows
    // do not all carry the same keys, which happens as soon as one row lacks a name.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(server_id, forKey: .server_id)
        try container.encode(server_name, forKey: .server_name)
        try container.encode(customer_id, forKey: .customer_id)
        try container.encode(customer_name, forKey: .customer_name)
        try container.encode(controller_count, forKey: .controller_count)
        try container.encode(module_counts_json, forKey: .module_counts_json)
        try container.encode(c_meter_count, forKey: .c_meter_count)
        try container.encode(z_meter_count, forKey: .z_meter_count)
        if includesEstimate {
            try container.encode(estimated_meter_count, forKey: .estimated_meter_count)
        }
        try container.encode(captured_at, forKey: .captured_at)
    }
}

private struct ServerRemoteRow: Decodable {
    let id: UUID
    let name: String
    let services_root_url_string: String
    let username: String
    let is_enabled: Bool
    let created_at: Date
    let updated_at: Date
}

private struct PartnerRemoteRow: Decodable {
    let id: UUID
    let name: String
    let created_at: Date
    let updated_at: Date
}

private struct MembershipRemoteRow: Decodable {
    let id: UUID
    let partner_id: UUID
    let partner_name: String
    let server_id: UUID
    let server_name: String
    let customer_id: Int
    let customer_name: String?
    let valid_from: Date
    let valid_to: Date?
    let updated_at: Date?
}

private struct SnapshotRemoteRow: Decodable {
    let id: UUID
    let server_id: UUID
    let server_name: String
    let customer_id: Int
    let customer_name: String?
    let controller_count: Int
    let module_counts_json: String?
    let c_meter_count: Int?
    let z_meter_count: Int?
    let estimated_meter_count: Int?
    let captured_at: Date
}

private struct TombstoneRemoteRow: Decodable {
    let id: UUID
    let table_name: String
    let deleted_at: Date
}
