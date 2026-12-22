import Foundation
import Combine
import SwiftData

struct CustomerRow: Identifiable, Hashable {
    var id: Int { customerId }
    let customerId: Int
    let customerName: String?
    let controllerCount: Int
    let moduleCounts: [ModuleType: Int]
    let cMeterCount: Int
    let zMeterCount: Int
    /// How many of the meters were placed by estimate rather than matched to a unit.
    var estimatedMeterCount: Int = 0
    let capturedAt: Date
}

@MainActor
final class AppViewModel: ObservableObject {
    @Published var customerRowsByServer: [UUID: [CustomerRow]] = [:]
    @Published var isRefreshingServerIds: Set<UUID> = []
    @Published var lastErrorMessage: String?
    @Published var lastRefreshedAtByServer: [UUID: Date] = [:]

    /// The latest failure per server. Kept until that server refreshes successfully, so one
    /// server's error is not wiped out when the next server starts refreshing.
    private var errorMessagesByServer: [UUID: String] = [:]

    private func setError(_ message: String?, for server: GLServerConfig) {
        errorMessagesByServer[server.id] = message
        let messages = errorMessagesByServer.values.sorted()
        lastErrorMessage = messages.isEmpty ? nil : messages.joined(separator: "\n\n")
    }

    /// Runs an optional fetch. Connection problems and server errors are passed on, so a
    /// temporary outage aborts the refresh instead of being stored as "no data". Answers the
    /// server does not support (4xx, unknown JSON shape) still count as an empty list.
    private func fetchOptional<T>(_ operation: () async throws -> [T]) async throws -> [T] {
        do {
            return try await operation()
        } catch let AmplexAPIError.httpError(code, _) where code < 500 {
            return []
        } catch AmplexAPIError.unexpectedJSONShape {
            return []
        }
    }

    func refresh(server: GLServerConfig, modelContext: ModelContext) async {
        // A second refresh of the same server while one is running would store duplicate readings.
        guard isRefreshingServerIds.contains(server.id) == false else { return }
        isRefreshingServerIds.insert(server.id)
        defer { isRefreshingServerIds.remove(server.id) }

        do {
            guard let servicesRoot = server.servicesRootURL else { throw AmplexAPIError.invalidBaseURL }
            guard let apiKey = try Keychain.readAPIKey(serverId: server.id), apiKey.isEmpty == false else {
                throw AmplexAPIError.httpError(401, "Missing API key for \(server.name). Open Setup and add it.")
            }

            let client = AmplexAPIClient(servicesRoot: servicesRoot, apiKey: apiKey)
            _ = try await client.systemReady()

            let customers = try await client.fetchCustomersBestEffort()
            // The same ID can occur twice in a server's list; keep the first name.
            let namesByCustomerId = Dictionary(
                customers.filter { $0.name.isEmpty == false }.map { ($0.id, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )

            // Prefer fetching controllers per-customer for accurate "control unit" counts.
            // If we can't list customers, fall back to deriving customerIds from the all-customers endpoint.
            let customerIds: [Int]
            if customers.isEmpty == false {
                customerIds = Array(Set(customers.map(\.id))).sorted()
            } else {
                let all = try await client.fetchControllersAllCustomers()
                customerIds = Array(Set(all.map(\.customerId))).sorted()
            }

            let now = Date()
            var rows: [CustomerRow] = []
            rows.reserveCapacity(customerIds.count)
            var nodeLocations: [NodeLocation] = []
            let allMeters = try await fetchOptional { try await client.fetchMetersAllCustomersBestEffort() }
            let allMetersGroupedByCustomer = Dictionary(grouping: allMeters.compactMap { meter -> (Int, Meter)? in
                guard let customerId = meter.customerId else { return nil }
                return (customerId, meter)
            }, by: { $0.0 }).mapValues { $0.map(\.1) }
            let globalMetersHaveCustomerId = allMeters.contains { $0.customerId != nil }

            for customerId in customerIds {
                // GridLight UI "Control units" aligns with unique segment controllers, not the raw controller list.
                // Use segments to avoid over-counting.
                let segments = try await client.fetchSegments(customerId: customerId)
                let controllers = try await fetchOptional { try await client.fetchControllers(customerId: customerId) }
                let meters: [Meter]
                if allMeters.isEmpty == false, globalMetersHaveCustomerId {
                    meters = allMetersGroupedByCustomer[customerId] ?? []
                } else {
                    meters = try await fetchOptional { try await client.fetchMeters(customerId: customerId) }
                }

                // Collect node locations for the map from the gateway node tree.
                let moduleTypeBySerial = buildModuleTypeMap(from: controllers)
                let nodeRoots = (try? await client.fetchNodes(customerId: customerId)) ?? []
                for node in flattenNodes(nodeRoots) {
                    guard let coordinate = node.coordinate else { continue }
                    let moduleType = resolveModuleType(for: node, moduleTypeBySerial: moduleTypeBySerial)
                    let nodeSerial = node.controllerSerials.first ?? node.id.map(String.init) ?? "node"
                    nodeLocations.append(
                        NodeLocation(
                            serverId: server.id,
                            serverName: server.name,
                            customerId: node.customerId ?? customerId,
                            customerName: namesByCustomerId[node.customerId ?? customerId],
                            nodeId: node.id,
                            serial: nodeSerial,
                            name: node.name,
                            moduleTypeRaw: moduleType.rawValue,
                            latitude: coordinate.latitude,
                            longitude: coordinate.longitude,
                            capturedAt: now
                        )
                    )
                }

                // Group segments by physical control unit.
                var segmentsByUnit: [String: [Segment]] = [:]
                segmentsByUnit.reserveCapacity(segments.count)
                for s in segments {
                    segmentsByUnit[s.unitSerial, default: []].append(s)
                }
                var segmentUnitBySegmentId: [String: String] = [:]
                segmentUnitBySegmentId.reserveCapacity(segments.count)
                for s in segments {
                    segmentUnitBySegmentId[String(s.id)] = s.unitSerial
                }

                // One module per control unit: pick the most frequent classification across its segments.
                var moduleCounts: [ModuleType: Int] = [:]
                moduleCounts.reserveCapacity(ModuleType.allCases.count)
                var meteredUnitSerials: Set<String> = []
                meteredUnitSerials.reserveCapacity(controllers.count + meters.count)
                var meteredFallbackKeys: Set<String> = []
                meteredFallbackKeys.reserveCapacity(controllers.count + meters.count)
                var controllerModuleTypeByUnit: [String: ModuleType] = [:]
                controllerModuleTypeByUnit.reserveCapacity(controllers.count)
                var controllerModuleTypeByKey: [String: ModuleType] = [:]
                controllerModuleTypeByKey.reserveCapacity(controllers.count * 4)
                var controllerUnitsByEndpointId: [String: Set<String>] = [:]
                controllerUnitsByEndpointId.reserveCapacity(controllers.count)
                var segmentModuleTypeByUnit: [String: ModuleType] = [:]
                segmentModuleTypeByUnit.reserveCapacity(segmentsByUnit.count)
                var segmentModuleTypeByKey: [String: ModuleType] = [:]
                segmentModuleTypeByKey.reserveCapacity(segments.count * 2)
                let configuredMeters = meters.filter { $0.isConfigured(at: now) }
                let configuredGwMetersCount = configuredMeters.count
                var configuredMeterKeys: Set<String> = []
                configuredMeterKeys.reserveCapacity(configuredMeters.count * 3)
                for meter in configuredMeters {
                    guard let rawNodeId = meter.nodeId?.trimmingCharacters(in: .whitespacesAndNewlines), rawNodeId.isEmpty == false else { continue }
                    configuredMeterKeys.insert(rawNodeId)
                    configuredMeterKeys.insert(Controller.unitSerialFromAnyID(rawNodeId))
                    meteredFallbackKeys.insert(rawNodeId)
                    meteredFallbackKeys.insert(Controller.unitSerialFromAnyID(rawNodeId))
                    if let mappedUnit = segmentUnitBySegmentId[rawNodeId] {
                        meteredUnitSerials.insert(mappedUnit)
                    }
                }
                for meter in configuredMeters {
                    if let endPointId = meter.endPointId {
                        let endpointKey = String(endPointId)
                        configuredMeterKeys.insert(endpointKey)
                        meteredFallbackKeys.insert(endpointKey)
                    }
                }

                for controller in controllers {
                    let hasConfiguredMeterFromControllerPayload = controller.meters?.contains(where: { $0.isConfigured(at: now) }) == true

                    var controllerKeys: Set<String> = []
                    controllerKeys.reserveCapacity(6)
                    controllerKeys.insert(controller.serial)
                    controllerKeys.insert(Controller.unitSerialFromAnyID(controller.serial))
                    controllerKeys.insert(controller.unitSerial)
                    if let cidSerial = controller.cid?.serial?.trimmingCharacters(in: .whitespacesAndNewlines), cidSerial.isEmpty == false {
                        controllerKeys.insert(cidSerial)
                        controllerKeys.insert(Controller.unitSerialFromAnyID(cidSerial))
                    }
                    if let endPointId = controller.cid?.endPointId {
                        let endpointKey = String(endPointId)
                        controllerKeys.insert(endpointKey)
                        controllerUnitsByEndpointId[endpointKey, default: []].insert(controller.unitSerial)
                    }

                    let hasConfiguredMeterFromGW = controllerKeys.contains { configuredMeterKeys.contains($0) }
                    let hasConfiguredMeter = hasConfiguredMeterFromControllerPayload || hasConfiguredMeterFromGW
                    if hasConfiguredMeter {
                        meteredUnitSerials.insert(controller.unitSerial)
                    }

                    let controllerModuleType = ModuleClassifier.classify(controller: controller)
                    if let existing = controllerModuleTypeByUnit[controller.unitSerial] {
                        if existing == .unknown && controllerModuleType != .unknown {
                            controllerModuleTypeByUnit[controller.unitSerial] = controllerModuleType
                        }
                    } else {
                        controllerModuleTypeByUnit[controller.unitSerial] = controllerModuleType
                    }

                    for key in controllerKeys {
                        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard trimmed.isEmpty == false else { continue }
                        let normalized = Controller.unitSerialFromAnyID(trimmed)
                        if let existing = controllerModuleTypeByKey[trimmed] {
                            if existing == .unknown && controllerModuleType != .unknown {
                                controllerModuleTypeByKey[trimmed] = controllerModuleType
                            }
                        } else {
                            controllerModuleTypeByKey[trimmed] = controllerModuleType
                        }
                        if let existing = controllerModuleTypeByKey[normalized] {
                            if existing == .unknown && controllerModuleType != .unknown {
                                controllerModuleTypeByKey[normalized] = controllerModuleType
                            }
                        } else {
                            controllerModuleTypeByKey[normalized] = controllerModuleType
                        }
                    }
                }

                // Link endpoint ids from meter payload directly to known controller units.
                for meter in configuredMeters {
                    guard let endPointId = meter.endPointId else { continue }
                    let endpointKey = String(endPointId)
                    if let units = controllerUnitsByEndpointId[endpointKey] {
                        meteredUnitSerials.formUnion(units)
                    }
                }
                var cMeterCount = 0
                var zMeterCount = 0
                for unitSegments in segmentsByUnit.values {
                    var perUnit: [ModuleType: Int] = [:]
                    for seg in unitSegments {
                        let t = ModuleClassifier.classify(segment: seg)
                        perUnit[t, default: 0] += 1
                    }
                    // On a tie, prefer a known type and then the fixed display order. Dictionary
                    // order alone would let the result change from one app launch to the next.
                    func rank(_ type: ModuleType) -> Int {
                        if type == .unknown { return Int.max }
                        return ModuleClassifier.displayOrder.firstIndex(of: type) ?? (Int.max - 1)
                    }
                    let chosen = perUnit.max(by: { a, b in
                        a.value != b.value ? a.value < b.value : rank(a.key) > rank(b.key)
                    })?.key ?? .unknown
                    moduleCounts[chosen, default: 0] += 1
                    if let unitSerial = unitSegments.first?.unitSerial {
                        segmentModuleTypeByUnit[unitSerial] = chosen
                        segmentModuleTypeByKey[unitSerial] = chosen
                        segmentModuleTypeByKey[Controller.unitSerialFromAnyID(unitSerial)] = chosen
                    }
                    for seg in unitSegments {
                        let rawController = seg.controller.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard rawController.isEmpty == false else { continue }
                        segmentModuleTypeByKey[rawController] = chosen
                        segmentModuleTypeByKey[Controller.unitSerialFromAnyID(rawController)] = chosen
                    }
                }

                let meteredUnits = meteredUnitSerials
                var unmatchedMeterUnits = 0
                var countedCategoryKeys: Set<String> = []
                countedCategoryKeys.reserveCapacity(meteredUnits.count + meteredFallbackKeys.count)
                for unitSerial in meteredUnits {
                    let controllerType = controllerModuleTypeByUnit[unitSerial]
                        ?? controllerModuleTypeByKey[unitSerial]
                        ?? controllerModuleTypeByKey[Controller.unitSerialFromAnyID(unitSerial)]
                    let segmentType = segmentModuleTypeByUnit[unitSerial]
                        ?? segmentModuleTypeByKey[unitSerial]
                        ?? segmentModuleTypeByKey[Controller.unitSerialFromAnyID(unitSerial)]
                    let meterCategoryType: ModuleType = {
                        if let controllerType, controllerType != .unknown { return controllerType }
                        if let segmentType, segmentType != .unknown { return segmentType }
                        return ModuleClassifier.classify(serial: unitSerial, type: nil)
                    }()

                    switch meterCategoryType {
                    case .ampIO, .amsCPU, .amsCPU_IO, .gridCPU_LTE, .gridCPU_LoRa:
                        cMeterCount += 1
                        countedCategoryKeys.insert(unitSerial)
                    case .gridDOT_LTE, .gridDOT_LoRa, .gridDOT_Radar:
                        zMeterCount += 1
                        countedCategoryKeys.insert(unitSerial)
                    default:
                        unmatchedMeterUnits += 1
                    }
                }

                // Fallback path: meters that cannot be linked to a controller unit can still be categorized
                // from segment keys (raw/normalized controller id strings).
                for rawKey in meteredFallbackKeys {
                    guard countedCategoryKeys.contains(rawKey) == false else { continue }
                    let normalizedKey = Controller.unitSerialFromAnyID(rawKey)
                    guard countedCategoryKeys.contains(normalizedKey) == false else { continue }
                    let segmentType = segmentModuleTypeByKey[rawKey] ?? segmentModuleTypeByKey[normalizedKey]
                    guard let segmentType, segmentType != .unknown else { continue }
                    switch segmentType {
                    case .ampIO, .amsCPU, .amsCPU_IO, .gridCPU_LTE, .gridCPU_LoRa:
                        cMeterCount += 1
                        countedCategoryKeys.insert(normalizedKey)
                    case .gridDOT_LTE, .gridDOT_LoRa, .gridDOT_Radar:
                        zMeterCount += 1
                        countedCategoryKeys.insert(normalizedKey)
                    default:
                        break
                    }
                }

                // Final fallback: if mapping from meter->unit is weak, distribute unresolved meters
                // based on observed module composition for this customer.
                let controllerTypes = Array(controllerModuleTypeByUnit.values)
                var cEligibleFromControllers = 0
                var zEligibleFromControllers = 0
                for type in controllerTypes {
                    switch type {
                    case .ampIO, .amsCPU, .amsCPU_IO, .gridCPU_LTE, .gridCPU_LoRa:
                        cEligibleFromControllers += 1
                    case .gridDOT_LTE, .gridDOT_LoRa, .gridDOT_Radar:
                        zEligibleFromControllers += 1
                    default:
                        break
                    }
                }

                let cAmpIO: Int = moduleCounts[.ampIO] ?? 0
                let cAmsCPU: Int = moduleCounts[.amsCPU] ?? 0
                let cGridCPU_LTE: Int = moduleCounts[.gridCPU_LTE] ?? 0
                let cGridCPU_LoRa: Int = moduleCounts[.gridCPU_LoRa] ?? 0
                let cAmsCPU_IO: Int = moduleCounts[.amsCPU_IO] ?? 0
                let cEligibleFromModules = cAmpIO + cAmsCPU + cAmsCPU_IO + cGridCPU_LTE + cGridCPU_LoRa
                let zDOT_LTE: Int = moduleCounts[.gridDOT_LTE] ?? 0
                let zDOT_LoRa: Int = moduleCounts[.gridDOT_LoRa] ?? 0
                let zDOT_Radar: Int = moduleCounts[.gridDOT_Radar] ?? 0
                let zEligibleFromModules = zDOT_LTE + zDOT_LoRa + zDOT_Radar

                let cEligible = max(cEligibleFromControllers, cEligibleFromModules)
                let zEligible = max(zEligibleFromControllers, zEligibleFromModules)
                let totalEligible = cEligible + zEligible

                func proportionalSplit(total: Int, cWeight: Int, zWeight: Int) -> (Int, Int) {
                    guard total > 0 else { return (0, 0) }
                    let weightSum = cWeight + zWeight
                    guard weightSum > 0 else { return (0, 0) }
                    var cPart = Int((Double(total) * Double(cWeight) / Double(weightSum)).rounded())
                    cPart = min(max(0, cPart), total)
                    let zPart = total - cPart
                    return (cPart, zPart)
                }

                // Meters that could not be linked to a unit are distributed by the customer's
                // module composition. The number placed this way is stored with the reading,
                // so it is visible that part of the split is an estimate.
                var estimatedMeterCount = 0
                if unmatchedMeterUnits > 0 && totalEligible > 0 {
                    let cRoom = max(0, cEligible - cMeterCount)
                    let zRoom = max(0, zEligible - zMeterCount)
                    let fillable = min(unmatchedMeterUnits, cRoom + zRoom)
                    if fillable > 0 {
                        var (cAdd, zAdd) = proportionalSplit(total: fillable, cWeight: cRoom, zWeight: zRoom)
                        cAdd = min(cAdd, cRoom)
                        zAdd = min(zAdd, zRoom)
                        let leftover = fillable - (cAdd + zAdd)
                        if leftover > 0 {
                            let cExtra = min(leftover, cRoom - cAdd)
                            cAdd += cExtra
                            zAdd += min(leftover - cExtra, zRoom - zAdd)
                        }
                        cMeterCount += cAdd
                        zMeterCount += zAdd
                        estimatedMeterCount += cAdd + zAdd
                        unmatchedMeterUnits -= (cAdd + zAdd)
                    }
                }

                if cMeterCount == 0 && zMeterCount == 0 && configuredGwMetersCount > 0 && totalEligible > 0 {
                    let estimateTotal = min(configuredGwMetersCount, totalEligible)
                    let (cAdd, zAdd) = proportionalSplit(total: estimateTotal, cWeight: cEligible, zWeight: zEligible)
                    cMeterCount += cAdd
                    zMeterCount += zAdd
                    estimatedMeterCount += cAdd + zAdd
                }

#if DEBUG
                let configuredControllerMeters = controllers.reduce(0) { acc, controller in
                    acc + ((controller.meters?.contains(where: { $0.isConfigured(at: now) }) == true) ? 1 : 0)
                }
                let configuredGwMeters = configuredGwMetersCount
                let meteredUnitsMatched = meteredUnits.count
                let meterSource = (allMeters.isEmpty == false && globalMetersHaveCustomerId) ? "meter/all" : "meter/customer"
                print("Meter reconciliation server=\(server.name) customer=\(customerId) source=\(meterSource) configured(controller)=\(configuredControllerMeters) configured(gw)=\(configuredGwMeters) meteredUnits=\(meteredUnitsMatched) cMeters=\(cMeterCount) zMeters=\(zMeterCount) unmatched=\(unmatchedMeterUnits)")
#endif

                rows.append(
                    CustomerRow(
                        customerId: customerId,
                        customerName: namesByCustomerId[customerId],
                        controllerCount: segmentsByUnit.count,
                        moduleCounts: moduleCounts,
                        cMeterCount: cMeterCount,
                        zMeterCount: zMeterCount,
                        estimatedMeterCount: estimatedMeterCount,
                        capturedAt: now
                    )
                )
            }

            rows.sort(by: { $0.customerId < $1.customerId })

            // A server that had modules at the last refresh and now reports none at all has
            // answered with empty lists. Storing that would put a hole in the history, so the
            // refresh is discarded and the previous numbers are kept.
            let serverId = server.id
            let refreshedTotal = rows.reduce(0) { $0 + $1.moduleCounts.values.reduce(0, +) }
            if refreshedTotal == 0 {
                let stored = (try? modelContext.fetch(
                    FetchDescriptor<CustomerControllerSnapshot>(predicate: #Predicate { $0.serverId == serverId })
                )) ?? []
                let lastCapture = stored.map(\.capturedAt).max()
                let previousTotal = stored
                    .filter { $0.capturedAt == lastCapture }
                    .reduce(0) { $0 + SnapshotHistory.moduleTotal($1) }
                if previousTotal > 0 {
                    setError("""
                    “\(server.name)” returned no modules for any customer, although \(previousTotal) were registered at the last refresh.

                    The reading was not saved. Try refreshing again.
                    """, for: server)
                    return
                }
            }

            customerRowsByServer[server.id] = rows
            lastRefreshedAtByServer[server.id] = now

            for row in rows {
                let snapshot = CustomerControllerSnapshot(
                    serverId: server.id,
                    serverName: server.name,
                    customerId: row.customerId,
                    customerName: row.customerName,
                    controllerCount: row.controllerCount,
                    moduleCountsJSON: ModuleClassifier.encodeCountsJSON(row.moduleCounts),
                    cMeterCount: row.cMeterCount,
                    zMeterCount: row.zMeterCount,
                    estimatedMeterCount: row.estimatedMeterCount,
                    capturedAt: row.capturedAt
                )
                modelContext.insert(snapshot)
            }

            // Replace stored node locations for this server with the freshly fetched set.
            let existingLocations = (try? modelContext.fetch(
                FetchDescriptor<NodeLocation>(predicate: #Predicate { $0.serverId == serverId })
            )) ?? []
            for location in existingLocations {
                modelContext.delete(location)
            }
            for location in nodeLocations {
                modelContext.insert(location)
            }

            // If the server has handed out new customer IDs, move existing history,
            // partner memberships and billing links over to them (matched on customer name).
            CustomerIdentityReconciler.reconcile(modelContext: modelContext)
            setError(nil, for: server)
        } catch {
            setError(formatErrorMessage(error, server: server), for: server)
        }
    }

    func refreshAllEnabled(servers: [GLServerConfig], modelContext: ModelContext) async {
        for server in servers where server.isEnabled {
            await refresh(server: server, modelContext: modelContext)
        }
    }

    private func formatErrorMessage(_ error: Error, server: GLServerConfig) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotFindHost:
                return """
                Can’t resolve the hostname for “\(server.name)”.

                Check that the server host is correct and reachable from this Mac (VPN/DNS), or try using the server IP address in Setup.
                """
            case .cannotConnectToHost:
                return """
                Can’t connect to the host for “\(server.name)”.

                The server may be down, blocked by firewall/VPN, or the port/scheme may be wrong.
                """
            case .timedOut:
                return "Connection to “\(server.name)” timed out. Check VPN/network and try again."
            default:
                break
            }
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCannotFindHost {
            return """
            Can’t resolve the hostname for “\(server.name)”.

            Check that the server host is correct and reachable from this Mac (VPN/DNS), or try using the server IP address in Setup.
            """
        }

        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

