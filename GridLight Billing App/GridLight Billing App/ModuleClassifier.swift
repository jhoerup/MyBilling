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
        let serial = controller.unitSerial
        let serialLower = serial.lowercased()

        let foldedType: String? = {
            guard let t = controller.type?.trimmingCharacters(in: .whitespacesAndNewlines), t.isEmpty == false else { return nil }
            return t
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
        }()

        // AmsCPU serial numbers start with 2004 (per Amplex convention).
        if serialLower.hasPrefix("2004") {
            if let foldedType, (foldedType == "amscpu-io" || foldedType == "amscpuio") { return .amsCPU_IO }
            return .amsCPU
        }

        // AmpIO is reliably reported via type.
        if let foldedType, foldedType == "ampio" {
            return .ampIO
        }

        // Grid families: classify primarily by serial ranges, because some servers report a generic
        // `type` (often "AmsCPU") even for gridDOT/gridCPU.
        if let serialInt = Int(serial) {
            // LTE
            if inRange(serialInt, 2900100000, 2900199999) { return .gridDOT_LTE }
            if inRange(serialInt, 2900200000, 2900299999) { return .gridCPU_LTE }

            // LoRa
            if inRange(serialInt, 2400100000, 2400199999) { return .gridDOT_LoRa }
            if inRange(serialInt, 2400200000, 2400209999) { return .gridCPU_LoRa }
            if inRange(serialInt, 2400290000, 2400299999) { return .gridDOT_LoRa } // observed in installations export
        }

        // Last-resort: trust type for AmsCPU if present (some non-2004 serials may be legacy).
        if let foldedType {
            if foldedType.contains("griddot") {
                if foldedType.contains("radar") { return .gridDOT_Radar }
                if serialLower.hasPrefix("24") { return .gridDOT_LoRa }
                if serialLower.hasPrefix("29") { return .gridDOT_LTE }
                return .gridDOT_LTE
            }
            if foldedType.contains("gridcpu") {
                if serialLower.hasPrefix("24") { return .gridCPU_LoRa }
                if serialLower.hasPrefix("29") { return .gridCPU_LTE }
                return .gridCPU_LTE
            }
            if foldedType == "amscpu" { return .amsCPU }
            if foldedType == "amscpuio" { return .amsCPU_IO }
            if foldedType.contains("radar") { return .gridDOT_Radar }
        }

        return .unknown
    }

    static func classify(segment: Segment) -> ModuleType {
        let serial = segment.unitSerial
        let serialLower = serial.lowercased()

        let foldedType: String? = {
            guard let t = segment.type?.trimmingCharacters(in: .whitespacesAndNewlines), t.isEmpty == false else { return nil }
            return t.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
        }()

        // IMPORTANT: Some installations report a generic segment type (e.g. "AmsCPU") even for gridDOT/gridCPU.
        // Always prefer serial-based Grid classification first.
        if let serialInt = Int(serial) {
            // LTE
            if inRange(serialInt, 2900100000, 2900199999) { return .gridDOT_LTE }
            if inRange(serialInt, 2900200000, 2900299999) { return .gridCPU_LTE }

            // LoRa
            if inRange(serialInt, 2400100000, 2400199999) { return .gridDOT_LoRa }
            if inRange(serialInt, 2400200000, 2400209999) { return .gridCPU_LoRa }
            if inRange(serialInt, 2400290000, 2400299999) { return .gridDOT_LoRa }
        }

        if foldedType == "ampio" { return .ampIO }

        // GridLight UI export uses Type = gridDOT/gridCPU and serial prefix 24/29 for LoRa/LTE.
        if foldedType?.contains("griddot") == true {
            if foldedType?.contains("radar") == true { return .gridDOT_Radar }
            return serialLower.hasPrefix("24") ? .gridDOT_LoRa : .gridDOT_LTE
        }
        if foldedType?.contains("gridcpu") == true {
            return serialLower.hasPrefix("24") ? .gridCPU_LoRa : .gridCPU_LTE
        }

        // AmsCPU family (serial prefix 2004, or explicit segment type).
        if foldedType == "amscpu-io" || foldedType == "amscpuio" { return .amsCPU_IO }
        if serialLower.hasPrefix("2004") { return .amsCPU }
        if foldedType == "amscpu" { return .amsCPU }

        // Last resort: if it looks like grid serial but type missing, assume dot/cpu by prefix bucket.
        if serialLower.hasPrefix("24") || serialLower.hasPrefix("29") {
            return .unknown
        }

        return .unknown
    }

    static func orderedCounts(from counts: [ModuleType: Int]) -> [(type: ModuleType, count: Int)] {
        displayOrder.compactMap { t in
            guard let c = counts[t], c > 0 else { return nil }
            return (type: t, count: c)
        }
    }

    static func orderedCounts(fromJSON json: String?) -> [(name: String, count: Int)] {
        guard let json, json.isEmpty == false, let data = json.data(using: .utf8) else { return [] }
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

