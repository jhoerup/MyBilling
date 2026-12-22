import SwiftUI
import SwiftData

struct PartnerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CustomerControllerSnapshot.capturedAt, order: .reverse) private var snapshots: [CustomerControllerSnapshot]
    @Query private var memberships: [PartnerCustomerMembership]

    let partner: Partner?

    @State private var name: String = ""
    @State private var selectedKeys = Set<String>() // "\(serverId)|\(customerId)"
    @State private var search: String = ""
    @State private var errorMessage: String?

    private struct CustomerOption: Identifiable {
        var id: String { key }
        let key: String
        let serverId: UUID
        let serverName: String
        let customerId: Int
        let customerName: String
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("Partner") {
                        TextField("Name", text: $name)
                    }

                    Section("Customers") {
                        TextField("Search", text: $search)
                        List {
                            ForEach(filteredOptions) { opt in
                                Toggle(isOn: Binding(
                                    get: { selectedKeys.contains(opt.key) },
                                    set: { newValue in
                                        if newValue { selectedKeys.insert(opt.key) } else { selectedKeys.remove(opt.key) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(opt.customerName) (\(opt.serverName))")
                                        Text("Customer ID \(opt.customerId)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.checkbox)
                            }
                        }
                        .frame(minHeight: 260)
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle(partner == nil ? "New partner" : "Edit partner")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let partner {
                    name = partner.name
                    let active = memberships.filter { $0.partnerId == partner.id && $0.validTo == nil }
                    selectedKeys = Set(active.map { "\($0.serverId.uuidString)|\($0.customerId)" })
                }
            }
        }
        .frame(minWidth: 720, minHeight: 560)
    }

    private var filteredOptions: [CustomerOption] {
        let options = allOptions
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.isEmpty == false else { return options }
        return options.filter {
            $0.customerName.localizedCaseInsensitiveContains(q) ||
            $0.serverName.localizedCaseInsensitiveContains(q) ||
            String($0.customerId).contains(q)
        }
    }

    private var allOptions: [CustomerOption] {
        // Use latest snapshot per (serverId, customerId) across all time to build the chooser.
        var bestByKey: [String: CustomerControllerSnapshot] = [:]
        for snap in snapshots {
            let key = "\(snap.serverId.uuidString)|\(snap.customerId)"
            if let existing = bestByKey[key] {
                if snap.capturedAt > existing.capturedAt { bestByKey[key] = snap }
            } else {
                bestByKey[key] = snap
            }
        }

        return bestByKey.values.map { snap in
            let key = "\(snap.serverId.uuidString)|\(snap.customerId)"
            return CustomerOption(
                key: key,
                serverId: snap.serverId,
                serverName: snap.serverName,
                customerId: snap.customerId,
                customerName: snap.customerName ?? "Customer \(snap.customerId)"
            )
        }
        .sorted { ($0.serverName, $0.customerName) < ($1.serverName, $1.customerName) }
    }

    private func save() {
        errorMessage = nil
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        // Membership changes count for the whole current day. Today's reading was usually taken
        // before the edit, and would otherwise not reflect it until the next refresh.
        let today = Calendar.current.startOfDay(for: now)

        let partnerObj: Partner
        if let partner {
            partner.name = trimmedName
            partner.updatedAt = now
            partnerObj = partner
        } else {
            let p = Partner(name: trimmedName, createdAt: now, updatedAt: now)
            modelContext.insert(p)
            partnerObj = p
        }

        // Close memberships that were deselected.
        let active = memberships.filter { $0.partnerId == partnerObj.id && $0.validTo == nil }
        for m in active {
            let key = "\(m.serverId.uuidString)|\(m.customerId)"
            if selectedKeys.contains(key) == false {
                // Never before the start, e.g. when a customer is added and removed the same day.
                m.validTo = max(today, m.validFrom)
                m.updatedAt = now
            } else if m.partnerName != partnerObj.name {
                // keep partner name in sync for history display
                m.partnerName = partnerObj.name
                m.updatedAt = now
            }
        }

        // Add memberships newly selected.
        let activeKeys = Set(active.map { "\($0.serverId.uuidString)|\($0.customerId)" })
        for key in selectedKeys.subtracting(activeKeys) {
            guard let opt = allOptions.first(where: { $0.key == key }) else { continue }
            modelContext.insert(
                PartnerCustomerMembership(
                    partnerId: partnerObj.id,
                    partnerName: partnerObj.name,
                    serverId: opt.serverId,
                    serverName: opt.serverName,
                    customerId: opt.customerId,
                    customerName: opt.customerName,
                    validFrom: today,
                    validTo: nil,
                    updatedAt: now
                )
            )
        }

        Task {
            await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
        }
        dismiss()
    }
}

