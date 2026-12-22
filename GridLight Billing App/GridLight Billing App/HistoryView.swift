import SwiftUI
import SwiftData

struct DataCleanupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CustomerControllerSnapshot.capturedAt, order: .reverse) private var snapshots: [CustomerControllerSnapshot]

    @State private var selection = Set<CustomerControllerSnapshot.ID>()
    @State private var confirmDeleteAll = false
    @State private var confirmDeleteSelected = false
    @State private var exportErrorMessage: String?
    
    private static let capturedFormat = Date.FormatStyle(date: .abbreviated, time: .standard)
    private static let exportCapturedFormat = Date.FormatStyle(date: .numeric, time: .standard)

    private var exportErrorBinding: Binding<Bool> {
        Binding(
            get: { exportErrorMessage != nil },
            set: { newValue in
                if newValue == false {
                    exportErrorMessage = nil
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if snapshots.isEmpty {
                    ContentUnavailableView(
                        "No history yet",
                        systemImage: "clock",
                        description: Text("Refresh a server to store timestamped controller counts.")
                    )
                } else {
                    HStack {
                        Spacer()
                        Button {
                            exportCSV()
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }
                    .padding(.bottom, 6)

                    SnapshotsTableView(snapshots: snapshots, selection: $selection)
                }
            }
            .navigationTitle("Data cleanup")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(role: .destructive) {
                        confirmDeleteSelected = true
                    } label: {
                        Label("Delete Selected", systemImage: "trash")
                    }
                    .disabled(selection.isEmpty)

                    Button(role: .destructive) {
                        confirmDeleteAll = true
                    } label: {
                        Label("Delete All", systemImage: "trash.fill")
                    }
                    .disabled(snapshots.isEmpty)
                }
            }
            .alert("Delete selected history?", isPresented: $confirmDeleteSelected) {
                Button("Delete", role: .destructive) { deleteSelected() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes the selected rows on this Mac and, at the next sync, on every other device.")
            }
            .alert("Delete all history?", isPresented: $confirmDeleteAll) {
                Button("Delete All", role: .destructive) { deleteAll() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes all history on this Mac and, at the next sync, on every other device.")
            }
            .alert("Export failed", isPresented: exportErrorBinding) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportErrorMessage ?? "")
            }
        }
        .frame(minWidth: 860, minHeight: 520)
    }

    private func deleteSelected() {
        let ids = selection
        selection.removeAll()

        for snap in snapshots where ids.contains(snap.id) {
            modelContext.insert(DeletedRecord(id: snap.id, tableName: SupabaseTable.snapshots))
            modelContext.delete(snap)
        }
        Task {
            await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
        }
    }

    private func deleteAll() {
        selection.removeAll()
        for snap in snapshots {
            modelContext.insert(DeletedRecord(id: snap.id, tableName: SupabaseTable.snapshots))
            modelContext.delete(snap)
        }
        Task {
            await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
        }
    }

    @MainActor
    private func exportCSV() {
        let headers = ["Server", "Customer", "Customer ID", "Control units", "Modules", "Captured"]
        let format = Self.exportCapturedFormat
        let rows: [[String]] = snapshots.map { snap in
            let server = snap.serverName
            let customer = snap.customerName ?? "Customer \(snap.customerId)"
            let customerID = String(snap.customerId)
            let controlUnits = String(snap.controllerCount)
            let modules = ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON)
                .map { "\($0.name): \($0.count)" }
                .joined(separator: " | ")
            let captured = snap.capturedAt.formatted(format)
            return [server, customer, customerID, controlUnits, modules, captured]
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: rows)
        do {
            let defaultFileName = "gridlight-data-cleanup-\(Date().formatted(.iso8601))"
            try CSVExport.saveCSV(defaultFileName: defaultFileName, csv: csv)
        } catch {
            exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}

private struct ModulesColumnView: View {
    let moduleCountsJSON: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(ModuleClassifier.orderedCounts(fromJSON: moduleCountsJSON), id: \.name) { entry in
                Text("\(entry.name): \(entry.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SnapshotsTableView: View {
    let snapshots: [CustomerControllerSnapshot]
    @Binding var selection: Set<CustomerControllerSnapshot.ID>
    private static let capturedFormat = Date.FormatStyle(date: .abbreviated, time: .standard)

    var body: some View {
        Table(snapshots, selection: $selection) {
            TableColumn("Server") { snap in
                Text(snap.serverName)
            }
            TableColumn("Customer") { snap in
                let customerName = snap.customerName ?? "Customer \(snap.customerId)"
                Text(customerName)
            }
            TableColumn("Customer ID") { snap in
                let idText = String(snap.customerId)
                Text(idText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            TableColumn("Control units") { snap in
                let countText = String(snap.controllerCount)
                Text(countText)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            TableColumn("Modules") { snap in
                ModulesColumnView(moduleCountsJSON: snap.moduleCountsJSON ?? "{}")
            }
            TableColumn("Captured") { snap in
                let capturedText = snap.capturedAt.formatted(Self.capturedFormat)
                Text(capturedText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

