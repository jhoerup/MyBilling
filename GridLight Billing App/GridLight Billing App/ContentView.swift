//
//  ContentView.swift
//  GridLight Billing App
//
//  Created by Jens Hørup Jensen on 13/03/2026.
//

import SwiftUI
import SwiftData
import Charts
import AppKit

private enum SidebarMode: Hashable {
    case servers
    case customers
    case modules
    case partners
    case billing
}

private enum SidebarSelection: Hashable {
    case allServers
    case server(UUID)
    case allCustomers
    case customer(UUID, Int)
    case allModules
    case module(ModuleType)
    case allPartners
    case partner(UUID)
    case allBillingCustomers
    case billingCustomer(UUID)
}

private enum DetailContentMode: Hashable {
    case table
    case map
}

private enum TableNumberFormat {
    static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "."
        f.usesGroupingSeparator = true
        f.maximumFractionDigits = 0
        f.locale = Locale(identifier: "da_DK")
        return f
    }()

    static func string(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

private func tableRowBackground(_ index: Int) -> Color {
    Color(nsColor: NSColor.controlAlternatingRowBackgroundColors[index % 2])
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \GLServerConfig.name) private var servers: [GLServerConfig]
    @Query(sort: \CustomerControllerSnapshot.capturedAt, order: .reverse) private var snapshots: [CustomerControllerSnapshot]
    @Query(sort: \Partner.name) private var partners: [Partner]
    @Query private var memberships: [PartnerCustomerMembership]
    @Query(sort: \BillingCustomer.economicCustomerName) private var billingCustomers: [BillingCustomer]

    @StateObject private var viewModel = AppViewModel()
    @State private var mode: SidebarMode = .servers
    @State private var selection: SidebarSelection?
    @State private var detailContentMode: DetailContentMode = .table
    @State private var isPresentingSetup = false
    @State private var isPickingHistoryDay = false
    @State private var selectedDay: Date = Calendar.current.startOfDay(for: Date())
    /// The day that counted as "today" when it was last checked. Used to follow midnight.
    @State private var todayMarker: Date = Calendar.current.startOfDay(for: Date())
    @State private var derivedCache = SnapshotDerivedCache()
    @State private var exportErrorMessage: String?
    @State private var isPresentingPartnerEditor = false
    @State private var editingPartner: Partner?
    @State private var confirmDeletePartner = false
    @State private var hasQueuedInitialSupabaseSync = false
    @State private var isReconcilingSupabase = false
    @State private var lastSupabaseSyncAt: Date?
    @State private var isRefreshIconAnimating = false
    @State private var isPresentingBillingEditor = false
    @State private var confirmDeleteBillingCustomer = false

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 280)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        HStack(spacing: 10) {
                            Button {
                                isPresentingSetup = true
                            } label: {
                                Label("Setup", systemImage: "gearshape")
                            }
                            .labelStyle(.iconOnly)
                            .help("Setup")
                            .frame(width: 28)

                            Button {
                                Task {
                                    await viewModel.refreshAllEnabled(servers: servers, modelContext: modelContext)
                                    await reconcileNow(force: true)
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .rotationEffect(.degrees(isRefreshIconAnimating ? 360 : 0))
                                    .animation(
                                        isRefreshIconAnimating
                                            ? .linear(duration: 1).repeatForever(autoreverses: false)
                                            : .default,
                                        value: isRefreshIconAnimating
                                    )
                                    .onAppear {
                                        isRefreshIconAnimating = isRefreshingAnyServer
                                    }
                                    .onChange(of: isRefreshingAnyServer) { _, isRefreshing in
                                        isRefreshIconAnimating = isRefreshing
                                    }
                            }
                            .labelStyle(.iconOnly)
                            .help(isRefreshingAnyServer ? "Refreshing..." : "Refresh all servers")
                            .disabled(hasEnabledServers == false || isRefreshingAnyServer)
                            .frame(width: 28)

                            if let syncError = SupabaseSyncStatus.shared.lastError {
                                Image(systemName: "exclamationmark.icloud")
                                    .foregroundStyle(.orange)
                                    .help(syncError)
                            }

                            Button {
                                isPickingHistoryDay.toggle()
                            } label: {
                                Label("History", systemImage: "calendar")
                            }
                            .labelStyle(.iconOnly)
                            .help("Pick history date")
                            .frame(width: 28)
                            .popover(isPresented: $isPickingHistoryDay, arrowEdge: .top) {
                                HistoryCalendarView(selectedDay: $selectedDay, availableDays: availableDays)
                            }

                            let previousDay = previousAvailableDay(from: selectedDay)
                            let nextDay = nextAvailableDay(from: selectedDay)

                            Button {
                                if let previousDay {
                                    selectedDay = previousDay
                                }
                            } label: {
                                Image(systemName: "triangle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .rotationEffect(.degrees(-90))
                            }
                            .foregroundStyle(previousDay == nil ? .secondary : .primary)
                            .disabled(previousDay == nil)
                            .help("Previous day with data")
                            .frame(width: 28)

                            Button {
                                selectedDay = Calendar.current.startOfDay(for: Date())
                            } label: {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.primary)
                            .help("Today")
                            .frame(width: 28)

                            Button {
                                if let nextDay {
                                    selectedDay = nextDay
                                }
                            } label: {
                                Image(systemName: "triangle.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .rotationEffect(.degrees(90))
                            }
                            .foregroundStyle(nextDay == nil ? .secondary : .primary)
                            .disabled(nextDay == nil)
                            .help("Next day with data")
                            .frame(width: 28)
                        }
                    }

                }
        } detail: {
            Group {
                if detailContentMode == .map, let scope = currentMapScope {
                    NodeMapView(scope: scope)
                } else {
                    DetailView()
                }
            }
            .navigationTitle(viewingTimestampTitle)
            .toolbar {
                if currentMapScope != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("View", selection: $detailContentMode) {
                            Image(systemName: "tablecells").tag(DetailContentMode.table)
                            Image(systemName: "map").tag(DetailContentMode.map)
                        }
                        .pickerStyle(.segmented)
                        .help("Toggle between table and map")
                    }
                }
            }
        }
        .sheet(isPresented: $isPresentingSetup) {
            SetupView()
        }
        .alert("Export failed", isPresented: Binding(get: { exportErrorMessage != nil }, set: { if $0 == false { exportErrorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportErrorMessage ?? "")
        }
        .onAppear {
            if selection == nil {
                selection = .allServers
            }
            if hasQueuedInitialSupabaseSync == false {
                hasQueuedInitialSupabaseSync = true
                Task {
                    await reconcileNow(force: true)
                    let localServers = (try? modelContext.fetch(FetchDescriptor<GLServerConfig>())) ?? []
                    if localServers.isEmpty {
                        isPresentingSetup = true
                    }
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await reconcileNow() }
            }
        }
        .task {
            while Task.isCancelled == false {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                await reconcileNow()
            }
        }
    }

    @ViewBuilder
    private func SidebarView() -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SidebarModeButton(mode: .servers, systemImage: "server.rack", help: "Servers")
                SidebarModeButton(mode: .modules, systemImage: "square.grid.2x2", help: "Module types")
                SidebarModeButton(mode: .customers, systemImage: "person.2", help: "Customers")
                SidebarModeButton(mode: .partners, systemImage: "person.3", help: "Partners")
                SidebarModeButton(mode: .billing, systemImage: "dollarsign.circle", help: "Billing")
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            List(selection: $selection) {
                switch mode {
                case .servers:
                    Section("Servers") {
                        let totalAll = allServersTotalControlUnits
                        HStack {
                            Label("All", systemImage: "globe")
                            Spacer()
                            if totalAll > 0 {
                                Text(TableNumberFormat.string(totalAll))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(SidebarSelection.allServers)

                        ForEach(servers) { server in
                            HStack {
                                Label(server.name, systemImage: "server.rack")
                                Spacer()
                                if let total = controlUnitsTotalForServer(serverId: server.id) {
                                    Text(TableNumberFormat.string(total))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .tag(SidebarSelection.server(server.id))
                            .help(server.servicesRootURLString)
                        }
                    }

                case .customers:
                    Section("Customers") {
                        let totalAll = allCustomersTotalControlUnits
                        HStack {
                            Label("All", systemImage: "globe")
                            Spacer()
                            if totalAll > 0 {
                                Text(TableNumberFormat.string(totalAll))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(SidebarSelection.allCustomers)

                        ForEach(customersIndex.sorted(by: { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending })) { customer in
                            let totalUnits = customer.snapshots.reduce(0) { $0 + $1.controllerCount }
                            HStack {
                                Text(customer.displayName)
                                Spacer()
                                Text(TableNumberFormat.string(totalUnits))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .tag(SidebarSelection.customer(customer.serverId, customer.customerId))
                        }
                    }

                case .modules:
                    Section("Module types") {
                        HStack {
                            Label("All", systemImage: "globe")
                            Spacer()
                            if totalModulesAllTypes > 0 {
                                Text(TableNumberFormat.string(totalModulesAllTypes))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(SidebarSelection.allModules)

                        ForEach(moduleIndex, id: \.type) { entry in
                            HStack {
                                Text(entry.type.displayName)
                                Spacer()
                                Text(TableNumberFormat.string(entry.totalCount))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .tag(SidebarSelection.module(entry.type))
                        }
                    }

                case .partners:
                    Section {
                        HStack {
                            Text("Partners")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                editingPartner = nil
                                isPresentingPartnerEditor = true
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.plain)
                            .help("Add partner")
                        }
                    }
                    Section {
                        let totalAll = allPartnersTotalControlUnits
                        HStack {
                            Label("All", systemImage: "globe")
                            Spacer()
                            if totalAll > 0 {
                                Text(TableNumberFormat.string(totalAll))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .tag(SidebarSelection.allPartners)

                        ForEach(partners) { partner in
                            HStack {
                                Text(partner.name)
                                Spacer()
                                if let total = totalControlUnitsForPartner(partnerId: partner.id) {
                                    Text(TableNumberFormat.string(total))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .tag(SidebarSelection.partner(partner.id))
                        }
                        if partners.isEmpty {
                            Text("No partners yet")
                                .foregroundStyle(.secondary)
                        }
                    }

                case .billing:
                    Section {
                        HStack {
                            Text("Billing")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                isPresentingBillingEditor = true
                            } label: {
                                Image(systemName: "plus")
                            }
                            .buttonStyle(.plain)
                            .help("Add billing customer")
                        }
                    }
                    Section {
                        HStack {
                            Label("All", systemImage: "globe")
                            Spacer()
                        }
                        .tag(SidebarSelection.allBillingCustomers)

                        ForEach(billingCustomers) { bc in
                            HStack {
                                Text(bc.economicCustomerName)
                                Spacer()
                                Text("#\(bc.economicCustomerNumber)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .tag(SidebarSelection.billingCustomer(bc.id))
                        }
                        if billingCustomers.isEmpty {
                            Text("No billing customers yet")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $isPresentingPartnerEditor) {
            PartnerEditorView(partner: editingPartner)
        }
        .sheet(isPresented: $isPresentingBillingEditor) {
            BillingEditorView()
        }
    }

    private func SidebarModeButton(mode: SidebarMode, systemImage: String, help: String) -> some View {
        Button {
            self.mode = mode
            switch mode {
            case .servers:
                selection = .allServers
            case .customers:
                selection = .allCustomers
            case .modules:
                selection = .allModules
            case .partners:
                selection = .allPartners
            case .billing:
                selection = .allBillingCustomers
            }
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(6)
        .background(self.mode == mode ? Color.accentColor.opacity(0.18) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .help(help)
    }

    /// Maps the current sidebar selection to a map scope, or nil when a map isn't
    /// meaningful for the selection (modules, partners, billing).
    private var currentMapScope: NodeMapScope? {
        switch selection {
        case .allServers, .allCustomers:
            return .all
        case .server(let id):
            return .server(id)
        case .customer(let serverId, let customerId):
            return .customer(serverId: serverId, customerId: customerId)
        default:
            return nil
        }
    }

    @ViewBuilder
    private func DetailView() -> some View {
        switch selection {
        case .allServers:
            AllServersDetailView()
        case .server(let id):
            if let server = servers.first(where: { $0.id == id }) {
                ServerDetailView(server: server)
            } else {
                ContentUnavailableView("Select a server", systemImage: "server.rack")
            }
        case .allCustomers:
            AllCustomersDetailView()
        case .customer(let serverId, let customerId):
            CustomerDetailView(serverId: serverId, customerId: customerId)
        case .allModules:
            AllModulesDetailView()
        case .module(let moduleType):
            ModuleDetailView(moduleType: moduleType)
        case .allPartners:
            AllPartnersDetailView()
        case .partner(let partnerId):
            PartnerDetailView(partnerId: partnerId)
        case .allBillingCustomers:
            AllBillingCustomersDetailView()
        case .billingCustomer(let id):
            BillingCustomerDetailView(billingCustomerId: id)
        case nil:
            ContentUnavailableView("Select something", systemImage: "sidebar.left")
        }
    }

    // MARK: – "All" detail views

    private func AllServersDetailView() -> some View {
        let rows = serverSummaryRows
        let totalUnits = rows.reduce(0) { $0 + $1.controlUnits }
        var totals: [ModuleType: Int] = [:]
        for row in rows { for (t, c) in row.moduleCounts { totals[t, default: 0] += c } }

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Servers").font(.title2).bold()
                    Text("Total control units: \(totalUnits)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if rows.isEmpty {
                    ContentUnavailableView("No data yet", systemImage: "server.rack",
                        description: Text("Click Refresh to fetch data."))
                } else {
                    let cMetersTotal = rows.reduce(0) { $0 + $1.cMeterCount }
                    let zMetersTotal = rows.reduce(0) { $0 + $1.zMeterCount }
                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportAllServersTable(rows: rows)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    AllServersMatrixView(rows: rows, totals: totals, cMetersTotal: cMetersTotal, zMetersTotal: zMetersTotal, moduleHeader: moduleHeader)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private func AllCustomersDetailView() -> some View {
        let rows = allCustomerRows
        let totalUnits = rows.reduce(0) { $0 + $1.controlUnits }
        let historyPoints = allCustomersHistoryPoints
        let totals = aggregateModuleCountsPartner(rows: rows)

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Customers").font(.title2).bold()
                    Text("Total control units: \(totalUnits)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if rows.isEmpty {
                    ContentUnavailableView("No data yet", systemImage: "person.2",
                        description: Text("Click Refresh to fetch data."))
                } else {
                    let cMetersTotal = rows.reduce(0) { $0 + $1.cMeterCount }
                    let zMetersTotal = rows.reduce(0) { $0 + $1.zMeterCount }
                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportAllCustomersTable(rows: rows)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    PartnerModulesMatrix(rows: rows, totals: totals, cMetersTotal: cMetersTotal, zMetersTotal: zMetersTotal)

                    Divider()
                        .padding(.vertical, 4)

                    Text("History")
                        .font(.headline)

                    if historyPoints.count < 2 {
                        ContentUnavailableView(
                            "Not enough history yet",
                            systemImage: "chart.bar.xaxis",
                            description: Text("Refresh again later to build a time series.")
                        )
                    } else {
                        AllModulesHistogramView(points: historyPoints)
                            .frame(minHeight: 300)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private func AllModulesDetailView() -> some View {
        let entries = moduleIndex
        let total = totalModulesAllTypes
        let historyPoints = allModulesHistoryPoints

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Module Types").font(.title2).bold()
                    Text("Total modules: \(total)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if entries.isEmpty {
                    ContentUnavailableView("No data yet", systemImage: "square.grid.2x2",
                        description: Text("Click Refresh to fetch data."))
                } else {
                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportAllModulesTable(entries: entries)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    AllModulesMatrixView(entries: entries, breakdownForType: moduleBreakdown)

                    Divider()
                        .padding(.vertical, 4)

                    Text("History")
                        .font(.headline)

                    if historyPoints.count < 2 {
                        ContentUnavailableView(
                            "Not enough history yet",
                            systemImage: "chart.bar.xaxis",
                            description: Text("Refresh again later to build a time series.")
                        )
                    } else {
                        AllModulesHistogramView(points: historyPoints)
                            .frame(minHeight: 300)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private func AllPartnersDetailView() -> some View {
        let rows = partnerSummaryRows
        let totalUnits = rows.reduce(0) { $0 + $1.controlUnits }
        let historyPoints = allPartnersHistoryPoints
        var totals: [ModuleType: Int] = [:]
        for row in rows { for (t, c) in row.moduleCounts { totals[t, default: 0] += c } }

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Partners").font(.title2).bold()
                    Text("Total control units: \(totalUnits)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                if rows.isEmpty {
                    ContentUnavailableView("No partners yet", systemImage: "person.3",
                        description: Text("Create a partner using the + button."))
                } else {
                    let cMetersTotal = rows.reduce(0) { $0 + $1.cMeterCount }
                    let zMetersTotal = rows.reduce(0) { $0 + $1.zMeterCount }
                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportAllPartnersTable(rows: rows)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    AllPartnersMatrixView(rows: rows, totals: totals, cMetersTotal: cMetersTotal, zMetersTotal: zMetersTotal, moduleHeader: moduleHeader)

                    Divider()
                        .padding(.vertical, 4)

                    Text("History")
                        .font(.headline)

                    if historyPoints.count < 2 {
                        ContentUnavailableView(
                            "Not enough history yet",
                            systemImage: "chart.bar.xaxis",
                            description: Text("Refresh again later to build a time series.")
                        )
                    } else {
                        AllModulesHistogramView(points: historyPoints)
                            .frame(minHeight: 300)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private func PartnerDetailView(partnerId: UUID) -> some View {
        let partner = partners.first(where: { $0.id == partnerId })
        let timestamp = selectedHistoryTimestamp ?? selectedDay
        let active = membershipsForPartner(partnerId: partnerId, at: timestamp)
        let customerRows = partnerCustomerRows(memberships: active)
        let historyPoints = partnerHistoryPoints(partnerId: partnerId)
        let totals = aggregateModuleCountsPartner(rows: customerRows)
        let totalUnits = customerRows.reduce(0) { $0 + $1.controlUnits }

        return ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(partner?.name ?? "Partner")
                            .font(.title2)
                            .bold()
                        Text("Total control units: \(totalUnits)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()

                    Button {
                        editingPartner = partner
                        isPresentingPartnerEditor = true
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        confirmDeletePartner = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }

                if customerRows.isEmpty {
                    ContentUnavailableView(
                        "No customers assigned",
                        systemImage: "person.3",
                        description: Text("Use Edit to assign customers to this partner.")
                    )
                } else {
                    let cMetersTotal = customerRows.reduce(0) { $0 + $1.cMeterCount }
                    let zMetersTotal = customerRows.reduce(0) { $0 + $1.zMeterCount }
                    HStack {
                        Spacer()
                        Button {
                            exportPartnerTable(partnerName: partner?.name ?? "partner", rows: customerRows)
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    PartnerModulesMatrix(rows: customerRows, totals: totals, cMetersTotal: cMetersTotal, zMetersTotal: zMetersTotal)

                    Divider()
                        .padding(.vertical, 4)

                    Text("History")
                        .font(.headline)

                    if historyPoints.count < 2 {
                        ContentUnavailableView(
                            "Not enough history yet",
                            systemImage: "chart.bar.xaxis",
                            description: Text("Refresh again later to build a time series.")
                        )
                    } else {
                        AllModulesHistogramView(points: historyPoints)
                            .frame(minHeight: 300)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
        .alert("Delete partner?", isPresented: $confirmDeletePartner) {
            Button("Delete", role: .destructive) {
                deletePartner(partnerId: partnerId)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This only deletes partner info in this app.")
        }
    }

    // MARK: – Billing Detail Views

    private func AllBillingCustomersDetailView() -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("All Billing Customers").font(.title2).bold()
                    Text("\(billingCustomers.count) billing customers")
                        .foregroundStyle(.secondary)
                }

                if billingCustomers.isEmpty {
                    ContentUnavailableView("No billing customers yet", systemImage: "dollarsign.circle",
                        description: Text("Create a billing customer using the + button."))
                } else {
                    BillingSummaryGrid(billingCustomers: billingCustomers)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private func BillingCustomerDetailView(billingCustomerId: UUID) -> some View {
        let bc = billingCustomers.first(where: { $0.id == billingCustomerId })
        return BillingCustomerDetailContent(
            billingCustomer: bc,
            partners: partners,
            memberships: memberships,
            scopedSnapshots: scopedSnapshots,
            selectedDay: selectedDay,
            selectedHistoryTimestamp: selectedHistoryTimestamp,
            activeMemberships: activeMemberships,
            partnerCustomerRows: partnerCustomerRows,
            aggregateModuleCountsPartner: aggregateModuleCountsPartner,
            moduleHeader: moduleHeader,
            deleteBillingCustomer: { deleteBillingCustomer(billingCustomerId: billingCustomerId) },
            confirmDeleteBillingCustomer: $confirmDeleteBillingCustomer
        )
        // A new identity per customer, so invoices and the PDF of the previous customer are not kept.
        .id(billingCustomerId)
    }

    @MainActor
    private func deleteBillingCustomer(billingCustomerId: UUID) {
        if let bc = billingCustomers.first(where: { $0.id == billingCustomerId }) {
            modelContext.delete(bc)
        }
    }

    private func ServerDetailView(server: GLServerConfig) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.name).font(.title2).bold()
                        Text(server.servicesRootURLString)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let msg = viewModel.lastErrorMessage {
                    Text(msg)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                
                if let last = viewModel.lastRefreshedAtByServer[server.id] {
                    Text("Last refreshed \(last, format: Date.FormatStyle(date: .abbreviated, time: .standard))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Always the stored readings for the selected day. The in-memory result of the last
                // refresh would show today's numbers under a historical date.
                let rows = latestRowsForServer(serverId: server.id)
                if rows.isEmpty {
                    ContentUnavailableView(
                        viewModel.lastRefreshedAtByServer[server.id] == nil ? "No customer data yet" : "No controllers found",
                        systemImage: "person.2",
                        description: Text("Click Refresh to fetch customers and controller counts.")
                    )
                } else {
                    let totals = aggregateModuleCounts(rows: rows)
                    let cMetersTotal = rows.reduce(0) { $0 + $1.cMeterCount }
                    let zMetersTotal = rows.reduce(0) { $0 + $1.zMeterCount }

                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportServerTable(server: server, rows: rows)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    ServerModulesMatrix(server: server, rows: rows, totals: totals, cMetersTotal: cMetersTotal, zMetersTotal: zMetersTotal)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
        .onAppear {
            if (viewModel.customerRowsByServer[server.id] ?? []).isEmpty, server.isEnabled {
                Task {
                    await viewModel.refresh(server: server, modelContext: modelContext)
                    await reconcileNow(force: true)
                }
            }
        }
    }

    private func CustomerDetailView(serverId: UUID, customerId: Int) -> some View {
        // Use full history for the chart, regardless of currently selected day.
        // Zero readings caught between two normal readings are left out of the chart.
        let history = SnapshotHistory.validHistory(
            snapshots.filter { $0.serverId == serverId && $0.customerId == customerId }
        )

        let any = history.last
        let name = any?.customerName ?? "Customer \(customerId)"
        let serverName = any?.serverName ?? servers.first(where: { $0.id == serverId })?.name ?? "Server"
        let title = "\(name) (\(serverName))"

        return CustomerModulesDetailView(
            title: title,
            serverId: serverId,
            customerId: customerId,
            selectedDay: selectedDay,
            history: history
        )
        // A new identity per customer, so the chart selection of the previous customer is not kept.
        .id("\(serverId.uuidString)|\(customerId)")
    }

    private struct CustomerModulesDetailView: View {
        let title: String
        let serverId: UUID
        let customerId: Int
        let selectedDay: Date
        let history: [CustomerControllerSnapshot]

        @State private var selectedSnapshot: CustomerControllerSnapshot?
        @State private var exportErrorMessage: String?

        struct ModuleRow: Identifiable {
            var id: ModuleType { type }
            let type: ModuleType
            let controlUnits: Int
            let cMeterCount: Int
            let zMeterCount: Int
            let capturedAt: Date
        }

        struct ChartPoint: Identifiable {
            let id: String
            let capturedAt: Date
            let series: String
            let value: Int
            let isTotal: Bool
        }

        struct ModuleMeterCounts {
            let c: Int
            let z: Int
        }

        var body: some View {
            let snapshotForDay = latestSnapshot(on: selectedDay)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.title2)
                            .bold()
                        Text("Customer ID \(customerId)")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if let snap = snapshotForDay {
                    let moduleRows = moduleRows(for: snap)
                    let totalModules = moduleRows.reduce(0) { $0 + $1.controlUnits }
                    let cMeters = snap.cMeterCount ?? 0
                    let zMeters = snap.zMeterCount ?? 0

                    HStack {
                        Spacer()
                        Button {
                            exportTable(moduleRows: moduleRows)
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    Table(moduleRows) {
                        TableColumn("Modul type") { row in
                            Text(row.type.displayName)
                        }
                        TableColumn("Control units") { row in
                            Text(TableNumberFormat.string(row.controlUnits))
                                .monospacedDigit()
                        }
                        .alignment(.numeric)
                        TableColumn("C-meters") { row in
                            Text(TableNumberFormat.string(row.cMeterCount))
                                .monospacedDigit()
                        }
                        .alignment(.numeric)
                        TableColumn("Z-meters") { row in
                            Text(TableNumberFormat.string(row.zMeterCount))
                                .monospacedDigit()
                        }
                        .alignment(.numeric)
                        TableColumn("Captured") { row in
                            Text(row.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                .foregroundStyle(.secondary)
                        }
                        .alignment(.trailing)
                    }

                    HStack {
                        Text("Total modules")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(TableNumberFormat.string(totalModules))
                            .font(.callout)
                            .monospacedDigit()
                    }
                    .padding(.top, 2)

                    HStack(spacing: 18) {
                        Text("C-meters")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(TableNumberFormat.string(cMeters))
                            .font(.callout)
                            .monospacedDigit()

                        Text("Z-meters")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(TableNumberFormat.string(zMeters))
                            .font(.callout)
                            .monospacedDigit()

                        if let estimated = snap.estimatedMeterCount, estimated > 0 {
                            Text("\(TableNumberFormat.string(estimated)) of the meters placed by estimate")
                                .font(.callout)
                                .foregroundStyle(.orange)
                                .help("These meters could not be linked to a specific control unit. They are split between C and Z in proportion to the customer's modules.")
                        }

                        Spacer()
                    }

                    Divider()

                    Text("History")
                        .font(.headline)

                    if history.count < 2 {
                        ContentUnavailableView(
                            "Not enough history yet",
                            systemImage: "chart.xyaxis.line",
                            description: Text("Refresh again later to build a time series.")
                        )
                    } else {
                        CustomerModulesChart(
                            history: history,
                            selectedSnapshot: $selectedSnapshot
                        )
                        .frame(minHeight: 260)
                        .onAppear {
                            // Initialize hover/tooltip to the selected day snapshot.
                            selectedSnapshot = snap
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No data for selected day",
                        systemImage: "calendar.badge.exclamationmark",
                        description: Text("Pick another date or refresh to store data for this day.")
                    )
                }

                Spacer()
            }
            .padding()
            .alert("Export failed", isPresented: Binding(get: { exportErrorMessage != nil }, set: { if $0 == false { exportErrorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportErrorMessage ?? "")
            }
        }

        private func moduleRows(for snap: CustomerControllerSnapshot) -> [ModuleRow] {
            let entries = ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON)
            let meterCountsByType = meterCountsByModuleType(for: snap)
            let mapped: [(ModuleType, Int)] = entries.compactMap { entry in
                guard let t = ModuleType.fromDisplayName(entry.name) else { return nil }
                return (t, entry.count)
            }
            return mapped.map { (t, count) in
                ModuleRow(
                    type: t,
                    controlUnits: count,
                    cMeterCount: meterCountsByType[t]?.c ?? 0,
                    zMeterCount: meterCountsByType[t]?.z ?? 0,
                    capturedAt: snap.capturedAt
                )
            }
        }

        private func meterCountsByModuleType(for snap: CustomerControllerSnapshot) -> [ModuleType: ModuleMeterCounts] {
            var moduleCounts: [ModuleType: Int] = [:]
            for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                guard let type = ModuleType.fromDisplayName(entry.name), entry.count > 0 else { continue }
                moduleCounts[type] = entry.count
            }

            func allocate(total: Int, capacities: [ModuleType: Int]) -> [ModuleType: Int] {
                let positiveCaps = capacities.filter { $0.value > 0 }
                let capTotal = positiveCaps.values.reduce(0, +)
                guard total > 0, capTotal > 0 else { return [:] }
                let target = min(total, capTotal)

                var allocated: [ModuleType: Int] = [:]
                var fractions: [(type: ModuleType, fraction: Double)] = []
                var used = 0

                for type in ModuleClassifier.displayOrder {
                    let cap = positiveCaps[type] ?? 0
                    guard cap > 0 else { continue }
                    let exact = (Double(target) * Double(cap)) / Double(capTotal)
                    let base = min(cap, Int(exact.rounded(.down)))
                    allocated[type] = base
                    used += base
                    fractions.append((type: type, fraction: exact - Double(base)))
                }

                var remaining = target - used
                if remaining > 0 {
                    fractions.sort { lhs, rhs in
                        if lhs.fraction != rhs.fraction { return lhs.fraction > rhs.fraction }
                        let li = ModuleClassifier.displayOrder.firstIndex(of: lhs.type) ?? 99
                        let ri = ModuleClassifier.displayOrder.firstIndex(of: rhs.type) ?? 99
                        return li < ri
                    }

                    for item in fractions where remaining > 0 {
                        let cap = positiveCaps[item.type] ?? 0
                        let current = allocated[item.type] ?? 0
                        if current < cap {
                            allocated[item.type] = current + 1
                            remaining -= 1
                        }
                    }
                }

                return allocated
            }

            var cCapacities: [ModuleType: Int] = [:]
            var zCapacities: [ModuleType: Int] = [:]
            for (type, count) in moduleCounts {
                switch type {
                case .ampIO, .amsCPU, .gridCPU_LTE, .gridCPU_LoRa:
                    cCapacities[type] = count
                case .gridDOT_LTE, .gridDOT_LoRa, .gridDOT_Radar:
                    zCapacities[type] = count
                default:
                    break
                }
            }

            let cAllocation = allocate(total: snap.cMeterCount ?? 0, capacities: cCapacities)
            let zAllocation = allocate(total: snap.zMeterCount ?? 0, capacities: zCapacities)

            var out: [ModuleType: ModuleMeterCounts] = [:]
            for type in ModuleClassifier.displayOrder {
                let c = cAllocation[type] ?? 0
                let z = zAllocation[type] ?? 0
                if c > 0 || z > 0 {
                    out[type] = ModuleMeterCounts(c: c, z: z)
                }
            }
            return out
        }

        private func latestSnapshot(on day: Date) -> CustomerControllerSnapshot? {
            let cal = Calendar.current
            let start = cal.startOfDay(for: day)
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
            return history
                .filter { $0.capturedAt >= start && $0.capturedAt < end }
                .max(by: { $0.capturedAt < $1.capturedAt })
        }

        @MainActor
        private func exportTable(moduleRows: [ModuleRow]) {
            let headers = ["Module type", "Control units", "C-meters", "Z-meters", "Captured"]
            let rows = moduleRows.map { row in
                [
                    row.type.displayName,
                    String(row.controlUnits),
                    String(row.cMeterCount),
                    String(row.zMeterCount),
                    row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard))
                ]
            }
            let csv = CSVExport.makeCSV(headers: headers, rows: rows)
            do {
                let rawName = "gridlight-\(title)-\(customerId)-\(selectedDay.formatted(Date.FormatStyle(date: .numeric, time: .omitted)))"
                let safe = rawName
                    .replacingOccurrences(of: ":", with: "-")
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: "\\", with: "-")
                try CSVExport.saveCSV(defaultFileName: safe, csv: csv)
            } catch {
                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    private struct CustomerModulesChart: View {
        let history: [CustomerControllerSnapshot]
        @Binding var selectedSnapshot: CustomerControllerSnapshot?

        var body: some View {
            let seriesTypes = moduleTypesPresent(in: history)
            let points = chartPoints(history: history, seriesTypes: seriesTypes)

            Chart(points) { p in
                if p.isTotal {
                    LineMark(
                        x: .value("Captured", p.capturedAt),
                        y: .value("Count", p.value)
                    )
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 3))
                } else {
                    LineMark(
                        x: .value("Captured", p.capturedAt),
                        y: .value("Count", p.value)
                    )
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                }
            }
            .chartLegend(position: .bottom, alignment: .leading)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    updateSelection(location: value.location, proxy: proxy, geo: geo)
                                }
                                .onEnded { _ in
                                    selectedSnapshot = nil
                                }
                        )
                        .onHover { hovering in
                            if hovering == false { selectedSnapshot = nil }
                        }
                }
            }
            .chartBackground { proxy in
                if let selectedSnapshot {
                    let values = valuesAtSnapshot(selectedSnapshot)
                    let total = values.reduce(0) { $0 + $1.value }

                    GeometryReader { _ in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(selectedSnapshot.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text("Total: \(total)")
                                .font(.caption)
                                .monospacedDigit()

                            ForEach(values.sorted(by: { $0.key.displayName < $1.key.displayName }), id: \.key) { (t, c) in
                                Text("\(t.displayName): \(c)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .padding(8)
                        .background(.thinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(8)
                    }
                }
            }
        }

        private func updateSelection(location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) {
            let plotFrame = geo[proxy.plotAreaFrame]
            let x = location.x - plotFrame.origin.x
            guard x >= 0, x <= plotFrame.size.width else { return }
            guard let date: Date = proxy.value(atX: x) else { return }

            // Find nearest snapshot by capturedAt.
            var best: CustomerControllerSnapshot?
            var bestDelta: TimeInterval = .infinity
            for snap in history {
                let d = abs(snap.capturedAt.timeIntervalSince(date))
                if d < bestDelta {
                    bestDelta = d
                    best = snap
                }
            }
            selectedSnapshot = best
        }

        private func moduleTypesPresent(in snaps: [CustomerControllerSnapshot]) -> [ModuleType] {
            var present = Set<ModuleType>()
            for snap in snaps {
                for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                    if let t = ModuleType.fromDisplayName(entry.name), entry.count > 0 {
                        present.insert(t)
                    }
                }
            }
            return ModuleClassifier.displayOrder.filter { present.contains($0) }
        }

        private func valuesAtSnapshot(_ snap: CustomerControllerSnapshot) -> [ModuleType: Int] {
            var dict: [ModuleType: Int] = [:]
            for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                if let t = ModuleType.fromDisplayName(entry.name) {
                    dict[t] = entry.count
                }
            }
            return dict
        }

        private func chartPoints(history: [CustomerControllerSnapshot], seriesTypes: [ModuleType]) -> [CustomerModulesDetailView.ChartPoint] {
            var out: [CustomerModulesDetailView.ChartPoint] = []
            out.reserveCapacity(history.count * (seriesTypes.count + 1))

            for snap in history {
                let values = valuesAtSnapshot(snap)
                let total = values.values.reduce(0, +)
                out.append(.init(
                    id: "total|\(snap.capturedAt.timeIntervalSince1970)",
                    capturedAt: snap.capturedAt,
                    series: "Total",
                    value: total,
                    isTotal: true
                ))

                for t in seriesTypes {
                    out.append(.init(
                        id: "\(t.displayName)|\(snap.capturedAt.timeIntervalSince1970)",
                        capturedAt: snap.capturedAt,
                        series: t.displayName,
                        value: values[t] ?? 0,
                        isTotal: false
                    ))
                }
            }
            return out
        }
    }

    private func ModuleDetailView(moduleType: ModuleType) -> some View {
        let rows = moduleBreakdown(for: moduleType)
        let total = rows.reduce(0) { $0 + $1.count }

        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(moduleType.displayName)
                            .font(.title2)
                            .bold()
                        Text("Total \(TableNumberFormat.string(total))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                if rows.isEmpty {
                    ContentUnavailableView("No data", systemImage: "square.grid.2x2")
                } else {
                    HStack {
                        Spacer()
                        Button {
                            do {
                                try exportModuleTable(moduleType: moduleType, rows: rows)
                            } catch {
                                exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                            }
                        } label: {
                            Label("Export", systemImage: "square.and.arrow.down")
                                .labelStyle(.iconOnly)
                        }
                        .help("Export table (CSV for Excel)")
                    }

                    ModuleBreakdownMatrixView(rows: rows)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }

    private struct ModuleBreakdownMatrixView: View {
        let rows: [ModuleBreakdownRow]

        private enum SortKey: Hashable {
            case server
            case customer
            case count
            case cMeters
            case zMeters
            case captured
        }

        @State private var sortKey: SortKey = .customer
        @State private var isAscending: Bool = true

        var body: some View {
            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortBtn(title: "Server", active: sortKey == .server) { toggle(.server) }
                            SortBtn(title: "Customer", active: sortKey == .customer) { toggle(.customer) }
                            SortBtn(title: "Count", active: sortKey == .count) { toggle(.count) }
                            SortBtn(title: "C-meters", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortBtn(title: "Z-meters", active: sortKey == .zMeters) { toggle(.zMeters) }
                            SortBtn(title: "Captured", active: sortKey == .captured) { toggle(.captured) }
                        }
                        GridRow { Divider().gridCellColumns(6) }

                        ForEach(Array(sortedRows.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                Text(row.serverName)
                                Text(row.customerName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(TableNumberFormat.string(row.count))
                                    .monospacedDigit()
                                    .frame(minWidth: 72, alignment: .trailing)
                                Text(TableNumberFormat.string(row.cMeterCount))
                                    .monospacedDigit()
                                    .frame(minWidth: 72, alignment: .trailing)
                                Text(TableNumberFormat.string(row.zMeterCount))
                                    .monospacedDigit()
                                    .frame(minWidth: 72, alignment: .trailing)
                                Text(row.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                    .foregroundStyle(.secondary)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedRows: [ModuleBreakdownRow] {
            let base = rows.sorted { a, b in
                switch sortKey {
                case .server:
                    if a.serverName != b.serverName {
                        return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                    }
                    return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                case .customer:
                    if a.customerName != b.customerName {
                        return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                    }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .count:
                    if a.count != b.count { return a.count < b.count }
                    return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                case .cMeters:
                    if a.cMeterCount != b.cMeterCount { return a.cMeterCount < b.cMeterCount }
                    return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                case .zMeters:
                    if a.zMeterCount != b.zMeterCount { return a.zMeterCount < b.zMeterCount }
                    return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                case .captured:
                    if a.capturedAt != b.capturedAt { return a.capturedAt < b.capturedAt }
                    return a.customerName.localizedStandardCompare(b.customerName) == .orderedAscending
                }
            }
            return isAscending ? base : base.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key {
                isAscending.toggle()
            } else {
                sortKey = key
                isAscending = true
            }
        }

        private func SortBtn(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private struct CustomerIndexEntry: Identifiable {
        var id: String { "\(serverId.uuidString)|\(customerId)" }
        let serverId: UUID
        let serverName: String
        let customerId: Int
        let displayName: String
        let snapshots: [CustomerControllerSnapshot]
    }

    private struct ModuleIndexEntry {
        let type: ModuleType
        let totalCount: Int
        let cMeterCount: Int
        let zMeterCount: Int
    }

    private struct ModuleBreakdownRow: Identifiable {
        var id: String { "\(serverId.uuidString)|\(customerId)" }
        let serverId: UUID
        let serverName: String
        let customerId: Int
        let customerName: String
        let count: Int
        let cMeterCount: Int
        let zMeterCount: Int
        let capturedAt: Date
    }

    private struct AllModulesHistoryPoint: Identifiable {
        var id: String { "\(capturedAt.timeIntervalSince1970)|\(series)" }
        let capturedAt: Date
        let series: String
        let value: Int
        let isTotal: Bool
    }

    private struct PartnerCustomerRow: Identifiable {
        var id: String { "\(serverId.uuidString)|\(customerId)" }
        let serverId: UUID
        let serverName: String
        let customerId: Int
        let customerName: String
        let controlUnits: Int
        let moduleCounts: [ModuleType: Int]
        let cMeterCount: Int
        let zMeterCount: Int
        let capturedAt: Date
    }

    private var latestSnapshots: [CustomerControllerSnapshot] {
        refreshDerivedCacheIfNeeded()
        return derivedCache.latest
    }

    /// A cheap fingerprint of the stored snapshots. Changes when rows are added or removed,
    /// and when existing rows are rewritten by a sync or an ID change.
    private var snapshotsSignature: SnapshotDerivedCache.Signature {
        .init(
            count: snapshots.count,
            newest: snapshots.first?.capturedAt,
            oldest: snapshots.last?.capturedAt,
            generation: SnapshotHistory.dataGeneration
        )
    }

    /// The views read the day's snapshots many times per screen update. They are derived once
    /// per change of data or selected day instead of on every read.
    private func refreshDerivedCacheIfNeeded() {
        let signature = snapshotsSignature
        if derivedCache.scopedSignature != signature || derivedCache.scopedDay != selectedDay {
            let cal = Calendar.current
            let start = cal.startOfDay(for: selectedDay)
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
            derivedCache.scoped = snapshots.filter { $0.capturedAt >= start && $0.capturedAt < end }
            derivedCache.latest = latestSnapshots(in: derivedCache.scoped)
            derivedCache.scopedSignature = signature
            derivedCache.scopedDay = selectedDay
        }
    }

    private var cachedDailySeries: [SnapshotHistory.Day] {
        let signature = snapshotsSignature
        if derivedCache.seriesSignature != signature {
            derivedCache.series = SnapshotHistory.dailySeries(snapshots)
            derivedCache.seriesSignature = signature
        }
        return derivedCache.series
    }

    private var availableDays: Set<Date> {
        var set = Set<Date>()
        set.reserveCapacity(min(snapshots.count, 512))
        let cal = Calendar.current
        for s in snapshots {
            set.insert(cal.startOfDay(for: s.capturedAt))
        }
        return set
    }

    private var hasEnabledServers: Bool {
        servers.contains(where: { $0.isEnabled })
    }

    private var isRefreshingAnyServer: Bool {
        viewModel.isRefreshingServerIds.isEmpty == false
    }

    /// Moves the selected day along at midnight when it was showing "today". Without this an app
    /// left open overnight keeps showing yesterday, also after a new refresh.
    private func followTodayIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date())
        guard today != todayMarker else { return }
        if selectedDay == todayMarker {
            selectedDay = today
        }
        todayMarker = today
    }

    private var membershipsSyncSignature: String {
        memberships
            .map { m in
                let end = m.validTo?.timeIntervalSince1970 ?? -1
                return "\(m.id.uuidString)|\(m.validFrom.timeIntervalSince1970)|\(end)"
            }
            .sorted()
            .joined(separator: ",")
    }

    @MainActor
    private func reconcileNow(force: Bool = false) async {
        followTodayIfNeeded()
        if SupabaseConfig.isConfigured == false { return }
        if isReconcilingSupabase { return }
        if force == false, let lastSupabaseSyncAt, Date().timeIntervalSince(lastSupabaseSyncAt) < 12 {
            return
        }

        isReconcilingSupabase = true
        defer {
            isReconcilingSupabase = false
            lastSupabaseSyncAt = Date()
        }

        await SupabaseSyncService.shared.reconcileAll(modelContext: modelContext)
    }

    private func previousAvailableDay(from day: Date) -> Date? {
        let start = Calendar.current.startOfDay(for: day)
        return availableDays.filter { $0 < start }.max()
    }

    private func nextAvailableDay(from day: Date) -> Date? {
        let start = Calendar.current.startOfDay(for: day)
        return availableDays.filter { $0 > start }.min()
    }

    private var scopedSnapshots: [CustomerControllerSnapshot] {
        refreshDerivedCacheIfNeeded()
        return derivedCache.scoped
    }

    private func latestSnapshots(in snaps: [CustomerControllerSnapshot]) -> [CustomerControllerSnapshot] {
        var bestByKey: [String: CustomerControllerSnapshot] = [:]
        bestByKey.reserveCapacity(min(snaps.count, 512))

        for snap in snaps {
            let key = "\(snap.serverId.uuidString)|\(snap.customerId)"
            if let existing = bestByKey[key] {
                if snap.capturedAt > existing.capturedAt {
                    bestByKey[key] = snap
                }
            } else {
                bestByKey[key] = snap
            }
        }
        return Array(bestByKey.values)
    }

    private var selectedHistoryTimestamp: Date? {
        scopedSnapshots.map(\.capturedAt).max()
    }

    private var viewingTimestampTitle: String {
        let stamp = selectedHistoryTimestamp ?? selectedDay
        return stamp.formatted(
            Date.FormatStyle()
                .weekday(.wide)
                .day()
                .month(.wide)
                .year()
                .hour()
                .minute()
                .second()
        )
    }

    private func controlUnitsTotalForServer(serverId: UUID) -> Int? {
        let snaps = latestSnapshots(in: scopedSnapshots).filter { $0.serverId == serverId }
        guard snaps.isEmpty == false else { return nil }
        return snaps.reduce(0) { $0 + $1.controllerCount }
    }

    private func totalControlUnitsForPartner(partnerId: UUID) -> Int? {
        let timestamp = selectedHistoryTimestamp ?? selectedDay
        let active = membershipsForPartner(partnerId: partnerId, at: timestamp)
        guard active.isEmpty == false else { return nil }
        let rows = partnerCustomerRows(memberships: active)
        return rows.reduce(0) { $0 + $1.controlUnits }
    }

    private var customersIndex: [CustomerIndexEntry] {
        let grouped = Dictionary(grouping: latestSnapshots, by: { "\($0.serverId.uuidString)|\($0.customerId)" })
        return grouped.compactMap { (_, snaps) in
            guard let first = snaps.first else { return nil }
            let name = first.customerName ?? "Customer \(first.customerId)"
            let display = "\(name) (\(first.serverName))"
            return CustomerIndexEntry(
                serverId: first.serverId,
                serverName: first.serverName,
                customerId: first.customerId,
                displayName: display,
                snapshots: snaps
            )
        }
    }

    private struct ModuleMeterCounts {
        let c: Int
        let z: Int
    }

    private enum MeterGroup {
        case c
        case z
    }

    private func moduleCounts(from snap: CustomerControllerSnapshot) -> [ModuleType: Int] {
        var out: [ModuleType: Int] = [:]
        for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
            if let type = ModuleType.fromDisplayName(entry.name) {
                out[type] = entry.count
            }
        }
        return out
    }

    private func meterGroup(for moduleType: ModuleType) -> MeterGroup? {
        switch moduleType {
        case .ampIO, .amsCPU, .gridCPU_LTE, .gridCPU_LoRa:
            return .c
        case .gridDOT_LTE, .gridDOT_LoRa, .gridDOT_Radar:
            return .z
        default:
            return nil
        }
    }

    private func allocateMetersByCapacity(total: Int, capacities: [ModuleType: Int]) -> [ModuleType: Int] {
        let positiveCaps = capacities.filter { $0.value > 0 }
        let capacityTotal = positiveCaps.values.reduce(0, +)
        guard total > 0, capacityTotal > 0 else { return [:] }

        let target = min(total, capacityTotal)
        var allocated: [ModuleType: Int] = [:]
        var fractions: [(type: ModuleType, fraction: Double)] = []
        var used = 0

        for type in ModuleClassifier.displayOrder {
            let cap = positiveCaps[type] ?? 0
            guard cap > 0 else { continue }
            let exact = (Double(target) * Double(cap)) / Double(capacityTotal)
            let base = min(cap, Int(exact.rounded(.down)))
            allocated[type] = base
            used += base
            fractions.append((type: type, fraction: exact - Double(base)))
        }

        var remaining = target - used
        if remaining > 0 {
            fractions.sort { lhs, rhs in
                if lhs.fraction != rhs.fraction { return lhs.fraction > rhs.fraction }
                let li = ModuleClassifier.displayOrder.firstIndex(of: lhs.type) ?? 99
                let ri = ModuleClassifier.displayOrder.firstIndex(of: rhs.type) ?? 99
                return li < ri
            }

            for item in fractions where remaining > 0 {
                let cap = positiveCaps[item.type] ?? 0
                let current = allocated[item.type] ?? 0
                if current < cap {
                    allocated[item.type] = current + 1
                    remaining -= 1
                }
            }

            if remaining > 0 {
                for type in ModuleClassifier.displayOrder where remaining > 0 {
                    let cap = positiveCaps[type] ?? 0
                    let current = allocated[type] ?? 0
                    if current < cap {
                        allocated[type] = current + 1
                        remaining -= 1
                    }
                }
            }
        }

        return allocated
    }

    private func meterCountsByModuleType(for snap: CustomerControllerSnapshot) -> [ModuleType: ModuleMeterCounts] {
        let counts = moduleCounts(from: snap)
        var cCapacities: [ModuleType: Int] = [:]
        var zCapacities: [ModuleType: Int] = [:]

        for (type, count) in counts {
            guard count > 0 else { continue }
            switch meterGroup(for: type) {
            case .c?:
                cCapacities[type] = count
            case .z?:
                zCapacities[type] = count
            case nil:
                break
            }
        }

        let cAllocation = allocateMetersByCapacity(total: snap.cMeterCount ?? 0, capacities: cCapacities)
        let zAllocation = allocateMetersByCapacity(total: snap.zMeterCount ?? 0, capacities: zCapacities)
        var out: [ModuleType: ModuleMeterCounts] = [:]
        for type in ModuleClassifier.displayOrder {
            let c = cAllocation[type] ?? 0
            let z = zAllocation[type] ?? 0
            if c > 0 || z > 0 {
                out[type] = ModuleMeterCounts(c: c, z: z)
            }
        }
        return out
    }

    private var moduleIndex: [ModuleIndexEntry] {
        var totals: [ModuleType: Int] = [:]
        var cTotals: [ModuleType: Int] = [:]
        var zTotals: [ModuleType: Int] = [:]
        totals.reserveCapacity(ModuleType.allCases.count)
        cTotals.reserveCapacity(ModuleType.allCases.count)
        zTotals.reserveCapacity(ModuleType.allCases.count)

        for snap in latestSnapshots {
            for (type, count) in moduleCounts(from: snap) {
                totals[type, default: 0] += count
            }
            for (type, meterCount) in meterCountsByModuleType(for: snap) {
                cTotals[type, default: 0] += meterCount.c
                zTotals[type, default: 0] += meterCount.z
            }
        }

        return ModuleClassifier.displayOrder.compactMap { t in
            guard let total = totals[t], total > 0 else { return nil }
            return ModuleIndexEntry(
                type: t,
                totalCount: total,
                cMeterCount: cTotals[t] ?? 0,
                zMeterCount: zTotals[t] ?? 0
            )
        }
    }

    private var totalModulesAllTypes: Int {
        moduleIndex.reduce(0) { $0 + $1.totalCount }
    }

    private var allModulesHistoryPoints: [AllModulesHistoryPoint] {
        // Match other pages: one historical point per day based on latest snapshot per server+customer.
        // Suspect zero readings are left out and the last valid reading is carried forward,
        // so a failed or partial refresh does not show up as a hole.
        let series = cachedDailySeries
        var out: [AllModulesHistoryPoint] = []
        out.reserveCapacity(series.count * (ModuleClassifier.displayOrder.count + 1))

        for entry in series {
            let capturedAt = entry.day
            let latestForDay = entry.snapshots

            var bucket: [ModuleType: Int] = [:]
            var dayTotal = 0
            for snap in latestForDay {
                for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                    guard let type = ModuleType.fromDisplayName(entry.name) else { continue }
                    bucket[type, default: 0] += entry.count
                    dayTotal += entry.count
                }
            }

            for type in ModuleClassifier.displayOrder {
                out.append(
                    AllModulesHistoryPoint(
                        capturedAt: capturedAt,
                        series: type.displayName,
                        value: bucket[type] ?? 0,
                        isTotal: false
                    )
                )
            }
            out.append(
                AllModulesHistoryPoint(
                    capturedAt: capturedAt,
                    series: "Total",
                    value: dayTotal,
                    isTotal: true
                )
            )
        }
        return out
    }

    private var allCustomersHistoryPoints: [AllModulesHistoryPoint] {
        // Same aggregate module history as "All Modules", shown in customer context.
        allModulesHistoryPoints
    }

    private var allServersTotalControlUnits: Int {
        latestSnapshots.reduce(0) { $0 + $1.controllerCount }
    }

    private var allCustomersTotalControlUnits: Int {
        allServersTotalControlUnits
    }

    private var allPartnersTotalControlUnits: Int {
        partners.reduce(0) { acc, p in acc + (totalControlUnitsForPartner(partnerId: p.id) ?? 0) }
    }

    private var allCustomerRows: [PartnerCustomerRow] {
        latestSnapshots.map { snap in
            var moduleCounts: [ModuleType: Int] = [:]
            for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                if let t = ModuleType.fromDisplayName(entry.name) {
                    moduleCounts[t] = entry.count
                }
            }
            return PartnerCustomerRow(
                serverId: snap.serverId,
                serverName: snap.serverName,
                customerId: snap.customerId,
                customerName: snap.customerName ?? "Customer \(snap.customerId)",
                controlUnits: snap.controllerCount,
                moduleCounts: moduleCounts,
                cMeterCount: snap.cMeterCount ?? 0,
                zMeterCount: snap.zMeterCount ?? 0,
                capturedAt: snap.capturedAt
            )
        }.sorted { ($0.serverName, $0.customerName) < ($1.serverName, $1.customerName) }
    }

    private struct ServerSummaryRow: Identifiable {
        var id: UUID { serverId }
        let serverId: UUID
        let serverName: String
        let controlUnits: Int
        let moduleCounts: [ModuleType: Int]
        let cMeterCount: Int
        let zMeterCount: Int
        let capturedAt: Date
    }

    private var serverSummaryRows: [ServerSummaryRow] {
        servers.compactMap { server in
            let snaps = latestSnapshots.filter { $0.serverId == server.id }
            guard !snaps.isEmpty else { return nil }
            let totalUnits = snaps.reduce(0) { $0 + $1.controllerCount }
            var moduleCounts: [ModuleType: Int] = [:]
            var cMeterCount = 0
            var zMeterCount = 0
            for snap in snaps {
                for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                    if let t = ModuleType.fromDisplayName(entry.name) {
                        moduleCounts[t, default: 0] += entry.count
                    }
                }
                cMeterCount += snap.cMeterCount ?? 0
                zMeterCount += snap.zMeterCount ?? 0
            }
            let latest = snaps.map(\.capturedAt).max() ?? Date()
            return ServerSummaryRow(
                serverId: server.id,
                serverName: server.name,
                controlUnits: totalUnits,
                moduleCounts: moduleCounts,
                cMeterCount: cMeterCount,
                zMeterCount: zMeterCount,
                capturedAt: latest
            )
        }
    }

    private struct PartnerSummaryRow: Identifiable {
        var id: UUID { partnerId }
        let partnerId: UUID
        let partnerName: String
        let controlUnits: Int
        let moduleCounts: [ModuleType: Int]
        let cMeterCount: Int
        let zMeterCount: Int
    }

    private var partnerSummaryRows: [PartnerSummaryRow] {
        let timestamp = selectedHistoryTimestamp ?? selectedDay
        return partners.compactMap { partner in
            let active = membershipsForPartner(partnerId: partner.id, at: timestamp)
            guard !active.isEmpty else { return nil }
            let customerRows = partnerCustomerRows(memberships: active)
            let totalUnits = customerRows.reduce(0) { $0 + $1.controlUnits }
            var moduleCounts: [ModuleType: Int] = [:]
            var cMeterCount = 0
            var zMeterCount = 0
            for row in customerRows {
                for (t, c) in row.moduleCounts {
                    moduleCounts[t, default: 0] += c
                }
                cMeterCount += row.cMeterCount
                zMeterCount += row.zMeterCount
            }
            return PartnerSummaryRow(
                partnerId: partner.id,
                partnerName: partner.name,
                controlUnits: totalUnits,
                moduleCounts: moduleCounts,
                cMeterCount: cMeterCount,
                zMeterCount: zMeterCount
            )
        }
    }

    private func activeMemberships(partnerId: UUID, at timestamp: Date) -> [PartnerCustomerMembership] {
        memberships
            .filter { $0.partnerId == partnerId }
            .filter { $0.isActive(at: timestamp) }
    }

    private func membershipsForPartner(partnerId: UUID, at timestamp: Date) -> [PartnerCustomerMembership] {
        let active = activeMemberships(partnerId: partnerId, at: timestamp)
        if active.isEmpty == false {
            return active
        }
        // Fallback for imported historical snapshots: include partner-linked customers
        // even if membership dates were not backfilled historically.
        // Only for dates before the partner's first membership. If memberships had started
        // by then and none is active, the customers were removed and must not be counted.
        let all = memberships.filter { $0.partnerId == partnerId }
        if all.contains(where: { $0.validFrom <= timestamp }) {
            return []
        }
        return all
    }

    private func partnerCustomerRows(memberships: [PartnerCustomerMembership]) -> [PartnerCustomerRow] {
        // Use the currently scoped snapshots (selected day), latest per server+customer.
        let snaps = latestSnapshots(in: scopedSnapshots)
        return partnerCustomerRows(memberships: memberships, from: snaps)
    }

    private func snapshotIndex(_ snaps: [CustomerControllerSnapshot]) -> [String: CustomerControllerSnapshot] {
        var snapByKey: [String: CustomerControllerSnapshot] = [:]
        snapByKey.reserveCapacity(snaps.count)
        for s in snaps {
            snapByKey["\(s.serverId.uuidString)|\(s.customerId)"] = s
        }
        return snapByKey
    }

    private func partnerCustomerRows(memberships: [PartnerCustomerMembership], from snaps: [CustomerControllerSnapshot]) -> [PartnerCustomerRow] {
        partnerCustomerRows(memberships: memberships, index: snapshotIndex(snaps))
    }

    private func partnerCustomerRows(memberships: [PartnerCustomerMembership], index snapByKey: [String: CustomerControllerSnapshot]) -> [PartnerCustomerRow] {

        var out: [PartnerCustomerRow] = []
        out.reserveCapacity(memberships.count)
        // A customer with two memberships of the same partner must only be counted once.
        var countedKeys = Set<String>()

        for m in memberships {
            let key = "\(m.serverId.uuidString)|\(m.customerId)"
            guard let snap = snapByKey[key] else { continue }
            guard countedKeys.insert("\(m.partnerId.uuidString)|\(key)").inserted else { continue }

            var moduleCounts: [ModuleType: Int] = [:]
            for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                if let t = ModuleType.fromDisplayName(entry.name) {
                    moduleCounts[t] = entry.count
                }
            }

            out.append(
                PartnerCustomerRow(
                    serverId: m.serverId,
                    serverName: m.serverName,
                    customerId: m.customerId,
                    customerName: m.customerName ?? (snap.customerName ?? "Customer \(m.customerId)"),
                    controlUnits: snap.controllerCount,
                    moduleCounts: moduleCounts,
                    cMeterCount: snap.cMeterCount ?? 0,
                    zMeterCount: snap.zMeterCount ?? 0,
                    capturedAt: snap.capturedAt
                )
            )
        }

        return out.sorted { ($0.serverName, $0.customerName) < ($1.serverName, $1.customerName) }
    }

    private func historyPoints(for partnerRows: [PartnerCustomerRow], capturedAt: Date) -> [AllModulesHistoryPoint] {
        var bucket: [ModuleType: Int] = [:]
        var total = 0
        for row in partnerRows {
            for (type, count) in row.moduleCounts {
                bucket[type, default: 0] += count
                total += count
            }
        }

        var points: [AllModulesHistoryPoint] = []
        points.reserveCapacity(ModuleClassifier.displayOrder.count + 1)
        for type in ModuleClassifier.displayOrder {
            points.append(
                AllModulesHistoryPoint(
                    capturedAt: capturedAt,
                    series: type.displayName,
                    value: bucket[type] ?? 0,
                    isTotal: false
                )
            )
        }
        points.append(
            AllModulesHistoryPoint(
                capturedAt: capturedAt,
                series: "Total",
                value: total,
                isTotal: true
            )
        )
        return points
    }

    private func partnerHistoryPoints(partnerId: UUID) -> [AllModulesHistoryPoint] {
        let series = cachedDailySeries
        var out: [AllModulesHistoryPoint] = []
        out.reserveCapacity(series.count * (ModuleClassifier.displayOrder.count + 1))

        for entry in series {
            let capturedDay = entry.day
            let latestForDay = entry.snapshots
            let timestamp = entry.latestCapture
            let active = membershipsForPartner(partnerId: partnerId, at: timestamp)
            let rows = partnerCustomerRows(memberships: active, from: latestForDay)
            out.append(contentsOf: historyPoints(for: rows, capturedAt: capturedDay))
        }

        return out
    }

    private var allPartnersHistoryPoints: [AllModulesHistoryPoint] {
        let series = cachedDailySeries
        var out: [AllModulesHistoryPoint] = []
        out.reserveCapacity(series.count * (ModuleClassifier.displayOrder.count + 1))

        for entry in series {
            let capturedDay = entry.day
            let latestForDay = entry.snapshots
            let timestamp = entry.latestCapture

            // One lookup table per day, shared by all partners.
            let index = snapshotIndex(latestForDay)
            var rows: [PartnerCustomerRow] = []
            for partner in partners {
                let active = membershipsForPartner(partnerId: partner.id, at: timestamp)
                rows.append(contentsOf: partnerCustomerRows(memberships: active, index: index))
            }
            out.append(contentsOf: historyPoints(for: rows, capturedAt: capturedDay))
        }

        return out
    }

    private func aggregateModuleCountsPartner(rows: [PartnerCustomerRow]) -> [ModuleType: Int] {
        var totals: [ModuleType: Int] = [:]
        totals.reserveCapacity(ModuleType.allCases.count)
        for row in rows {
            for (t, c) in row.moduleCounts {
                totals[t, default: 0] += c
            }
        }
        return totals
    }

    @MainActor
    private func exportPartnerTable(partnerName: String, rows: [PartnerCustomerRow]) {
        let headers: [String] = ["Customer", "Control units"] + ModuleClassifier.displayOrder.map(\.displayName) + ["C-meters", "Z-meters", "Captured"]
        let body: [[String]] = rows.map { row in
            var line: [String] = []
            line.append("\(row.customerName) (\(row.serverName))")
            line.append(String(row.controlUnits))
            for t in ModuleClassifier.displayOrder {
                line.append(String(row.moduleCounts[t] ?? 0))
            }
            line.append(String(row.cMeterCount))
            line.append(String(row.zMeterCount))
            line.append(row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard)))
            return line
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        do {
            try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-partner-\(partnerName)-\(viewingTimestampTitle)"), csv: csv)
        } catch {
            exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func deletePartner(partnerId: UUID) {
        if let partner = partners.first(where: { $0.id == partnerId }) {
            // Delete partner and all memberships (historical too).
            for m in memberships where m.partnerId == partnerId {
                modelContext.insert(DeletedRecord(id: m.id, tableName: SupabaseTable.memberships))
                modelContext.delete(m)
            }
            modelContext.insert(DeletedRecord(id: partner.id, tableName: SupabaseTable.partners))
            modelContext.delete(partner)
            Task {
                await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
            }
        }
    }

    private func moduleBreakdown(for type: ModuleType) -> [ModuleBreakdownRow] {
        var out: [ModuleBreakdownRow] = []

        for snap in latestSnapshots {
            let counts = moduleCounts(from: snap)
            guard let count = counts[type], count > 0 else { continue }
            let meterByType = meterCountsByModuleType(for: snap)
            out.append(
                ModuleBreakdownRow(
                    serverId: snap.serverId,
                    serverName: snap.serverName,
                    customerId: snap.customerId,
                    customerName: snap.customerName ?? "Customer \(snap.customerId)",
                    count: count,
                    cMeterCount: meterByType[type]?.c ?? 0,
                    zMeterCount: meterByType[type]?.z ?? 0,
                    capturedAt: snap.capturedAt
                )
            )
        }

        return out.sorted { ($0.serverName, $0.customerName) < ($1.serverName, $1.customerName) }
    }

    private func latestRowsForServer(serverId: UUID) -> [CustomerRow] {
        let snaps = latestSnapshots.filter { $0.serverId == serverId }
        return snaps.map { snap in
            // Recreate a lightweight row model for the existing server table.
            var moduleCounts: [ModuleType: Int] = [:]
            for entry in ModuleClassifier.orderedCounts(fromJSON: snap.moduleCountsJSON) {
                if let t = ModuleType.fromDisplayName(entry.name) {
                    moduleCounts[t] = entry.count
                }
            }
            return CustomerRow(
                customerId: snap.customerId,
                customerName: snap.customerName,
                controllerCount: snap.controllerCount,
                moduleCounts: moduleCounts,
                cMeterCount: snap.cMeterCount ?? 0,
                zMeterCount: snap.zMeterCount ?? 0,
                capturedAt: snap.capturedAt
            )
        }
        .sorted(by: { $0.customerId < $1.customerId })
    }

    private func aggregateModuleCounts(rows: [CustomerRow]) -> [ModuleType: Int] {
        var totals: [ModuleType: Int] = [:]
        totals.reserveCapacity(ModuleType.allCases.count)
        for row in rows {
            for (t, c) in row.moduleCounts {
                totals[t, default: 0] += c
            }
        }
        return totals
    }

    private func moduleHeader(_ type: ModuleType, totals: [ModuleType: Int]) -> String {
        "\(type.displayName) (\(TableNumberFormat.string(totals[type] ?? 0)))"
    }

    private func ServerModulesMatrix(server: GLServerConfig, rows: [CustomerRow], totals: [ModuleType: Int], cMetersTotal: Int, zMetersTotal: Int) -> some View {
        ServerModulesMatrixView(
            serverName: server.name,
            rows: rows,
            totals: totals,
            cMetersTotal: cMetersTotal,
            zMetersTotal: zMetersTotal,
            moduleHeader: moduleHeader,
            customerDisplayName: customerDisplayName
        )
    }

    private func PartnerModulesMatrix(rows: [PartnerCustomerRow], totals: [ModuleType: Int], cMetersTotal: Int, zMetersTotal: Int) -> some View {
        PartnerModulesMatrixView(
            rows: rows,
            totals: totals,
            cMetersTotal: cMetersTotal,
            zMetersTotal: zMetersTotal,
            moduleHeader: moduleHeader
        )
    }

    private struct ServerModulesMatrixView: View {
        let serverName: String
        let rows: [CustomerRow]
        let totals: [ModuleType: Int]
        let cMetersTotal: Int
        let zMetersTotal: Int
        let moduleHeader: (ModuleType, [ModuleType: Int]) -> String
        let customerDisplayName: (String?, Int, String) -> String

        private enum SortKey: Hashable {
            case customer
            case controlUnits
            case cMeters
            case zMeters
            case captured
            case module(ModuleType)
        }

        @State private var sortKey: SortKey = .customer
        @State private var isAscending: Bool = true

        var body: some View {
            let types = ModuleClassifier.displayOrder
            let columnCount = 2 + types.count + 2 + 1

            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortHeaderButton(title: "Customer", active: sortKey == .customer) { toggle(.customer) }
                            SortHeaderButton(title: "Control units", active: sortKey == .controlUnits) { toggle(.controlUnits) }
                            ForEach(types, id: \.self) { t in
                                SortHeaderButton(title: moduleHeader(t, totals), active: sortKey == .module(t)) { toggle(.module(t)) }
                            }
                            SortHeaderButton(title: "C-meters (\(TableNumberFormat.string(cMetersTotal)))", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortHeaderButton(title: "Z-meters (\(TableNumberFormat.string(zMetersTotal)))", active: sortKey == .zMeters) { toggle(.zMeters) }
                            SortHeaderButton(title: "Captured", active: sortKey == .captured) { toggle(.captured) }
                        }

                        GridRow {
                            Divider().gridCellColumns(columnCount)
                        }

                        ForEach(Array(sortedRows.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                Text(customerDisplayName(row.customerName, row.customerId, serverName))
                                Text(TableNumberFormat.string(row.controllerCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                ForEach(types, id: \.self) { t in
                                    Text(TableNumberFormat.string(row.moduleCounts[t] ?? 0))
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                Text(TableNumberFormat.string(row.cMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(row.zMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(row.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                    .foregroundStyle(.secondary)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedRows: [CustomerRow] {
            let decorated: [(CustomerRow, String)] = rows.map { r in
                let name = r.customerName ?? "Customer \(r.customerId)"
                return (r, name)
            }

            let baseSorted = decorated.sorted { a, b in
                let lhs = a.0
                let rhs = b.0
                switch sortKey {
                case .customer:
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .controlUnits:
                    if lhs.controllerCount != rhs.controllerCount { return lhs.controllerCount < rhs.controllerCount }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .cMeters:
                    let lc = lhs.cMeterCount
                    let rc = rhs.cMeterCount
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .zMeters:
                    let lc = lhs.zMeterCount
                    let rc = rhs.zMeterCount
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .captured:
                    if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .module(let t):
                    let lc = lhs.moduleCounts[t] ?? 0
                    let rc = rhs.moduleCounts[t] ?? 0
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                }
            }
            .map(\.0)

            return isAscending ? baseSorted : baseSorted.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key {
                isAscending.toggle()
            } else {
                sortKey = key
                isAscending = true
            }
        }

        private func SortHeaderButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private struct PartnerModulesMatrixView: View {
        let rows: [PartnerCustomerRow]
        let totals: [ModuleType: Int]
        let cMetersTotal: Int
        let zMetersTotal: Int
        let moduleHeader: (ModuleType, [ModuleType: Int]) -> String

        private enum SortKey: Hashable {
            case customer
            case controlUnits
            case cMeters
            case zMeters
            case captured
            case module(ModuleType)
        }

        @State private var sortKey: SortKey = .customer
        @State private var isAscending: Bool = true

        var body: some View {
            let types = ModuleClassifier.displayOrder
            let columnCount = 2 + types.count + 2 + 1

            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortHeaderButton(title: "Customer", active: sortKey == .customer) { toggle(.customer) }
                            SortHeaderButton(title: "Control units", active: sortKey == .controlUnits) { toggle(.controlUnits) }
                            ForEach(types, id: \.self) { t in
                                SortHeaderButton(title: moduleHeader(t, totals), active: sortKey == .module(t)) { toggle(.module(t)) }
                            }
                            SortHeaderButton(title: "C-meters (\(TableNumberFormat.string(cMetersTotal)))", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortHeaderButton(title: "Z-meters (\(TableNumberFormat.string(zMetersTotal)))", active: sortKey == .zMeters) { toggle(.zMeters) }
                            SortHeaderButton(title: "Captured", active: sortKey == .captured) { toggle(.captured) }
                        }

                        GridRow {
                            Divider().gridCellColumns(columnCount)
                        }

                        ForEach(Array(sortedRows.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                Text("\(row.customerName) (\(row.serverName))")
                                Text(TableNumberFormat.string(row.controlUnits))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                ForEach(types, id: \.self) { t in
                                    Text(TableNumberFormat.string(row.moduleCounts[t] ?? 0))
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                Text(TableNumberFormat.string(row.cMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(row.zMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(row.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                    .foregroundStyle(.secondary)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedRows: [PartnerCustomerRow] {
            let decorated: [(PartnerCustomerRow, String)] = rows.map { r in
                (r, "\(r.customerName) (\(r.serverName))")
            }

            let baseSorted = decorated.sorted { a, b in
                let lhs = a.0
                let rhs = b.0
                switch sortKey {
                case .customer:
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .controlUnits:
                    if lhs.controlUnits != rhs.controlUnits { return lhs.controlUnits < rhs.controlUnits }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .cMeters:
                    let lc = lhs.cMeterCount
                    let rc = rhs.cMeterCount
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .zMeters:
                    let lc = lhs.zMeterCount
                    let rc = rhs.zMeterCount
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .captured:
                    if lhs.capturedAt != rhs.capturedAt { return lhs.capturedAt < rhs.capturedAt }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                case .module(let t):
                    let lc = lhs.moduleCounts[t] ?? 0
                    let rc = rhs.moduleCounts[t] ?? 0
                    if lc != rc { return lc < rc }
                    return a.1.localizedStandardCompare(b.1) == .orderedAscending
                }
            }
            .map(\.0)

            return isAscending ? baseSorted : baseSorted.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key {
                isAscending.toggle()
            } else {
                sortKey = key
                isAscending = true
            }
        }

        private func SortHeaderButton(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: – "All Servers" matrix

    private struct AllServersMatrixView: View {
        let rows: [ServerSummaryRow]
        let totals: [ModuleType: Int]
        let cMetersTotal: Int
        let zMetersTotal: Int
        let moduleHeader: (ModuleType, [ModuleType: Int]) -> String

        private enum SortKey: Hashable {
            case server, controlUnits, cMeters, zMeters, captured, module(ModuleType)
        }

        @State private var sortKey: SortKey = .server
        @State private var isAscending: Bool = true

        var body: some View {
            let types = ModuleClassifier.displayOrder
            let columnCount = 2 + types.count + 2 + 1

            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortBtn(title: "Server", active: sortKey == .server) { toggle(.server) }
                            SortBtn(title: "Control units", active: sortKey == .controlUnits) { toggle(.controlUnits) }
                            ForEach(types, id: \.self) { t in
                                SortBtn(title: moduleHeader(t, totals), active: sortKey == .module(t)) { toggle(.module(t)) }
                            }
                            SortBtn(title: "C-meters (\(TableNumberFormat.string(cMetersTotal)))", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortBtn(title: "Z-meters (\(TableNumberFormat.string(zMetersTotal)))", active: sortKey == .zMeters) { toggle(.zMeters) }
                            SortBtn(title: "Captured", active: sortKey == .captured) { toggle(.captured) }
                        }
                        GridRow { Divider().gridCellColumns(columnCount) }
                        ForEach(Array(sortedRows.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                Text(row.serverName)
                                Text(TableNumberFormat.string(row.controlUnits))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                ForEach(types, id: \.self) { t in
                                    Text(TableNumberFormat.string(row.moduleCounts[t] ?? 0))
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                Text(TableNumberFormat.string(row.cMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(row.zMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(row.capturedAt, format: Date.FormatStyle(date: .abbreviated, time: .standard))
                                    .foregroundStyle(.secondary)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedRows: [ServerSummaryRow] {
            let base = rows.sorted { a, b in
                switch sortKey {
                case .server:
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .controlUnits:
                    if a.controlUnits != b.controlUnits { return a.controlUnits < b.controlUnits }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .cMeters:
                    let lc = a.cMeterCount; let rc = b.cMeterCount
                    if lc != rc { return lc < rc }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .zMeters:
                    let lc = a.zMeterCount; let rc = b.zMeterCount
                    if lc != rc { return lc < rc }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .captured:
                    if a.capturedAt != b.capturedAt { return a.capturedAt < b.capturedAt }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                case .module(let t):
                    let lc = a.moduleCounts[t] ?? 0; let rc = b.moduleCounts[t] ?? 0
                    if lc != rc { return lc < rc }
                    return a.serverName.localizedStandardCompare(b.serverName) == .orderedAscending
                }
            }
            return isAscending ? base : base.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key { isAscending.toggle() } else { sortKey = key; isAscending = true }
        }

        private func SortBtn(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: – "All Modules" matrix

    private struct AllModulesMatrixView: View {
        let entries: [ModuleIndexEntry]
        let breakdownForType: (ModuleType) -> [ModuleBreakdownRow]

        private enum SortKey: Hashable { case moduleType, total, cMeters, zMeters, servers, customers }

        @State private var sortKey: SortKey = .moduleType
        @State private var isAscending: Bool = true

        var body: some View {
            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortBtn(title: "Module type", active: sortKey == .moduleType) { toggle(.moduleType) }
                            SortBtn(title: "Total", active: sortKey == .total) { toggle(.total) }
                            SortBtn(title: "C-meters", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortBtn(title: "Z-meters", active: sortKey == .zMeters) { toggle(.zMeters) }
                            SortBtn(title: "Servers", active: sortKey == .servers) { toggle(.servers) }
                            SortBtn(title: "Customers", active: sortKey == .customers) { toggle(.customers) }
                        }
                        GridRow { Divider().gridCellColumns(6) }
                        ForEach(Array(sortedEntries.enumerated()), id: \.element.type) { index, entry in
                            let breakdown = breakdownForType(entry.type)
                            let serverCount = Set(breakdown.map(\.serverId)).count
                            let customerCount = breakdown.count
                            GridRow {
                                Text(entry.type.displayName)
                                Text(TableNumberFormat.string(entry.totalCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(entry.cMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(entry.zMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(serverCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(customerCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedEntries: [ModuleIndexEntry] {
            let base = entries.sorted { a, b in
                switch sortKey {
                case .moduleType:
                    let ai = ModuleClassifier.displayOrder.firstIndex(of: a.type) ?? 99
                    let bi = ModuleClassifier.displayOrder.firstIndex(of: b.type) ?? 99
                    return ai < bi
                case .total:
                    if a.totalCount != b.totalCount { return a.totalCount < b.totalCount }
                    return a.type.displayName < b.type.displayName
                case .cMeters:
                    if a.cMeterCount != b.cMeterCount { return a.cMeterCount < b.cMeterCount }
                    return a.type.displayName < b.type.displayName
                case .zMeters:
                    if a.zMeterCount != b.zMeterCount { return a.zMeterCount < b.zMeterCount }
                    return a.type.displayName < b.type.displayName
                case .servers, .customers:
                    return a.type.displayName < b.type.displayName
                }
            }
            return isAscending ? base : base.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key { isAscending.toggle() } else { sortKey = key; isAscending = true }
        }

        private func SortBtn(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private struct AllModulesHistogramView: View {
        let points: [AllModulesHistoryPoint]

        var body: some View {
            Chart(points) { point in
                if point.isTotal {
                    LineMark(
                        x: .value("Captured", point.capturedAt),
                        y: .value("Count", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .lineStyle(StrokeStyle(lineWidth: 3))
                } else {
                    LineMark(
                        x: .value("Captured", point.capturedAt),
                        y: .value("Count", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                }
            }
            .chartLegend(position: .bottom, alignment: .leading)
        }
    }

    // MARK: – "All Partners" matrix

    private struct AllPartnersMatrixView: View {
        let rows: [PartnerSummaryRow]
        let totals: [ModuleType: Int]
        let cMetersTotal: Int
        let zMetersTotal: Int
        let moduleHeader: (ModuleType, [ModuleType: Int]) -> String

        private enum SortKey: Hashable {
            case partner, controlUnits, cMeters, zMeters, module(ModuleType)
        }

        @State private var sortKey: SortKey = .partner
        @State private var isAscending: Bool = true

        var body: some View {
            let types = ModuleClassifier.displayOrder
            let columnCount = 2 + types.count + 2

            HStack(alignment: .top, spacing: 0) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                        GridRow {
                            SortBtn(title: "Partner", active: sortKey == .partner) { toggle(.partner) }
                            SortBtn(title: "Control units", active: sortKey == .controlUnits) { toggle(.controlUnits) }
                            ForEach(types, id: \.self) { t in
                                SortBtn(title: moduleHeader(t, totals), active: sortKey == .module(t)) { toggle(.module(t)) }
                            }
                            SortBtn(title: "C-meters (\(TableNumberFormat.string(cMetersTotal)))", active: sortKey == .cMeters) { toggle(.cMeters) }
                            SortBtn(title: "Z-meters (\(TableNumberFormat.string(zMetersTotal)))", active: sortKey == .zMeters) { toggle(.zMeters) }
                        }
                        GridRow { Divider().gridCellColumns(columnCount) }
                        ForEach(Array(sortedRows.enumerated()), id: \.element.id) { index, row in
                            GridRow {
                                Text(row.partnerName)
                                Text(TableNumberFormat.string(row.controlUnits))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                ForEach(types, id: \.self) { t in
                                    Text(TableNumberFormat.string(row.moduleCounts[t] ?? 0))
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                }
                                Text(TableNumberFormat.string(row.cMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                Text(TableNumberFormat.string(row.zMeterCount))
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            .background(tableRowBackground(index))
                        }
                    }
                    .padding(.vertical, 2)
                }
                Spacer(minLength: 0)
            }
        }

        private var sortedRows: [PartnerSummaryRow] {
            let base = rows.sorted { a, b in
                switch sortKey {
                case .partner:
                    return a.partnerName.localizedStandardCompare(b.partnerName) == .orderedAscending
                case .controlUnits:
                    if a.controlUnits != b.controlUnits { return a.controlUnits < b.controlUnits }
                    return a.partnerName.localizedStandardCompare(b.partnerName) == .orderedAscending
                case .cMeters:
                    let lc = a.cMeterCount; let rc = b.cMeterCount
                    if lc != rc { return lc < rc }
                    return a.partnerName.localizedStandardCompare(b.partnerName) == .orderedAscending
                case .zMeters:
                    let lc = a.zMeterCount; let rc = b.zMeterCount
                    if lc != rc { return lc < rc }
                    return a.partnerName.localizedStandardCompare(b.partnerName) == .orderedAscending
                case .module(let t):
                    let lc = a.moduleCounts[t] ?? 0; let rc = b.moduleCounts[t] ?? 0
                    if lc != rc { return lc < rc }
                    return a.partnerName.localizedStandardCompare(b.partnerName) == .orderedAscending
                }
            }
            return isAscending ? base : base.reversed()
        }

        private func toggle(_ key: SortKey) {
            if sortKey == key { isAscending.toggle() } else { sortKey = key; isAscending = true }
        }

        private func SortBtn(title: String, active: Bool, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(title).font(.headline)
                    if active {
                        Image(systemName: isAscending ? "chevron.up" : "chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func customerDisplayName(customerName: String?, customerId: Int, serverName: String) -> String {
        let name = customerName ?? "Customer \(customerId)"
        return "\(name) (\(serverName))"
    }

    @MainActor
    private func exportServerTable(server: GLServerConfig, rows: [CustomerRow]) throws {
        let headers: [String] = ["Customer", "Control units"] + ModuleClassifier.displayOrder.map(\.displayName) + ["C-meters", "Z-meters", "Captured"]
        let body: [[String]] = rows.map { row in
            var line: [String] = []
            line.append(customerDisplayName(customerName: row.customerName, customerId: row.customerId, serverName: server.name))
            line.append(String(row.controllerCount))
            for t in ModuleClassifier.displayOrder {
                line.append(String(row.moduleCounts[t] ?? 0))
            }
            line.append(String(row.cMeterCount))
            line.append(String(row.zMeterCount))
            line.append(row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard)))
            return line
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-\(server.name)-\(viewingTimestampTitle)"), csv: csv)
    }

    @MainActor
    private func exportModuleTable(moduleType: ModuleType, rows: [ModuleBreakdownRow]) throws {
        let headers = ["Module type", "Server", "Customer", "Count", "C-meters", "Z-meters", "Captured"]
        let body: [[String]] = rows.map { row in
            [
                moduleType.displayName,
                row.serverName,
                "\(row.customerName) (\(row.serverName))",
                String(row.count),
                String(row.cMeterCount),
                String(row.zMeterCount),
                row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard))
            ]
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-\(moduleType.displayName)-\(viewingTimestampTitle)"), csv: csv)
    }

    @MainActor
    private func exportAllServersTable(rows: [ServerSummaryRow]) throws {
        let headers: [String] = ["Server", "Control units"] + ModuleClassifier.displayOrder.map(\.displayName) + ["C-meters", "Z-meters", "Captured"]
        let body: [[String]] = rows.map { row in
            var line: [String] = []
            line.append(row.serverName)
            line.append(String(row.controlUnits))
            for t in ModuleClassifier.displayOrder {
                line.append(String(row.moduleCounts[t] ?? 0))
            }
            line.append(String(row.cMeterCount))
            line.append(String(row.zMeterCount))
            line.append(row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard)))
            return line
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-all-servers-\(viewingTimestampTitle)"), csv: csv)
    }

    @MainActor
    private func exportAllCustomersTable(rows: [PartnerCustomerRow]) throws {
        let headers: [String] = ["Customer", "Control units"] + ModuleClassifier.displayOrder.map(\.displayName) + ["C-meters", "Z-meters", "Captured"]
        let body: [[String]] = rows.map { row in
            var line: [String] = []
            line.append("\(row.customerName) (\(row.serverName))")
            line.append(String(row.controlUnits))
            for t in ModuleClassifier.displayOrder {
                line.append(String(row.moduleCounts[t] ?? 0))
            }
            line.append(String(row.cMeterCount))
            line.append(String(row.zMeterCount))
            line.append(row.capturedAt.formatted(Date.FormatStyle(date: .numeric, time: .standard)))
            return line
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-all-customers-\(viewingTimestampTitle)"), csv: csv)
    }

    @MainActor
    private func exportAllModulesTable(entries: [ModuleIndexEntry]) throws {
        let headers = ["Module type", "Total", "C-meters", "Z-meters", "Servers", "Customers"]
        let body: [[String]] = entries.map { entry in
            let breakdown = moduleBreakdown(for: entry.type)
            let serverCount = Set(breakdown.map(\.serverId)).count
            let customerCount = breakdown.count
            return [
                entry.type.displayName,
                String(entry.totalCount),
                String(entry.cMeterCount),
                String(entry.zMeterCount),
                String(serverCount),
                String(customerCount)
            ]
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-all-module-types-\(viewingTimestampTitle)"), csv: csv)
    }

    @MainActor
    private func exportAllPartnersTable(rows: [PartnerSummaryRow]) throws {
        let headers: [String] = ["Partner", "Control units"] + ModuleClassifier.displayOrder.map(\.displayName) + ["C-meters", "Z-meters"]
        let body: [[String]] = rows.map { row in
            var line: [String] = []
            line.append(row.partnerName)
            line.append(String(row.controlUnits))
            for t in ModuleClassifier.displayOrder {
                line.append(String(row.moduleCounts[t] ?? 0))
            }
            line.append(String(row.cMeterCount))
            line.append(String(row.zMeterCount))
            return line
        }
        let csv = CSVExport.makeCSV(headers: headers, rows: body)
        try CSVExport.saveCSV(defaultFileName: safeFileName("gridlight-all-partners-\(viewingTimestampTitle)"), csv: csv)
    }

    private func safeFileName(_ name: String) -> String {
        // Avoid characters that are illegal or awkward in filenames.
        name
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
    }

    // MARK: – Billing Summary Grid

    private func BillingSummaryGrid(billingCustomers: [BillingCustomer]) -> some View {
        BillingSummaryGridView(billingCustomers: billingCustomers)
    }

    private struct BillingSummaryGridView: View {
        let billingCustomers: [BillingCustomer]

        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Name").font(.caption).bold()
                    Text("e-conomic #").font(.caption).bold()
                    Text("Linked Partner").font(.caption).bold()
                    Text("Linked Customer").font(.caption).bold()
                }

                GridRow {
                    Divider().gridCellColumns(4)
                }

                ForEach(Array(billingCustomers.enumerated()), id: \.element.id) { index, bc in
                    GridRow {
                        Text(bc.economicCustomerName)
                        Text(String(bc.economicCustomerNumber))
                            .monospacedDigit()
                        Text(bc.linkedPartnerName ?? "–")
                            .foregroundStyle(bc.linkedPartnerName == nil ? .secondary : .primary)
                        Text(bc.linkedCustomerName ?? "–")
                            .foregroundStyle(bc.linkedCustomerName == nil ? .secondary : .primary)
                    }
                    .background(tableRowBackground(index))
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: – Billing Customer Detail Content

    private struct BillingCustomerDetailContent: View {
        let billingCustomer: BillingCustomer?
        let partners: [Partner]
        let memberships: [PartnerCustomerMembership]
        let scopedSnapshots: [CustomerControllerSnapshot]
        let selectedDay: Date
        let selectedHistoryTimestamp: Date?
        let activeMemberships: (UUID, Date) -> [PartnerCustomerMembership]
        let partnerCustomerRows: ([PartnerCustomerMembership]) -> [PartnerCustomerRow]
        let aggregateModuleCountsPartner: ([PartnerCustomerRow]) -> [ModuleType: Int]
        let moduleHeader: (ModuleType, [ModuleType: Int]) -> String
        let deleteBillingCustomer: () -> Void
        @Binding var confirmDeleteBillingCustomer: Bool

        @State private var invoices: [EconomicInvoice] = []
        @State private var isLoadingInvoices = true
        @State private var invoiceError: String?
        @State private var pdfData: Data?
        @State private var isLoadingPDF = false
        @State private var selectedInvoiceNumber: Int?

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Header
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(billingCustomer?.economicCustomerName ?? "Billing Customer")
                                .font(.title2).bold()
                            Text("e-conomic #\(billingCustomer?.economicCustomerNumber ?? 0)")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()

                        Button(role: .destructive) {
                            confirmDeleteBillingCustomer = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }

                    // Linked partner data
                    if let partnerId = billingCustomer?.linkedPartnerId {
                        let timestamp = selectedHistoryTimestamp ?? selectedDay
                        let active = activeMemberships(partnerId, timestamp)
                        let customerRows = partnerCustomerRows(active)
                        let totals = aggregateModuleCountsPartner(customerRows)
                        let totalUnits = customerRows.reduce(0) { $0 + $1.controlUnits }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Partner: \(billingCustomer?.linkedPartnerName ?? "")")
                                .font(.headline)
                            Text("Control units: \(totalUnits)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        if !customerRows.isEmpty {
                            let cMetersTotal = customerRows.reduce(0) { $0 + $1.cMeterCount }
                            let zMetersTotal = customerRows.reduce(0) { $0 + $1.zMeterCount }
                            PartnerModulesMatrixView(
                                rows: customerRows,
                                totals: totals,
                                cMetersTotal: cMetersTotal,
                                zMetersTotal: zMetersTotal,
                                moduleHeader: moduleHeader
                            )
                        }
                    }

                    // Linked customer data
                    if let linkedCustomerName = billingCustomer?.linkedCustomerName {
                        Text("Customer: \(linkedCustomerName)")
                            .font(.headline)
                    }

                    Divider()

                    // Invoice history
                    Text("Invoices").font(.headline)

                    if isLoadingInvoices {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading invoices...")
                        }
                    } else if let invoiceError {
                        Text(invoiceError).foregroundStyle(.red)
                    } else if invoices.isEmpty {
                        Text("No invoices found")
                            .foregroundStyle(.secondary)
                    } else {
                        InvoiceListView(
                            invoices: invoices,
                            selectedInvoiceNumber: $selectedInvoiceNumber,
                            onSelect: fetchAndShowPDF
                        )
                    }

                    // PDF viewer
                    if isLoadingPDF {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading PDF...")
                        }
                    }
                    if let pdfData {
                        PDFViewRepresentable(data: pdfData)
                            .frame(minHeight: 700)
                    }
                }
                .padding()
            }
            .task {
                await loadInvoices()
            }
            .alert("Delete billing customer?", isPresented: $confirmDeleteBillingCustomer) {
                Button("Delete", role: .destructive) {
                    deleteBillingCustomer()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This only removes the billing customer from this app.")
            }
        }

        private func loadInvoices() async {
            guard let bc = billingCustomer else {
                isLoadingInvoices = false
                return
            }
            do {
                let client = try EconomicAPIClient.fromKeychain()
                invoices = try await client.fetchBookedInvoices(customerNumber: bc.economicCustomerNumber)
                isLoadingInvoices = false
            } catch {
                invoiceError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                isLoadingInvoices = false
            }
        }

        private func fetchAndShowPDF(invoiceNumber: Int) {
            selectedInvoiceNumber = invoiceNumber
            pdfData = nil
            isLoadingPDF = true
            Task {
                do {
                    let client = try EconomicAPIClient.fromKeychain()
                    let data = try await client.fetchInvoicePDF(invoiceNumber: invoiceNumber)
                    // Another invoice may have been selected while this one was downloading.
                    guard selectedInvoiceNumber == invoiceNumber else { return }
                    pdfData = data
                    isLoadingPDF = false
                } catch {
                    guard selectedInvoiceNumber == invoiceNumber else { return }
                    invoiceError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    isLoadingPDF = false
                }
            }
        }
    }

    private struct InvoiceListView: View {
        let invoices: [EconomicInvoice]
        @Binding var selectedInvoiceNumber: Int?
        let onSelect: (Int) -> Void

        private static let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .none
            return f
        }()

        private static let amountFormatter: NumberFormatter = {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.groupingSeparator = "."
            f.decimalSeparator = ","
            f.maximumFractionDigits = 2
            f.minimumFractionDigits = 2
            f.locale = Locale(identifier: "da_DK")
            return f
        }()

        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Invoice #").font(.caption).bold()
                    Text("Date").font(.caption).bold()
                    Text("Amount").font(.caption).bold()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text("Currency").font(.caption).bold()
                }

                GridRow {
                    Divider().gridCellColumns(4)
                }

                ForEach(Array(invoices.enumerated()), id: \.element.id) { index, inv in
                    GridRow {
                        Text(String(inv.bookedInvoiceNumber))
                            .monospacedDigit()
                        Text(inv.parsedDate.map { Self.dateFormatter.string(from: $0) } ?? inv.date)
                        Text(inv.grossAmount.map { Self.amountFormatter.string(from: NSNumber(value: $0)) ?? String($0) } ?? "–")
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        Text(inv.currency ?? "")
                            .foregroundStyle(.secondary)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(selectedInvoiceNumber == inv.bookedInvoiceNumber
                                  ? Color.accentColor.opacity(0.18)
                                  : tableRowBackground(index))
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelect(inv.bookedInvoiceNumber)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [GLServerConfig.self, CustomerControllerSnapshot.self, BillingCustomer.self], inMemory: true)
}

// (moved to navigation title)

/// Derived snapshot data that is expensive to rebuild on every screen update.
/// A plain class on purpose: filling it must not trigger a new update.
final class SnapshotDerivedCache {
    struct Signature: Equatable {
        let count: Int
        let newest: Date?
        let oldest: Date?
        let generation: Int
    }

    var scopedSignature: Signature?
    var scopedDay: Date?
    var scoped: [CustomerControllerSnapshot] = []
    var latest: [CustomerControllerSnapshot] = []

    var seriesSignature: Signature?
    var series: [SnapshotHistory.Day] = []
}
