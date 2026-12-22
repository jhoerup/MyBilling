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
    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            GLServerConfig.self,
            CustomerControllerSnapshot.self,
            Partner.self,
            PartnerCustomerMembership.self,
            BillingCustomer.self,
            NodeLocation.self,
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedModelContainer)
    }
}
