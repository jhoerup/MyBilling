import Foundation
import PDFKit
import SwiftUI

// MARK: – Error

enum EconomicAPIError: Error, LocalizedError {
    case missingGrantToken
    case invalidResponse
    case httpError(Int, String?)

    var errorDescription: String? {
        switch self {
        case .missingGrantToken:
            return "e-conomic AgreementGrantToken is not configured. Add it in Setup."
        case .invalidResponse:
            return "Invalid response from e-conomic API."
        case .httpError(let code, let body):
            if let body, !body.isEmpty { return "e-conomic HTTP \(code): \(body)" }
            return "e-conomic HTTP \(code)."
        }
    }
}

// MARK: – Response Models

struct EconomicCustomer: Decodable, Identifiable, Sendable {
    let customerNumber: Int
    let name: String
    let currency: String?
    let balance: Double?

    var id: Int { customerNumber }
}

struct EconomicInvoice: Decodable, Identifiable, Sendable {
    let bookedInvoiceNumber: Int
    let date: String
    let currency: String?
    let grossAmount: Double?
    let netAmount: Double?

    var id: Int { bookedInvoiceNumber }

    var parsedDate: Date? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.date(from: date)
    }
}

// MARK: – Paginated Envelope

private struct EconomicPagedResponse<T: Decodable>: Decodable {
    let collection: [T]
    let pagination: Pagination

    struct Pagination: Decodable {
        let maxPageSizeAllowed: Int?
        let skipPages: Int?
        let pageSize: Int?
        let results: Int?
        let resultsWithoutFilter: Int?
        let firstPage: String?
        let nextPage: String?
        let lastPage: String?
    }
}

// MARK: – API Client

struct EconomicAPIClient: Sendable {
    private static let baseURL = URL(string: "https://restapi.e-conomic.com")!
    private static let appSecretToken = Secrets.economicAppSecretToken

    let grantToken: String

    init(grantToken: String) {
        self.grantToken = grantToken
    }

    /// Convenience: create a client from the stored Keychain token.
    static func fromKeychain() throws -> EconomicAPIClient {
        guard let token = try Keychain.readEconomicGrantToken(), !token.isEmpty else {
            throw EconomicAPIError.missingGrantToken
        }
        return EconomicAPIClient(grantToken: token)
    }

    // MARK: Public

    func fetchAllCustomers() async throws -> [EconomicCustomer] {
        var all: [EconomicCustomer] = []
        var nextURL: URL? = {
            var comps = URLComponents(url: Self.baseURL.appendingPathComponent("customers"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "pagesize", value: "1000")]
            return comps.url
        }()

        while let url = nextURL {
            let page: EconomicPagedResponse<EconomicCustomer> = try await fetchPage(url: url)
            all.append(contentsOf: page.collection)
            nextURL = page.pagination.nextPage.flatMap { URL(string: $0) }
        }
        return all
    }

    func fetchBookedInvoices(customerNumber: Int) async throws -> [EconomicInvoice] {
        var all: [EconomicInvoice] = []
        let filter = "customer.customerNumber$eq:\(customerNumber)"
        var nextURL: URL? = {
            var comps = URLComponents(url: Self.baseURL.appendingPathComponent("invoices/booked"), resolvingAgainstBaseURL: false)!
            comps.queryItems = [
                URLQueryItem(name: "filter", value: filter),
                URLQueryItem(name: "pagesize", value: "1000"),
                URLQueryItem(name: "sort", value: "-date")
            ]
            return comps.url
        }()

        while let url = nextURL {
            let page: EconomicPagedResponse<EconomicInvoice> = try await fetchPage(url: url)
            all.append(contentsOf: page.collection)
            nextURL = page.pagination.nextPage.flatMap { URL(string: $0) }
        }
        return all
    }

    func fetchInvoicePDF(invoiceNumber: Int) async throws -> Data {
        let url = Self.baseURL
            .appendingPathComponent("invoices/booked")
            .appendingPathComponent("\(invoiceNumber)")
            .appendingPathComponent("pdf")
        let (data, _) = try await perform(url: url, accept: "application/pdf")
        return data
    }

    // MARK: Private

    private func fetchPage<T: Decodable>(url: URL) async throws -> EconomicPagedResponse<T> {
        let (data, _) = try await perform(url: url)
        return try JSONDecoder().decode(EconomicPagedResponse<T>.self, from: data)
    }

    private func perform(url: URL, accept: String = "application/json") async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.appSecretToken, forHTTPHeaderField: "X-AppSecretToken")
        req.setValue(grantToken, forHTTPHeaderField: "X-AgreementGrantToken")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw EconomicAPIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8)
            throw EconomicAPIError.httpError(http.statusCode, body)
        }
        return (data, http)
    }
}

// MARK: – PDF View

struct PDFViewRepresentable: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.dataRepresentation() != data {
            nsView.document = PDFDocument(data: data)
        }
    }
}
