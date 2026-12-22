import Foundation

enum ModuleType: String, CaseIterable, Codable, Hashable {
    case ampIO
    case amsCPU
    case amsCPU_IO
    case gridCPU_LTE
    case gridCPU_LoRa
    case gridDOT_LTE
    case gridDOT_LoRa
    case gridDOT_Radar
    case unknown

    var displayName: String {
        switch self {
        case .ampIO: return "AmpIO"
        case .amsCPU: return "AmsCPU"
        case .amsCPU_IO: return "AmsCPU-IO"
        case .gridCPU_LTE: return "gridCPU-LTE"
        case .gridCPU_LoRa: return "gridCPU-LoRa"
        case .gridDOT_LTE: return "gridDOT-LTE"
        case .gridDOT_LoRa: return "gridDOT-LoRa"
        case .gridDOT_Radar: return "gridDOT-Radar"
        case .unknown: return "Unknown"
        }
    }

    static func fromDisplayName(_ name: String) -> ModuleType? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModuleType.allCases.first(where: { $0.displayName.caseInsensitiveCompare(trimmed) == .orderedSame })
    }
}

enum ModuleClassifier {
    // We currently do not have reliable serial coverage for AmsCPU-IO, so hide it from UI breakdown tables.
    static let hiddenDisplayNames: Set<String> = [ModuleType.amsCPU_IO.displayName]

    static let displayOrder: [ModuleType] = [
        .ampIO,
        .amsCPU,
        .gridCPU_LTE,
        .gridCPU_LoRa,
        .gridDOT_LTE,
        .gridDOT_LoRa,
        .gridDOT_Radar,
        .unknown
    ]

    static func classify(controller: Controller) -> ModuleType {
        classify(serial: controller.unitSerial, type: controller.type)
    }

    static func classify(segment: Segment) -> ModuleType {
        classify(serial: segment.unitSerial, type: segment.type)
    }

    /// The module type implied by a serial number alone, from the known Grid serial ranges.
    static func typeFromSerialRange(_ serial: String) -> ModuleType? {
        guard let serialInt = Int(serial) else { return nil }
        // LTE
        if inRange(serialInt, 2900100000, 2900199999) { return .gridDOT_LTE }
        if inRange(serialInt, 2900200000, 2900299999) { return .gridCPU_LTE }
        // LoRa
        if inRange(serialInt, 2400100000, 2400199999) { return .gridDOT_LoRa }
        if inRange(serialInt, 2400200000, 2400209999) { return .gridCPU_LoRa }
        if inRange(serialInt, 2400290000, 2400299999) { return .gridDOT_LoRa } // observed in installations export
        return nil
    }

    /// Classifies a unit from its serial number and the type the server reports.
    /// Controllers and segments share this, so the same unit always gets the same type.
    static func classify(serial: String, type: String?) -> ModuleType {
        let serialLower = serial.lowercased()
        let foldedType: String? = {
            guard let t = type?.trimmingCharacters(in: .whitespacesAndNewlines), t.isEmpty == false else { return nil }
            return t
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
        }()

        // An explicit radar type is more specific than a serial range: radar units
        // share the gridDOT ranges and could otherwise never be told apart.
        if foldedType?.contains("radar") == true { return .gridDOT_Radar }

        // Some installations report a generic type (e.g. "AmsCPU") even for gridDOT/gridCPU,
        // so the Grid serial ranges come before the reported type.
        if let fromRange = typeFromSerialRange(serial) { return fromRange }

        // AmpIO is reliably reported via type.
        if foldedType == "ampio" { return .ampIO }

        // GridLight UI export uses Type = gridDOT/gridCPU and serial prefix 24/29 for LoRa/LTE.
        if foldedType?.contains("griddot") == true {
            return serialLower.hasPrefix("24") ? .gridDOT_LoRa : .gridDOT_LTE
        }
        if foldedType?.contains("gridcpu") == true {
            return serialLower.hasPrefix("24") ? .gridCPU_LoRa : .gridCPU_LTE
        }

        // AmsCPU family (serial prefix 2004, or explicit type).
        if foldedType == "amscpuio" { return .amsCPU_IO }
        if serialLower.hasPrefix("2004") { return .amsCPU }
        if foldedType == "amscpu" { return .amsCPU }

        return .unknown
    }

    static func orderedCounts(from counts: [ModuleType: Int]) -> [(type: ModuleType, count: Int)] {
        displayOrder.compactMap { t in
            guard let c = counts[t], c > 0 else { return nil }
            return (type: t, count: c)
        }
    }

    /// Parsed counts per JSON text. The same few texts occur in thousands of snapshots and
    /// are read on every screen update, so parsing each one only once matters.
    private static var parsedCountsCache: [String: [(name: String, count: Int)]] = [:]

    static func orderedCounts(fromJSON json: String?) -> [(name: String, count: Int)] {
        guard let json, json.isEmpty == false else { return [] }
        if let cached = parsedCountsCache[json] { return cached }
        let parsed = parseOrderedCounts(json)
        if parsedCountsCache.count > 20_000 { parsedCountsCache.removeAll(keepingCapacity: true) }
        parsedCountsCache[json] = parsed
        return parsed
    }

    private static func parseOrderedCounts(_ json: String) -> [(name: String, count: Int)] {
        guard let data = json.data(using: .utf8) else { return [] }
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any]
        else { return [] }

        var counts: [String: Int] = [:]
        counts.reserveCapacity(dict.count)

        for (k, v) in dict {
            if let i = v as? Int {
                counts[k] = i
            } else if let n = v as? NSNumber {
                counts[k] = n.intValue
            }
        }

        var used = Set<String>()
        var out: [(name: String, count: Int)] = []

        for t in displayOrder {
            let key = t.displayName
            if let c = counts[key], c > 0 {
                out.append((name: key, count: c))
                used.insert(key)
            }
        }

        // Any unexpected keys (future module types) go last.
        for key in counts.keys.sorted() where used.contains(key) == false {
            if hiddenDisplayNames.contains(key) { continue }
            if let c = counts[key], c > 0 {
                out.append((name: key, count: c))
            }
        }

        return out
    }

    static func summaryString(from counts: [ModuleType: Int]) -> String {
        let parts = displayOrder.compactMap { t -> String? in
            guard let c = counts[t], c > 0 else { return nil }
            return "\(t.displayName): \(c)"
        }
        return parts.joined(separator: ", ")
    }

    static func encodeCountsJSON(_ counts: [ModuleType: Int]) -> String? {
        let keyed = Dictionary(uniqueKeysWithValues: counts.map { ($0.key.displayName, $0.value) })
        guard let data = try? JSONSerialization.data(withJSONObject: keyed, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    fileprivate static func inRange(_ value: Int, _ min: Int, _ max: Int) -> Bool {
        value >= min && value <= max
    }
}

