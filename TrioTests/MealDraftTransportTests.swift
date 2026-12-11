import Foundation
import Testing
@testable import Trio

private final class DraftHTTPFixture: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return }
        let host = "https://dashboard.example.ts.net"
        let id = "1ace7a2a-a555-4055-866d-129752caaf57"
        var status = 200
        var json = ""
        switch (request.httpMethod, url.path) {
        case ("GET", "/trpc/plaudMealDrafts"):
            json = #"{"result":{"data":[{"id":"1ace7a2a-a555-4055-866d-129752caaf57","name":"Test meal"}]}}"#
        case ("POST", "/trpc/resolvePlaudMealDraft"):
            #expect(request.value(forHTTPHeaderField: "Origin") == host)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            var body = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 256)
                while true {
                    let n = stream.read(&bytes, maxLength: bytes.count)
                    guard n > 0 else { break }
                    body.append(contentsOf: bytes.prefix(n))
                }
            }
            let fields = try? JSONDecoder().decode([String: String].self, from: body)
            if fields == ["id": id, "outcome": "saved"] {
                json = #"{"result":{"data":{"id":"1ace7a2a-a555-4055-866d-129752caaf57","outcome":"saved"}}}"#
            } else {
                #expect(fields == ["id": id, "outcome": "dismissed"])
                status = 409
            }
        default:
            Issue.record("Unexpected request")
            status = 404
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Tailscale-User-Login") == nil)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct MealDraftTransportTests {
    @Test func pendingAndResolveUseOwnerProxyContract() async throws {
        let origin = try #require(MealDraftOrigin("https://dashboard.example.ts.net"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DraftHTTPFixture.self]
        let client = MealDraftClient(origin: origin, configuration: config)
        let records = try await client.pending()
        let record = try #require(records.first)
        try await client.resolve(record.id, as: .saved)
        await #expect(throws: MealDraftError.self) { try await client.resolve(record.id, as: .dismissed) }
    }
}
