import Foundation

enum AmplexAPIError: Error, LocalizedError {
    case invalidBaseURL
    case invalidResponse
    case httpError(Int, String?)
    case unexpectedJSONShape(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "Invalid server URL."
        case .invalidResponse:
            return "Invalid response from server."
        case .httpError(let code, let body):
            if let body, body.isEmpty == false {
                return "Server returned HTTP \(code): \(body)"
            }
            return "Server returned HTTP \(code)."
        case .unexpectedJSONShape(let message):
            return message
        }
    }
}

struct AmplexAPIClient {
    let servicesRoot: URL
    let apiKey: String
    var sessionTimeoutSeconds: Int? = 3600

    private let urlSession: URLSession

    init(servicesRoot: URL, apiKey: String, urlSession: URLSession = .shared) {
        self.servicesRoot = servicesRoot
        self.apiKey = apiKey
        self.urlSession = urlSession
    }

    func systemReady() async throws -> Bool {
        let (data, _) = try await get(subsystem: .gl, path: "system/ready")
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text == "true"
    }

    func fetchCustomersBestEffort() async throws -> [Customer] {
        // The PDF includes the Customer model but not a customer list endpoint.
        // Different servers may expose different customer list paths; try a short allowlist.
        let candidates: [(ServicesSubsystem, String)] = [
            (.gw, "customer"),
            (.gw, "customer/"),
            (.gw, "customer/all"),
            (.gw, "customers"),
            (.gl, "customer"),
            (.gl, "customer/"),
            (.gl, "customer/all"),
            (.gl, "customers"),
        ]

        for (subsystem, path) in candidates {
            do {
                let (data, _) = try await get(subsystem: subsystem, path: path)
                return try decodeCustomers(from: data)
            } catch let AmplexAPIError.httpError(code, _) where code == 404 || code == 405 {
                continue
            } catch let AmplexAPIError.httpError(code, _) where code == 400 {
                continue
            } catch {
                // If server responds but shape isn't correct, keep trying other candidates.
                if case AmplexAPIError.unexpectedJSONShape = error {
                    continue
                }
                throw error
            }
        }

        return []
    }

    func fetchControllersAllCustomers() async throws -> [Controller] {
        // Docs: Subsystem gridlight (/services/gl)
        // GET /controller/customer/ Returns all controllers for all customers accessible by the logged-in user.
        let (data, _) = try await get(subsystem: .gl, path: "controller/customer")
        return try decodeControllers(from: data)
    }

    func fetchControllers(customerId: Int) async throws -> [Controller] {
        // Docs: Subsystem gridlight (/services/gl)
        // GET /controller/customer/:customerId Returns all controllers for the given customer.
        let (data, _) = try await get(subsystem: .gl, path: "controller/customer/\(customerId)")
        return try decodeControllers(from: data)
    }

    func fetchNodes(customerId: Int) async throws -> [GLNode] {
        // Subsystem gateway (/services/gw): node tree for the given customer, incl. locations.
        let (data, _) = try await get(subsystem: .gw, path: "node/customer/\(customerId)")
        return decodeNodeRoots(from: data)
    }

    func fetchNodesAllCustomers() async throws -> [GLNode] {
        // Subsystem gateway (/services/gw): full node tree for all accessible customers.
        let (data, _) = try await get(subsystem: .gw, path: "node")
        return decodeNodeRoots(from: data)
    }

    func fetchSegments(customerId: Int) async throws -> [Segment] {
        // Docs: Subsystem gridlight (/services/gl)
        // GET /segment/customer/:customerId Returns segments belonging to the given customer.
        let (data, _) = try await get(subsystem: .gl, path: "segment/customer/\(customerId)")
        return try decodeSegments(from: data)
    }

    func fetchMeters(customerId: Int) async throws -> [Meter] {
        // Docs: Subsystem gateway (/services/gw)
        // GET /meter/customer/:customerId Returns meters for the given customer.
        let (data, _) = try await get(subsystem: .gw, path: "meter/customer/\(customerId)")
        return try decodeMeters(from: data)
    }

    func fetchMetersAllCustomersBestEffort() async throws -> [Meter] {
        // Prefer global meter endpoint when available.
        let candidates: [String] = [
            "meter/all",
            "meter/all/"
        ]

        for path in candidates {
            do {
                let (data, _) = try await get(subsystem: .gw, path: path)
                return try decodeMeters(from: data)
            } catch let AmplexAPIError.httpError(code, _) where code == 404 || code == 405 || code == 400 {
                continue
            } catch {
                if case AmplexAPIError.unexpectedJSONShape = error {
                    continue
                }
                throw error
            }
        }

        return []
    }

    private func get(subsystem: ServicesSubsystem, path: String) async throws -> (Data, HTTPURLResponse) {
        let base = ServerURLNormalizer.subsystemBaseURL(servicesRoot: servicesRoot, subsystem: subsystem)
        let url = base.appendingPathComponent(path, isDirectory: false)
        return try await perform(requestURL: url)
    }

    private func perform(requestURL: URL) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: requestURL)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(apiKey, forHTTPHeaderField: "X-Amplex-apikey")
        if let sessionTimeoutSeconds {
            req.setValue(String(sessionTimeoutSeconds), forHTTPHeaderField: "X-Amplex-Session-Timeout")
        }

        let (data, resp) = try await urlSession.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AmplexAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)
            throw AmplexAPIError.httpError(http.statusCode, body)
        }
        return (data, http)
    }
}

private func decodeCustomers(from data: Data) throws -> [Customer] {
    let decoder = JSONDecoder()

    if let customers = try? decoder.decode([Customer].self, from: data) {
        return customers
    }

    if let envelope = try? decoder.decode(CustomerArrayEnvelope.self, from: data) {
        return envelope.customers
    }

    if let obj = try? JSONSerialization.jsonObject(with: data),
       let dict = obj as? [String: Any]
    {
        let keys = dict.keys.sorted()
        throw AmplexAPIError.unexpectedJSONShape(
            "Unexpected customer JSON shape. Top-level keys: \(keys.joined(separator: ", "))."
        )
    }

    throw AmplexAPIError.unexpectedJSONShape("Unexpected customer JSON shape.")
}

private struct CustomerArrayEnvelope: Decodable {
    let customers: [Customer]

    enum CodingKeys: String, CodingKey {
        case customers
        case data
        case items
        case result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.customers) {
            customers = try container.decode([Customer].self, forKey: .customers)
            return
        }
        if container.contains(.data) {
            customers = try container.decode([Customer].self, forKey: .data)
            return
        }
        if container.contains(.items) {
            customers = try container.decode([Customer].self, forKey: .items)
            return
        }
        if container.contains(.result) {
            customers = try container.decode([Customer].self, forKey: .result)
            return
        }

        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: container.codingPath,
                debugDescription: "No recognized customer array key found."
            )
        )
    }
}

private func decodeControllers(from data: Data) throws -> [Controller] {
    let decoder = JSONDecoder()

    // Shape A (as in docs): a plain array of controllers
    if let controllers = try? decoder.decode([Controller].self, from: data) {
        return controllers
    }

    // Shape B: wrapper object, e.g. { "data": [ ... ] } / { "controllers": [ ... ] }
    if let envelope = try? decoder.decode(ControllerArrayEnvelope.self, from: data) {
        return envelope.controllers
    }

    // Shape C: customerId → controllers mapping, e.g. { "13": [ ... ], "17": [ ... ] }
    if let mapped = try? decoder.decode([String: [Controller]].self, from: data) {
        return mapped.values.flatMap { $0 }
    }

    // Shape D: customerId → controllers mapping without customerId inside each controller,
    // e.g. { "13": [ { "id": "..." }, ... ] }
    if let mapped = try? decoder.decode([String: [ControllerNoCustomerId]].self, from: data) {
        var out: [Controller] = []
        out.reserveCapacity(mapped.values.reduce(0) { $0 + $1.count })

        for (key, controllers) in mapped {
            guard let customerId = Int(key) else { continue }
            out.append(contentsOf: controllers.map {
                Controller(
                    online: $0.online,
                    timestamp: $0.timestamp,
                    customerId: customerId,
                    name: $0.name,
                    serial: $0.serial,
                    type: $0.type,
                    cid: $0.cid,
                    meters: $0.meters,
                    latitude: $0.latitude,
                    longitude: $0.longitude
                )
            })
        }

        if out.isEmpty == false {
            return out
        }
    }

    // As a last resort, parse top-level keys to aid debugging.
    if let obj = try? JSONSerialization.jsonObject(with: data),
       let dict = obj as? [String: Any]
    {
        let keys = dict.keys.sorted()
        throw AmplexAPIError.unexpectedJSONShape(
            "Unexpected controller JSON shape. Top-level keys: \(keys.joined(separator: ", "))."
        )
    }

    throw AmplexAPIError.unexpectedJSONShape("Unexpected controller JSON shape.")
}

private struct ControllerArrayEnvelope: Decodable {
    let controllers: [Controller]

    enum CodingKeys: String, CodingKey {
        case controllers
        case data
        case items
        case result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.controllers) {
            controllers = try container.decode([Controller].self, forKey: .controllers)
            return
        }
        if container.contains(.data) {
            controllers = try container.decode([Controller].self, forKey: .data)
            return
        }
        if container.contains(.items) {
            controllers = try container.decode([Controller].self, forKey: .items)
            return
        }
        if container.contains(.result) {
            controllers = try container.decode([Controller].self, forKey: .result)
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: container.codingPath,
                debugDescription: "No recognized controller array key found."
            )
        )
    }
}

private struct ControllerNoCustomerId: Decodable {
    let online: Bool?
    let timestamp: Int64?
    let name: String?
    let serial: String
    let type: String?
    let cid: ControllerCID?
    let meters: [ControllerMeter]?
    let latitude: Double?
    let longitude: Double?

    enum CodingKeys: String, CodingKey {
        case online
        case timestamp
        case name
        case serial = "id"
        case type
        case cid
        case meters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = try c.decodeIfPresent(Bool.self, forKey: .online)
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        serial = try c.decode(String.self, forKey: .serial)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        cid = try c.decodeIfPresent(ControllerCID.self, forKey: .cid)
        meters = try c.decodeIfPresent([ControllerMeter].self, forKey: .meters)
        let coordinate = NodeCoordinateDecoder.extract(from: decoder)
        latitude = coordinate?.latitude
        longitude = coordinate?.longitude
    }
}

/// Best-effort extraction of a geographic coordinate from an arbitrary node JSON object.
///
/// GridLight servers may expose the location under a variety of key names or as a nested
/// object/array. Rather than hard-code one schema, we scan for the common shapes:
/// flat keys (latitude/lat, longitude/lng/lon/long) and a nested container
/// (location/position/gps/coordinate(s)/geo/geometry) holding either the same flat keys
/// or a two-element array.
// MARK: - Node tree (gateway `node` endpoint)

/// A node in the gateway node tree. Leaf nodes carry a geographic `location`
/// (EWKT, e.g. "SRID=4326;POINT(lon lat)"); group nodes have a null location and children.
struct GLNode: Decodable {
    let id: Int?
    let customerId: Int?
    let name: String?
    let location: String?
    let leaf: Bool?
    let children: [GLNode]?
    let meters: [GLNodeMeter]?
    let segments: [GLNodeSegment]?

    /// Parsed WGS84 coordinate from the EWKT `location` string, if present and valid.
    var coordinate: (latitude: Double, longitude: Double)? {
        guard let location else { return nil }
        return GLNode.parseEWKTPoint(location)
    }

    /// Controller serials referenced by this node's meters and segments,
    /// used to determine the module type for coloring.
    var controllerSerials: [String] {
        var serials: [String] = []
        for meter in meters ?? [] {
            if let controller = meter.controller, controller.isEmpty == false { serials.append(controller) }
        }
        for segment in segments ?? [] {
            if let controller = segment.controller, controller.isEmpty == false { serials.append(controller) }
        }
        return serials
    }

    /// Parses "SRID=4326;POINT(<lon> <lat>)" (case-insensitive) into (latitude, longitude).
    /// Note: WKT POINT order is (x=longitude, y=latitude).
    static func parseEWKTPoint(_ raw: String) -> (latitude: Double, longitude: Double)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let openParen = text.firstIndex(of: "("),
              let closeParen = text.firstIndex(of: ")"),
              openParen < closeParen else { return nil }

        let inside = text[text.index(after: openParen)..<closeParen]
        let components = inside
            .split(whereSeparator: { $0 == " " || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard components.count >= 2,
              let longitude = Double(components[0]),
              let latitude = Double(components[1]) else { return nil }

        return NodeCoordinateDecoder.validate(latitude: latitude, longitude: longitude)
    }
}

struct GLNodeMeter: Decodable {
    let controller: String?

    enum CodingKeys: String, CodingKey { case controller }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let string = try? c.decodeIfPresent(String.self, forKey: .controller) {
            controller = string
        } else if let int = try? c.decodeIfPresent(Int.self, forKey: .controller) {
            controller = String(int)
        } else {
            controller = nil
        }
    }
}

struct GLNodeSegment: Decodable {
    let controller: String?
    let type: String?

    enum CodingKeys: String, CodingKey { case controller, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let string = try? c.decodeIfPresent(String.self, forKey: .controller) {
            controller = string
        } else if let int = try? c.decodeIfPresent(Int.self, forKey: .controller) {
            controller = String(int)
        } else {
            controller = nil
        }
        type = try? c.decodeIfPresent(String.self, forKey: .type)
    }
}

/// The node endpoint returns either a single root node (with `children`), an array of roots,
/// or an envelope. Normalizes all shapes to a list of root nodes.
func decodeNodeRoots(from data: Data) -> [GLNode] {
    let decoder = JSONDecoder()
    if let array = try? decoder.decode([GLNode].self, from: data), array.isEmpty == false {
        return array
    }
    if let root = try? decoder.decode(GLNode.self, from: data) {
        return [root]
    }
    return []
}

/// Depth-first flattening of the node tree into a flat list.
func flattenNodes(_ roots: [GLNode]) -> [GLNode] {
    var result: [GLNode] = []
    func visit(_ node: GLNode) {
        result.append(node)
        for child in node.children ?? [] { visit(child) }
    }
    for root in roots { visit(root) }
    return result
}

/// Maps controller serials (raw + normalized unit serial + cid serial) to their module type,
/// preferring a concrete classification over `.unknown` when the same serial appears twice.
func buildModuleTypeMap(from controllers: [Controller]) -> [String: ModuleType] {
    var map: [String: ModuleType] = [:]
    func record(_ key: String, _ type: ModuleType) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return }
        if let existing = map[trimmed], existing != .unknown { return }
        map[trimmed] = type
    }
    for controller in controllers {
        let type = ModuleClassifier.classify(controller: controller)
        record(controller.serial, type)
        record(Controller.unitSerialFromAnyID(controller.serial), type)
        record(controller.unitSerial, type)
        if let cidSerial = controller.cid?.serial {
            record(cidSerial, type)
            record(Controller.unitSerialFromAnyID(cidSerial), type)
        }
    }
    return map
}

/// Determines a node's module type from its controller serials, falling back to
/// serial/segment-based classification, then `.unknown`.
func resolveModuleType(for node: GLNode, moduleTypeBySerial: [String: ModuleType]) -> ModuleType {
    for serial in node.controllerSerials {
        if let type = moduleTypeBySerial[serial] ?? moduleTypeBySerial[Controller.unitSerialFromAnyID(serial)],
           type != .unknown {
            return type
        }
    }
    for segment in node.segments ?? [] {
        guard let controller = segment.controller, controller.isEmpty == false else { continue }
        let synthetic = Segment(id: 0, customerId: node.customerId ?? 0, controller: controller, type: segment.type)
        let type = ModuleClassifier.classify(segment: synthetic)
        if type != .unknown { return type }
    }
    for serial in node.controllerSerials {
        let synthetic = Controller(
            online: nil, timestamp: nil, customerId: node.customerId ?? 0,
            name: nil, serial: serial, type: nil, cid: nil, meters: nil
        )
        let type = ModuleClassifier.classify(controller: synthetic)
        if type != .unknown { return type }
    }
    return .unknown
}

enum NodeCoordinateDecoder {
    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
    }

    private static let latitudeKeys: Set<String> = ["latitude", "lat"]
    private static let longitudeKeys: Set<String> = ["longitude", "lng", "lon", "long"]
    private static let nestedKeys: Set<String> = [
        "location", "position", "pos", "gps", "coordinate", "coordinates",
        "coord", "coords", "geo", "geometry", "geolocation", "loc"
    ]

    static func extract(from decoder: Decoder) -> (latitude: Double, longitude: Double)? {
        guard let container = try? decoder.container(keyedBy: DynamicKey.self) else { return nil }
        return extract(from: container)
    }

    private static func extract(from container: KeyedDecodingContainer<DynamicKey>) -> (latitude: Double, longitude: Double)? {
        var keysByName: [String: DynamicKey] = [:]
        for key in container.allKeys {
            keysByName[key.stringValue.lowercased()] = key
        }

        if let lat = firstDouble(in: container, keysByName: keysByName, candidates: latitudeKeys),
           let lon = firstDouble(in: container, keysByName: keysByName, candidates: longitudeKeys) {
            return validate(latitude: lat, longitude: lon)
        }

        // Descend into a nested location container (object or array form).
        for name in nestedKeys {
            guard let key = keysByName[name] else { continue }
            if let nested = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: key),
               let found = extract(from: nested) {
                return found
            }
            if var array = try? container.nestedUnkeyedContainer(forKey: key),
               let found = extractFromArray(&array) {
                return found
            }
        }

        return nil
    }

    /// Interprets a two-number array as a coordinate. Order is ambiguous across servers,
    /// so we try [lat, lon] first and fall back to [lon, lat] if that isn't a valid coordinate.
    private static func extractFromArray(_ array: inout UnkeyedDecodingContainer) -> (latitude: Double, longitude: Double)? {
        guard let first = try? array.decode(Double.self),
              let second = try? array.decode(Double.self) else { return nil }
        return validate(latitude: first, longitude: second) ?? validate(latitude: second, longitude: first)
    }

    private static func firstDouble(
        in container: KeyedDecodingContainer<DynamicKey>,
        keysByName: [String: DynamicKey],
        candidates: Set<String>
    ) -> Double? {
        for name in candidates {
            guard let key = keysByName[name] else { continue }
            if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
                return value
            }
            if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
                return Double(value)
            }
            if let text = try? container.decodeIfPresent(String.self, forKey: key),
               let value = Double(text.replacingOccurrences(of: ",", with: ".")) {
                return value
            }
        }
        return nil
    }

    /// Rejects out-of-range values and the (0, 0) null-island sentinel that often indicates
    /// a missing rather than a real location.
    static func validate(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double)? {
        guard latitude.isFinite, longitude.isFinite else { return nil }
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }
        if latitude == 0 && longitude == 0 { return nil }
        return (latitude, longitude)
    }
}

struct Customer: Decodable, Identifiable {
    let id: Int
    let realmId: Int?
    let name: String
    let timezone: String?
    let serverDomain: String?

    private enum CodingKeys: String, CodingKey {
        case id, realmId, name, timezone, serverDomain
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        realmId = try? container.decodeIfPresent(Int.self, forKey: .realmId)
        // A single customer without a name must not make the whole customer list unreadable.
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        timezone = try? container.decodeIfPresent(String.self, forKey: .timezone)
        serverDomain = try? container.decodeIfPresent(String.self, forKey: .serverDomain)
    }
}

private func decodeSegments(from data: Data) throws -> [Segment] {
    let decoder = JSONDecoder()
    if let segments = try? decoder.decode([Segment].self, from: data) {
        return segments
    }
    if let envelope = try? decoder.decode(SegmentArrayEnvelope.self, from: data) {
        return envelope.segments
    }
    if let obj = try? JSONSerialization.jsonObject(with: data),
       let dict = obj as? [String: Any]
    {
        let keys = dict.keys.sorted()
        throw AmplexAPIError.unexpectedJSONShape(
            "Unexpected segment JSON shape. Top-level keys: \(keys.joined(separator: ", "))."
        )
    }
    throw AmplexAPIError.unexpectedJSONShape("Unexpected segment JSON shape.")
}

private struct SegmentArrayEnvelope: Decodable {
    let segments: [Segment]

    enum CodingKeys: String, CodingKey {
        case segments
        case data
        case items
        case result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.segments) {
            segments = try container.decode([Segment].self, forKey: .segments)
            return
        }
        if container.contains(.data) {
            segments = try container.decode([Segment].self, forKey: .data)
            return
        }
        if container.contains(.items) {
            segments = try container.decode([Segment].self, forKey: .items)
            return
        }
        if container.contains(.result) {
            segments = try container.decode([Segment].self, forKey: .result)
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: container.codingPath, debugDescription: "No recognized segment array key found.")
        )
    }
}

struct ControllerCID: Decodable {
    let serial: String?
    let endPointId: Int?
}

struct ControllerMeter: Decodable {
    let meterId: Int?
    let validFrom: Int64?
    let validTo: Int64?

    private var validToIsOpenEnded: Bool {
        guard let validTo else { return true }
        // GridLight often uses a far-future sentinel for open-ended validity.
        return validTo > 4_000_000_000_000
    }

    func isConfigured(at date: Date) -> Bool {
        let nowMs = Int64(date.timeIntervalSince1970 * 1000.0)
        if let from = validFrom, from > nowMs { return false }
        if let to = validTo, validToIsOpenEnded == false, to <= nowMs { return false }
        return true
    }
}

struct Segment: Decodable, Identifiable {
    let id: Int
    let customerId: Int
    let controller: String
    let type: String?

    enum CodingKeys: String, CodingKey {
        case id
        case customerId
        case controller
        case type
    }

    var unitSerial: String {
        Controller.unitSerialFromAnyID(controller)
    }
}

private func decodeMeters(from data: Data) throws -> [Meter] {
    let decoder = JSONDecoder()
    if let meters = try? decoder.decode([Meter].self, from: data) {
        return meters
    }
    if let envelope = try? decoder.decode(MeterArrayEnvelope.self, from: data) {
        return envelope.meters
    }
    if let obj = try? JSONSerialization.jsonObject(with: data),
       let dict = obj as? [String: Any]
    {
        let keys = dict.keys.sorted()
        throw AmplexAPIError.unexpectedJSONShape(
            "Unexpected meter JSON shape. Top-level keys: \(keys.joined(separator: ", "))."
        )
    }
    throw AmplexAPIError.unexpectedJSONShape("Unexpected meter JSON shape.")
}

private struct MeterArrayEnvelope: Decodable {
    let meters: [Meter]

    enum CodingKeys: String, CodingKey {
        case meters
        case data
        case items
        case result
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.meters) {
            meters = try container.decode([Meter].self, forKey: .meters)
            return
        }
        if container.contains(.data) {
            meters = try container.decode([Meter].self, forKey: .data)
            return
        }
        if container.contains(.items) {
            meters = try container.decode([Meter].self, forKey: .items)
            return
        }
        if container.contains(.result) {
            meters = try container.decode([Meter].self, forKey: .result)
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: container.codingPath, debugDescription: "No recognized meter array key found.")
        )
    }
}

struct Controller: Decodable, Identifiable {
    var id: String { serial }

    let online: Bool?
    let timestamp: Int64?
    let customerId: Int
    let name: String?
    let serial: String
    let type: String?
    let cid: ControllerCID?
    let meters: [ControllerMeter]?
    let latitude: Double?
    let longitude: Double?

    enum CodingKeys: String, CodingKey {
        case online
        case timestamp
        case customerId
        case name
        case serial = "id"
        case type
        case cid
        case meters
    }

    /// Memberwise initializer (retained because the custom `init(from:)` below
    /// suppresses the compiler-synthesized one). Coordinates default to nil.
    init(
        online: Bool?,
        timestamp: Int64?,
        customerId: Int,
        name: String?,
        serial: String,
        type: String?,
        cid: ControllerCID?,
        meters: [ControllerMeter]?,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.online = online
        self.timestamp = timestamp
        self.customerId = customerId
        self.name = name
        self.serial = serial
        self.type = type
        self.cid = cid
        self.meters = meters
        self.latitude = latitude
        self.longitude = longitude
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = try c.decodeIfPresent(Bool.self, forKey: .online)
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp)
        customerId = try c.decode(Int.self, forKey: .customerId)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        serial = try c.decode(String.self, forKey: .serial)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        cid = try c.decodeIfPresent(ControllerCID.self, forKey: .cid)
        meters = try c.decodeIfPresent([ControllerMeter].self, forKey: .meters)
        let coordinate = NodeCoordinateDecoder.extract(from: decoder)
        latitude = coordinate?.latitude
        longitude = coordinate?.longitude
    }

    /// The node's geographic coordinate, if the server reported a valid one.
    var coordinate: (latitude: Double, longitude: Double)? {
        guard let latitude, let longitude else { return nil }
        return NodeCoordinateDecoder.validate(latitude: latitude, longitude: longitude)
    }

    /// Best-effort: a stable physical "control unit" serial.
    /// Some servers return ids like "2400200052.1"/"2400200052.2" where the suffix is a sub-node/segment.
    var unitSerial: String {
        if let s = cid?.serial?.trimmingCharacters(in: .whitespacesAndNewlines), s.isEmpty == false {
            return Controller.unitSerialFromAnyID(s)
        }
        return Controller.unitSerialFromAnyID(serial)
    }

    static func unitSerialFromAnyID(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else { return id }

        // 1) Prefer leading digits (e.g. "2400200052.1" -> "2400200052").
        var leadingDigits = ""
        leadingDigits.reserveCapacity(trimmed.count)
        for ch in trimmed {
            if ch.isNumber {
                leadingDigits.append(ch)
            } else {
                break
            }
        }
        if leadingDigits.isEmpty == false {
            return leadingDigits
        }

        // 2) If id has a non-digit prefix, extract the longest contiguous digit run.
        // Example: "controller-2400200052.1" -> "2400200052".
        var current = ""
        var best = ""
        current.reserveCapacity(trimmed.count)
        best.reserveCapacity(trimmed.count)
        for ch in trimmed {
            if ch.isNumber {
                current.append(ch)
            } else {
                if current.count > best.count {
                    best = current
                }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count > best.count {
            best = current
        }

        // Avoid replacing ids with tiny digit fragments such as endpoint ids.
        if best.count >= 6 {
            return best
        }

        return trimmed
    }
}

struct Meter: Decodable {
    let meterId: Int?
    let customerId: Int?
    let nodeId: String?
    let endPointId: Int?
    let validFrom: Int64?
    let validTo: Int64?

    enum CodingKeys: String, CodingKey {
        case meterId
        case meterid
        case id
        case customerId
        case customerid
        case customer_id
        case customer
        case nodeId
        case nodeid
        case node
        case node_id
        case controllerId
        case controllerID
        case endPointId
        case endpointId
        case endpointid
        case end_point_id
        case validFrom
        case valid_from
        case validTo
        case valid_to
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        meterId = c.decodeFirstInt(forKeys: [.meterId, .meterid, .id])
        customerId = c.decodeFirstInt(forKeys: [.customerId, .customerid, .customer_id, .customer])
        nodeId = c.decodeFirstString(forKeys: [.nodeId, .nodeid, .node, .node_id, .controllerId, .controllerID])
        endPointId = c.decodeFirstInt(forKeys: [.endPointId, .endpointId, .endpointid, .end_point_id])
        validFrom = c.decodeFirstInt64(forKeys: [.validFrom, .valid_from])
        validTo = c.decodeFirstInt64(forKeys: [.validTo, .valid_to])
    }

    var unitSerial: String? {
        guard let nodeId, nodeId.isEmpty == false else { return nil }
        return Controller.unitSerialFromAnyID(nodeId)
    }

    func isConfigured(at date: Date) -> Bool {
        let nowSeconds = Int64(date.timeIntervalSince1970)
        let nowMs = Int64(date.timeIntervalSince1970 * 1000.0)

        func isFuture(_ value: Int64) -> Bool {
            if value <= 0 { return false }
            // Heuristic: values above 1e11 are epoch milliseconds.
            return value > 100_000_000_000 ? value > nowMs : value > nowSeconds
        }

        func isExpired(_ value: Int64) -> Bool {
            if value <= 0 { return false }
            // Heuristic: values above 1e11 are epoch milliseconds.
            return value > 100_000_000_000 ? value <= nowMs : value <= nowSeconds
        }

        if let from = validFrom, isFuture(from) { return false }
        if let to = validTo, isExpired(to) { return false }
        return true
    }
}

private extension KeyedDecodingContainer where Key == Meter.CodingKeys {
    func decodeFirstString(forKeys keys: [Key]) -> String? {
        for key in keys {
            if let stringValue = try? decodeIfPresent(String.self, forKey: key) {
                return stringValue
            }
            if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
                return String(intValue)
            }
            if let int64Value = try? decodeIfPresent(Int64.self, forKey: key) {
                return String(int64Value)
            }
        }
        return nil
    }

    func decodeFirstInt(forKeys keys: [Key]) -> Int? {
        for key in keys {
            if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
                return intValue
            }
            if let int64Value = try? decodeIfPresent(Int64.self, forKey: key) {
                return Int(int64Value)
            }
            if let stringValue = try? decodeIfPresent(String.self, forKey: key),
               let intValue = Int(stringValue)
            {
                return intValue
            }
        }
        return nil
    }

    func decodeFirstInt64(forKeys keys: [Key]) -> Int64? {
        for key in keys {
            if let int64Value = try? decodeIfPresent(Int64.self, forKey: key) {
                return int64Value
            }
            if let intValue = try? decodeIfPresent(Int.self, forKey: key) {
                return Int64(intValue)
            }
            if let stringValue = try? decodeIfPresent(String.self, forKey: key),
               let int64Value = Int64(stringValue)
            {
                return int64Value
            }
        }
        return nil
    }
}

