import SwiftUI
import SwiftData

struct BillingEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CustomerControllerSnapshot.capturedAt, order: .reverse) private var snapshots: [CustomerControllerSnapshot]
    @Query(sort: \Partner.name) private var partners: [Partner]

    @State private var economicCustomers: [EconomicCustomer] = []
    @State private var isLoadingEconomicCustomers = true
    @State private var loadError: String?

    @State private var economicSearch: String = ""
    @State private var selectedEconomicCustomer: EconomicCustomer?

    @State private var customerSearch: String = ""
    @State private var selectedCustomerKey: String? // "serverId|customerId"
    @State private var selectedPartnerId: UUID?

    @State private var errorMessage: String?

    // MARK: – Customer options (reuse PartnerEditorView pattern)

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
                    // Step 1: Pick e-conomic customer
                    Section("e-conomic Customer") {
                        if isLoadingEconomicCustomers {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Loading e-conomic customers...")
                            }
                        } else if let loadError {
                            Text(loadError).foregroundStyle(.red)
                        } else {
                            TextField("Search e-conomic customers", text: $economicSearch)
                            List {
                                ForEach(filteredEconomicCustomers) { ec in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ec.name)
                                            Text("Customer #\(ec.customerNumber)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if selectedEconomicCustomer?.customerNumber == ec.customerNumber {
                                            Image(systemName: "checkmark")
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        selectedEconomicCustomer = ec
                                    }
                                }
                            }
                            .frame(minHeight: 200)
                        }
                    }

                    // Step 2: Optionally link server-customer
                    Section("Link to App Customer (optional)") {
                        TextField("Search customers", text: $customerSearch)
                        List {
                            HStack {
                                Text("None")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if selectedCustomerKey == nil {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.blue)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { selectedCustomerKey = nil }

                            ForEach(filteredCustomerOptions) { opt in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(opt.customerName) (\(opt.serverName))")
                                        Text("Customer ID \(opt.customerId)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedCustomerKey == opt.key {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { selectedCustomerKey = opt.key }
                            }
                        }
                        .frame(minHeight: 140)
                    }

                    // Step 3: Optionally link partner
                    Section("Link to Partner (optional)") {
                        Picker("Partner", selection: $selectedPartnerId) {
                            Text("None").tag(UUID?.none)
                            ForEach(partners) { partner in
                                Text(partner.name).tag(UUID?.some(partner.id))
                            }
                        }
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage).foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("New Billing Customer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Save") { save() }
                        .disabled(selectedEconomicCustomer == nil)
                }
            }
            .task {
                await loadEconomicCustomers()
            }
        }
        .frame(minWidth: 720, minHeight: 600)
    }

    // MARK: – Loading

    private func loadEconomicCustomers() async {
        do {
            let client = try EconomicAPIClient.fromKeychain()
            economicCustomers = try await client.fetchAllCustomers()
            isLoadingEconomicCustomers = false
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            isLoadingEconomicCustomers = false
        }
    }

    // MARK: – Filtering

    private var filteredEconomicCustomers: [EconomicCustomer] {
        let q = economicSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return economicCustomers }
        return economicCustomers.filter {
            $0.name.localizedCaseInsensitiveContains(q) ||
            String($0.customerNumber).contains(q)
        }
    }

    private var allCustomerOptions: [CustomerOption] {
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

    private var filteredCustomerOptions: [CustomerOption] {
        let q = customerSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return allCustomerOptions }
        return allCustomerOptions.filter {
            $0.customerName.localizedCaseInsensitiveContains(q) ||
            $0.serverName.localizedCaseInsensitiveContains(q) ||
            String($0.customerId).contains(q)
        }
    }

    // MARK: – Save

    private func save() {
        errorMessage = nil
        guard let ec = selectedEconomicCustomer else { return }

        // Resolve optional server-customer link
        let customerOpt = selectedCustomerKey.flatMap { key in
            allCustomerOptions.first(where: { $0.key == key })
        }

        // Resolve optional partner link
        let partner = selectedPartnerId.flatMap { pid in
            partners.first(where: { $0.id == pid })
        }

        let billing = BillingCustomer(
            economicCustomerNumber: ec.customerNumber,
            economicCustomerName: ec.name,
            linkedServerId: customerOpt?.serverId,
            linkedServerName: customerOpt?.serverName,
            linkedCustomerId: customerOpt?.customerId,
            linkedCustomerName: customerOpt?.customerName,
            linkedPartnerId: partner?.id,
            linkedPartnerName: partner?.name
        )
        modelContext.insert(billing)
        dismiss()
    }
}
