import Foundation
import SwiftData

@Model
final class GLServerConfig {
    @Attribute(.unique) var id: UUID
    var name: String
    var servicesRootURLString: String
    var username: String
    var isEnabled: Bool
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        servicesRootURLString: String,
        username: String,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.servicesRootURLString = servicesRootURLString
        self.username = username
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    var servicesRootURL: URL? {
        URL(string: servicesRootURLString)
    }
}

@Model
final class CustomerControllerSnapshot {
    @Attribute(.unique) var id: UUID
    var serverId: UUID
    var serverName: String
    var customerId: Int
    var customerName: String?
    var controllerCount: Int
    var moduleCountsJSON: String?
    var cMeterCount: Int?
    var zMeterCount: Int?
    /// How many of the C- and Z-meters were placed by estimate, because the meter
    /// could not be linked to a specific control unit. `nil` for older readings.
    var estimatedMeterCount: Int?
    var capturedAt: Date

    init(
        id: UUID = UUID(),
        serverId: UUID,
        serverName: String,
        customerId: Int,
        customerName: String? = nil,
        controllerCount: Int,
        moduleCountsJSON: String? = nil,
        cMeterCount: Int? = 0,
        zMeterCount: Int? = 0,
        estimatedMeterCount: Int? = nil,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.serverId = serverId
        self.serverName = serverName
        self.customerId = customerId
        self.customerName = customerName
        self.controllerCount = controllerCount
        self.moduleCountsJSON = moduleCountsJSON
        self.cMeterCount = cMeterCount
        self.zMeterCount = zMeterCount
        self.estimatedMeterCount = estimatedMeterCount
        self.capturedAt = capturedAt
    }
}

@Model
final class NodeLocation {
    @Attribute(.unique) var id: UUID
    var serverId: UUID
    var serverName: String
    var customerId: Int
    var customerName: String?
    var nodeId: Int?
    var serial: String
    var name: String?
    var moduleTypeRaw: String
    var latitude: Double
    var longitude: Double
    var capturedAt: Date

    init(
        id: UUID = UUID(),
        serverId: UUID,
        serverName: String,
        customerId: Int,
        customerName: String? = nil,
        nodeId: Int? = nil,
        serial: String,
        name: String? = nil,
        moduleTypeRaw: String,
        latitude: Double,
        longitude: Double,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.serverId = serverId
        self.serverName = serverName
        self.customerId = customerId
        self.customerName = customerName
        self.nodeId = nodeId
        self.serial = serial
        self.name = name
        self.moduleTypeRaw = moduleTypeRaw
        self.latitude = latitude
        self.longitude = longitude
        self.capturedAt = capturedAt
    }
}

@Model
final class Partner {
    @Attribute(.unique) var id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class PartnerCustomerMembership {
    @Attribute(.unique) var id: UUID
    var partnerId: UUID
    var partnerName: String

    var serverId: UUID
    var serverName: String
    var customerId: Int
    var customerName: String?

    var validFrom: Date
    var validTo: Date?
    /// When this membership was last changed. Decides which copy wins when two devices sync.
    /// `nil` for memberships created before this was tracked.
    var updatedAt: Date?

    init(
        id: UUID = UUID(),
        partnerId: UUID,
        partnerName: String,
        serverId: UUID,
        serverName: String,
        customerId: Int,
        customerName: String? = nil,
        validFrom: Date = Date(),
        validTo: Date? = nil,
        updatedAt: Date? = Date()
    ) {
        self.id = id
        self.partnerId = partnerId
        self.partnerName = partnerName
        self.serverId = serverId
        self.serverName = serverName
        self.customerId = customerId
        self.customerName = customerName
        self.validFrom = validFrom
        self.validTo = validTo
        self.updatedAt = updatedAt
    }

    func isActive(at timestamp: Date) -> Bool {
        if validFrom > timestamp { return false }
        if let validTo, validTo <= timestamp { return false }
        return true
    }
}

/// Marks a synced row as deleted. Without it, a row deleted on this device would be
/// copied back from Supabase (or from another device) at the next sync.
@Model
final class DeletedRecord {
    /// The id of the deleted row.
    @Attribute(.unique) var id: UUID
    /// The Supabase table the row belongs to.
    var tableName: String
    var deletedAt: Date

    init(id: UUID, tableName: String, deletedAt: Date = Date()) {
        self.id = id
        self.tableName = tableName
        self.deletedAt = deletedAt
    }
}

@Model
final class BillingCustomer {
    @Attribute(.unique) var id: UUID
    var economicCustomerNumber: Int
    var economicCustomerName: String

    // Optional link to an app server-customer
    var linkedServerId: UUID?
    var linkedServerName: String?
    var linkedCustomerId: Int?
    var linkedCustomerName: String?

    // Optional link to an app partner
    var linkedPartnerId: UUID?
    var linkedPartnerName: String?

    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        economicCustomerNumber: Int,
        economicCustomerName: String,
        linkedServerId: UUID? = nil,
        linkedServerName: String? = nil,
        linkedCustomerId: Int? = nil,
        linkedCustomerName: String? = nil,
        linkedPartnerId: UUID? = nil,
        linkedPartnerName: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.economicCustomerNumber = economicCustomerNumber
        self.economicCustomerName = economicCustomerName
        self.linkedServerId = linkedServerId
        self.linkedServerName = linkedServerName
        self.linkedCustomerId = linkedCustomerId
        self.linkedCustomerName = linkedCustomerName
        self.linkedPartnerId = linkedPartnerId
        self.linkedPartnerName = linkedPartnerName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

enum ServicesSubsystem: String {
    case gl
    case gw
}

enum ServerURLNormalizer {
    static func normalizeToServicesRoot(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return nil }

        // Important: URL(string:) may treat "host.tld/..." as having scheme "host.tld".
        // Prefer constructing a URLComponents with an explicit scheme when missing.
        let initialString: String
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            initialString = trimmed
        } else {
            initialString = "https://" + trimmed
        }

        guard var comps = URLComponents(string: initialString) else { return nil }
        guard let host = comps.host, host.isEmpty == false else { return nil }
        comps.fragment = nil
        comps.query = nil

        var path = comps.path
        if path.hasSuffix("/") { path.removeLast() }

        // If user pasted a full subsystem URL, reduce it to /services.
        if path.hasSuffix("/services/gl") || path.hasSuffix("/services/gw") {
            path = String(path.dropLast(3)) // drop "/gl" or "/gw"
        }
        if path.hasSuffix("/services") == false {
            path = (path.isEmpty ? "" : path) + "/services"
        }

        comps.path = path
        return comps.url?.absoluteString
    }

    static func subsystemBaseURL(servicesRoot: URL, subsystem: ServicesSubsystem) -> URL {
        servicesRoot.appendingPathComponent(subsystem.rawValue, isDirectory: false)
    }
}

