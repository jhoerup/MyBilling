//
//  GridLight_Billing_AppApp.swift
//  GridLight Billing App
//
//  Created by Jens Hørup Jensen on 13/03/2026.
//

import SwiftUI
import SwiftData

@main
struct GridLight_Billing_AppApp: App {
    @State private var modelContainer: ModelContainer?
    @State private var startupError: String?

    init() {
        do {
            _modelContainer = State(initialValue: try Self.makeModelContainer())
        } catch {
            _startupError = State(initialValue: String(describing: error))
        }
    }

    private static var schema: Schema {
        Schema([
            GLServerConfig.self,
            CustomerControllerSnapshot.self,
            Partner.self,
            PartnerCustomerMembership.self,
            BillingCustomer.self,
            NodeLocation.self,
            DeletedRecord.self,
        ])
    }

    private static func makeModelContainer() throws -> ModelContainer {
        let schema = Self.schema
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        return try ModelContainer(for: schema, configurations: [modelConfiguration])
    }

    /// Moves the unreadable database aside (nothing is deleted) and starts with an empty one.
    private func startWithEmptyDatabase() {
        let storeURL = ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: false).url
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "")
        let fileManager = FileManager.default
        do {
            // The store consists of the main file plus its -shm and -wal companions.
            for suffix in ["", "-shm", "-wal"] {
                let source = URL(fileURLWithPath: storeURL.path + suffix)
                guard fileManager.fileExists(atPath: source.path) else { continue }
                let backup = URL(fileURLWithPath: storeURL.path + ".backup-\(stamp)" + suffix)
                try fileManager.moveItem(at: source, to: backup)
            }
            modelContainer = try Self.makeModelContainer()
            startupError = nil
        } catch {
            startupError = String(describing: error)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let modelContainer {
                ContentView()
                    .modelContainer(modelContainer)
            } else {
                StartupErrorView(
                    details: startupError ?? "Unknown error",
                    startWithEmptyDatabase: startWithEmptyDatabase
                )
            }
        }
    }
}

/// Shown instead of crashing when the local database cannot be opened.
private struct StartupErrorView: View {
    let details: String
    let startWithEmptyDatabase: () -> Void

    @State private var isConfirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("The local database could not be opened", systemImage: "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(.orange)

            Text("This can happen after running a newer version of the app, or if the database file is damaged. Nothing has been changed.")

            Text("You can start with an empty database. The current one is kept as a backup file next to it, and servers, partners and history are fetched from Supabase again at the next sync. Billing customer links and API keys for servers are only stored locally and must be set up again.")
                .foregroundStyle(.secondary)

            ScrollView {
                Text(details)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)

            HStack {
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                Button("Start with Empty Database…") { isConfirming = true }
            }
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 360)
        .confirmationDialog(
            "Start with an empty database?",
            isPresented: $isConfirming
        ) {
            Button("Keep Backup and Start Empty") { startWithEmptyDatabase() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The current database is renamed to a backup file. It is not deleted.")
        }
    }
}
