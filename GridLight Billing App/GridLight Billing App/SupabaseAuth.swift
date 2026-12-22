import Foundation

/// A signed-in Supabase user session. Stored in the Keychain.
nonisolated struct SupabaseSession: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var email: String?
}

nonisolated enum SupabaseAuthError: Error, LocalizedError {
    case notConfigured
    /// The server refused the credentials or the refresh token.
    case rejected(String)
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Supabase is not configured."
        case .rejected(let message):
            return message
        case .unexpectedResponse:
            return "Unexpected answer from Supabase."
        }
    }
}

/// Signs in to Supabase with e-mail and password and keeps the access token fresh.
///
/// Once the tables are protected by row level security, the publishable key alone can
/// neither read nor write. Sync then needs the access token of a signed-in user.
actor SupabaseAuth {
    static let shared = SupabaseAuth()

    private static let keychainAccount = "supabase-session"

    private var session: SupabaseSession?
    private var hasLoadedSession = false
    private var refreshTask: Task<SupabaseSession?, Never>?

    /// The e-mail of the signed-in user, if any.
    func currentEmail() -> String? {
        loadSessionIfNeeded()
        guard let session else { return nil }
        return session.email ?? "signed in"
    }

    func signIn(email: String, password: String) async throws {
        let newSession = try await requestToken(
            grantType: "password",
            body: ["email": email, "password": password],
            fallbackEmail: email
        )
        try store(newSession)
    }

    func signOut() {
        session = nil
        hasLoadedSession = true
        try? Keychain.deleteValue(account: Self.keychainAccount)
    }

    /// An access token that is valid for at least another minute, refreshed when needed.
    /// Returns `nil` when nobody is signed in or the session could not be renewed.
    func validAccessToken() async -> String? {
        loadSessionIfNeeded()
        guard let current = session else { return nil }
        if current.expiresAt.timeIntervalSinceNow > 60 {
            return current.accessToken
        }

        // Refresh tokens are single-use, so concurrent callers must share one refresh.
        if let refreshTask {
            return await refreshTask.value?.accessToken
        }
        let task = Task { await self.refresh(current) }
        refreshTask = task
        let refreshed = await task.value
        refreshTask = nil
        return refreshed?.accessToken
    }

    private func refresh(_ current: SupabaseSession) async -> SupabaseSession? {
        do {
            let renewed = try await requestToken(
                grantType: "refresh_token",
                body: ["refresh_token": current.refreshToken],
                fallbackEmail: current.email
            )
            try? store(renewed)
            return renewed
        } catch SupabaseAuthError.rejected {
            // The refresh token is no longer accepted: the user has to sign in again.
            signOut()
            return nil
        } catch {
            // Network trouble: keep the session and try again at the next sync.
            return nil
        }
    }

    private func loadSessionIfNeeded() {
        guard hasLoadedSession == false else { return }
        hasLoadedSession = true
        guard let stored = try? Keychain.readValue(account: Self.keychainAccount),
              let data = stored.data(using: .utf8) else { return }
        session = try? JSONDecoder().decode(SupabaseSession.self, from: data)
    }

    private func store(_ newSession: SupabaseSession) throws {
        session = newSession
        hasLoadedSession = true
        let data = try JSONEncoder().encode(newSession)
        try Keychain.upsertValue(String(decoding: data, as: UTF8.self), account: Self.keychainAccount)
    }

    private struct TokenResponse: Decodable {
        struct User: Decodable {
            let email: String?
        }

        let access_token: String
        let refresh_token: String
        let expires_in: Double?
        let expires_at: Double?
        let user: User?
    }

    private struct ErrorResponse: Decodable {
        let error_description: String?
        let msg: String?
        let message: String?
    }

    private func requestToken(grantType: String, body: [String: String], fallbackEmail: String?) async throws -> SupabaseSession {
        guard let baseURL = SupabaseConfig.projectURL else { throw SupabaseAuthError.notConfigured }
        var components = URLComponents(url: baseURL.appendingPathComponent("auth/v1/token"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "grant_type", value: grantType)]
        guard let url = components?.url else { throw SupabaseAuthError.notConfigured }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(SupabaseConfig.publishableKey, forHTTPHeaderField: "apikey")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SupabaseAuthError.unexpectedResponse }

        guard (200...299).contains(http.statusCode) else {
            let details = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            let message = details?.error_description ?? details?.msg ?? details?.message ?? "HTTP \(http.statusCode)"
            if (400...499).contains(http.statusCode) {
                throw SupabaseAuthError.rejected(message)
            }
            throw SupabaseAuthError.unexpectedResponse
        }

        guard let token = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw SupabaseAuthError.unexpectedResponse
        }
        let expiresAt: Date
        if let stamp = token.expires_at {
            expiresAt = Date(timeIntervalSince1970: stamp)
        } else {
            expiresAt = Date().addingTimeInterval(token.expires_in ?? 3600)
        }
        return SupabaseSession(
            accessToken: token.access_token,
            refreshToken: token.refresh_token,
            expiresAt: expiresAt,
            email: token.user?.email ?? fallbackEmail
        )
    }
}
