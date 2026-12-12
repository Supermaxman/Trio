import Foundation

protocol MealDraftRemote {
    func pending() async throws -> [DashboardMealDraft]
    func resolve(_ id: UUID, as outcome: MealDraftOutcome) async throws
}

struct MealDraftRoute: Identifiable {
    enum Destination: Equatable {
        case inbox, review(UUID), invalidLink
    }

    // A second tap, even on the same draft, must start a new lookup.
    let id = UUID()
    let origin: MealDraftOrigin?
    let destination: Destination

    init(inbox origin: MealDraftOrigin) {
        self.origin = origin
        destination = .inbox
    }

    init(url: URL, configured: String) {
        origin = MealDraftOrigin(configured)
        // Compare the whole URL so even encoded separators, credentials and empty queries are rejected.
        guard let draftID = UUID(uuidString: url.lastPathComponent),
              url.absoluteString == "trio://meal-draft/\(draftID.uuidString.lowercased())"
        else {
            destination = .invalidLink
            return
        }
        destination = .review(draftID)
    }
}

struct MealDraftOrigin: Equatable {
    static let setting = "mealDraftDashboardOrigin"
    let url: URL

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var value = URLComponents(string: text), value.scheme?.lowercased() == "https",
              let host = value.host?.lowercased(), host.hasSuffix(".ts.net"),
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.){2,}ts\.net$"#, options: .regularExpression) != nil,
              value.user == nil, value.password == nil, value.port == nil || value.port == 443,
              value.query == nil, value.fragment == nil, value.path.isEmpty || value.path == "/"
        else { return nil }
        value.scheme = "https"
        value.host = host
        value.port = nil
        value.path = ""
        guard let url = value.url else { return nil }
        self.url = url
    }
}

/// Serve authenticates the phone. No credentials, cookies, disk cache or redirects.
final class MealDraftClient: NSObject, MealDraftRemote, URLSessionTaskDelegate {
    private struct Reply<T: Decodable>: Decodable {
        struct Result: Decodable { let data: T }
        let result: Result
    }

    private struct Decision: Codable, Equatable {
        let id: UUID
        let outcome: MealDraftOutcome
    }

    private let origin: MealDraftOrigin
    private let configuration: URLSessionConfiguration

    init(origin: MealDraftOrigin, configuration: URLSessionConfiguration = .ephemeral) {
        self.origin = origin
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        self.configuration = configuration
    }

    func pending() async throws -> [DashboardMealDraft] {
        let data = try await request("plaudMealDrafts")
        return try JSONDecoder().decode(Reply<[DashboardMealDraft]>.self, from: data).result.data
    }

    func resolve(_ id: UUID, as outcome: MealDraftOutcome) async throws {
        let decision = Decision(id: id, outcome: outcome)
        let body = ["id": id.uuidString.lowercased(), "outcome": outcome.rawValue]
        let data = try await request("resolvePlaudMealDraft", body: JSONEncoder().encode(body))
        guard try JSONDecoder().decode(Reply<Decision>.self, from: data).result.data == decision else {
            throw MealDraftError.response
        }
    }

    private func request(_ procedure: String, body: Data? = nil) async throws -> Data {
        let target = origin.url.appendingPathComponent("trpc").appendingPathComponent(procedure)
        var request = URLRequest(url: target)
        request.timeoutInterval = 15
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(origin.url.absoluteString, forHTTPHeaderField: "Origin")
        }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == target else { throw MealDraftError.response }
        switch http.statusCode {
        case 200: return data
        case 401, 403: throw MealDraftError.denied
        case 409: throw MealDraftError.conflict
        default: throw MealDraftError.response
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
