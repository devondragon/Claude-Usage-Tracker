import XCTest
@testable import Claude_Usage

/// API responses must not reach the disk: they are large, frequent, and stored with the
/// session cookie of their request. Uses its own cache directory, because the shared
/// cache of the test host is the installed app's.
@MainActor
final class ResponseCacheTests: XCTestCase {

    private var original: URLCache!
    private var directory: URL!

    override func setUp() {
        super.setUp()
        original = URLCache.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ResponseCacheTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        URLCache.shared = original
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    private func response(for request: URLRequest) throws -> CachedURLResponse {
        let http = try XCTUnwrap(HTTPURLResponse(
            url: XCTUnwrap(request.url), statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Cache-Control": "max-age=3600"]
        ))
        return CachedURLResponse(response: http, data: Data(repeating: 1, count: 1_000))
    }

    func testDisablePurgesTheOldCacheAndStoresNothingAfterwards() async throws {
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://example.invalid/usage_cost")))
        let old = URLCache(memoryCapacity: 1_000_000, diskCapacity: 10_000_000, directory: directory)
        old.storeCachedResponse(try response(for: request), for: request)
        let stored = try await waitUntil { old.cachedResponse(for: request) != nil }
        XCTAssertTrue(stored, "the test needs a response to purge")

        ResponseCache.disable(purging: old)

        let purged = try await waitUntil { old.cachedResponse(for: request) == nil }
        XCTAssertTrue(purged)
        XCTAssertEqual(URLCache.shared.diskCapacity, 0)
        XCTAssertEqual(URLCache.shared.memoryCapacity, 0)

        URLCache.shared.storeCachedResponse(try response(for: request), for: request)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(URLCache.shared.cachedResponse(for: request))
    }
}
