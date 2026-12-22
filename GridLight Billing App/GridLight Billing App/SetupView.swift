import SwiftUI
import SwiftData

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \GLServerConfig.name) private var servers: [GLServerConfig]

    @State private var editingServer: GLServerConfig?
    @State private var isPresentingEditor = false
    @State private var economicGrantToken: String = ""
    @State private var hasStoredEconomicToken: Bool = false
    @State private var economicTokenError: String?
    @State private var supabaseEmail: String = ""
    @State private var supabasePassword: String = ""
    @State private var supabaseSignInError: String?
    @State private var isSigningInToSupabase = false

    var body: some View {
        NavigationStack {
            List {
                if servers.isEmpty {
                    ContentUnavailableView(
                        "No servers configured",
                        systemImage: "server.rack",
                        description: Text("Add one or more Amplex servers to connect and fetch customer controller counts.")
                    )
                }

                Section("Data") {
                    NavigationLink {
                        DataCleanupView()
                    } label: {
                        Label("Data cleanup", systemImage: "trash")
                    }
                }

                Section("Supabase sync") {
                    let syncStatus = SupabaseSyncStatus.shared

                    if let email = syncStatus.signedInEmail {
                        Label("Signed in as \(email)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Sign Out") {
                            signOutOfSupabase()
                        }
                    } else {
                        Text("Sign in with a Supabase user to share servers, partners and history between devices. Without it, a protected database can neither be read nor written.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("E-mail", text: $supabaseEmail)
                            .textContentType(.username)
                        SecureField("Password", text: $supabasePassword)
                            .textContentType(.password)
                        Button(isSigningInToSupabase ? "Signing In…" : "Sign In") {
                            signInToSupabase()
                        }
                        .disabled(
                            isSigningInToSupabase
                                || supabaseEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || supabasePassword.isEmpty
                        )
                    }

                    if let supabaseSignInError {
                        Text(supabaseSignInError)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }

                    if let syncError = syncStatus.lastError {
                        Label(syncError, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    } else if let lastSuccess = syncStatus.lastSuccessAt {
                        Text("Last synced \(lastSuccess, format: Date.FormatStyle(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("e-conomic") {
                    Text("To enable billing integration, install the GridLight app in your e-conomic agreement and paste the Grant Token below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Link("Open e-conomic app installation page",
                         destination: URL(string: "https://secure.e-conomic.com/secure/api1/requestaccess.aspx?appPublicToken=s7v0Z3p6181GGLaWRLD3eDTto5Cp6kpoIp0H0U64FTk")!)

                    SecureField("AgreementGrantToken", text: $economicGrantToken)

                    Button("Save Token") {
                        saveEconomicGrantToken()
                    }
                    .disabled(economicGrantToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if hasStoredEconomicToken {
                        Label("Token is stored in Keychain", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                    }

                    if let economicTokenError {
                        Text(economicTokenError)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }

                ForEach(servers) { server in
                    HStack(spacing: 12) {
                        Toggle(isOn: Binding(
                            get: { server.isEnabled },
                            set: { newValue in
                                server.isEnabled = newValue
                                server.updatedAt = Date()
                                Task {
                                    await SupabaseSyncService.shared.syncServers([server])
                                }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).font(.headline)
                                Text(server.servicesRootURLString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)

                        Spacer(minLength: 8)

                        Button {
                            editingServer = server
                            isPresentingEditor = true
                        } label: {
                            Label("Edit", systemImage: "pencil")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help("Edit server")
                    }
                    .contextMenu {
                        Button("Edit") {
                            editingServer = server
                            isPresentingEditor = true
                        }
                        Button(role: .destructive) {
                            deleteServers([server])
                        } label: {
                            Text("Delete")
                        }
                    }
                }
                .onDelete { indexSet in
                    let toDelete = indexSet.map { servers[$0] }
                    deleteServers(toDelete)
                }
            }
            .navigationTitle("Setup")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editingServer = nil
                        isPresentingEditor = true
                    } label: {
                        Label("Add Server", systemImage: "plus")
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $isPresentingEditor) {
                ServerEditorView(server: editingServer)
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onAppear {
            hasStoredEconomicToken = (try? Keychain.readEconomicGrantToken()) != nil
        }
        .task {
            SupabaseSyncStatus.shared.signedInEmail = await SupabaseAuth.shared.currentEmail()
        }
    }

    private func signInToSupabase() {
        supabaseSignInError = nil
        isSigningInToSupabase = true
        let email = supabaseEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = supabasePassword
        Task {
            defer { isSigningInToSupabase = false }
            do {
                try await SupabaseAuth.shared.signIn(email: email, password: password)
                supabasePassword = ""
                SupabaseSyncStatus.shared.signedInEmail = await SupabaseAuth.shared.currentEmail()
                await SupabaseSyncService.shared.reconcileAll(modelContext: modelContext)
            } catch {
                supabaseSignInError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    private func signOutOfSupabase() {
        Task {
            await SupabaseAuth.shared.signOut()
            SupabaseSyncStatus.shared.signedInEmail = nil
        }
    }

    private func saveEconomicGrantToken() {
        economicTokenError = nil
        do {
            try Keychain.upsertEconomicGrantToken(economicGrantToken.trimmingCharacters(in: .whitespacesAndNewlines))
            hasStoredEconomicToken = true
            economicGrantToken = ""
        } catch {
            economicTokenError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    private func deleteServers(_ servers: [GLServerConfig]) {
        for server in servers {
            try? Keychain.deleteAPIKey(serverId: server.id)
            modelContext.insert(DeletedRecord(id: server.id, tableName: SupabaseTable.servers))
            modelContext.delete(server)
        }
        Task {
            await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
        }
    }
}

private struct ServerEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let server: GLServerConfig?

    @State private var name: String = ""
    @State private var urlInput: String = ""
    @State private var username: String = ""
    @State private var apiKey: String = ""

    @State private var errorMessage: String?
    @State private var testMessage: String?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Server") {
                    TextField("Name", text: $name)
                    TextField("Server URL", text: $urlInput)
                        .textContentType(.URL)
                    TextField("Username", text: $username)
                        .textContentType(.username)

                    if let normalized = ServerURLNormalizer.normalizeToServicesRoot(urlInput),
                       let url = URL(string: normalized),
                       let host = url.host
                    {
                        LabeledContent("Normalized") {
                            Text(normalized)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        LabeledContent("Host") {
                            Text(host)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("API Key") {
                    SecureField(server == nil ? "API Key" : "API Key (leave blank to keep current)", text: $apiKey)
                    Text("The API key is sent as header \(Text("X-Amplex-apikey").monospaced()).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Test") {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        if isTesting {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Testing…")
                            }
                        } else {
                            Text("Test Connection")
                        }
                    }
                    .disabled(isTesting)

                    if let testMessage {
                        Text(testMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "Edit Server")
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
                if let server {
                    name = server.name
                    urlInput = server.servicesRootURLString
                    username = server.username
                }
            }
        }
        .frame(minWidth: 560, minHeight: 360)
    }

    private func testConnection() async {
        errorMessage = nil
        testMessage = nil
        isTesting = true
        defer { isTesting = false }

        guard let normalized = ServerURLNormalizer.normalizeToServicesRoot(urlInput),
              let servicesRoot = URL(string: normalized)
        else {
            testMessage = "Invalid URL."
            return
        }

        let keyToUse = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyToUse.isEmpty {
            testMessage = "Enter an API key to test."
            return
        }

        do {
            let client = AmplexAPIClient(servicesRoot: servicesRoot, apiKey: keyToUse)
            let ready = try await client.systemReady()
            testMessage = ready ? "OK: system ready." : "Connected, but system reports not ready."
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            testMessage = "Failed: \(msg)"
        }
    }

    private func save() {
        errorMessage = nil
        testMessage = nil

        guard let normalized = ServerURLNormalizer.normalizeToServicesRoot(urlInput) else {
            errorMessage = "Please enter a valid URL (e.g. https://example.com or https://example.com/services)."
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)

        if let server {
            server.name = trimmedName
            server.servicesRootURLString = normalized
            server.username = trimmedUser
            server.updatedAt = Date()
            if apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                do { try Keychain.upsertAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), serverId: server.id) } catch {
                    errorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                    return
                }
            }
        } else {
            let newServer = GLServerConfig(
                name: trimmedName,
                servicesRootURLString: normalized,
                username: trimmedUser,
                isEnabled: true
            )
            modelContext.insert(newServer)
            do { try Keychain.upsertAPIKey(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), serverId: newServer.id) } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                modelContext.delete(newServer)
                return
            }
        }

        Task {
            await SupabaseSyncService.shared.syncAll(modelContext: modelContext)
        }
        dismiss()
    }
}

