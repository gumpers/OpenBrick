import XCTest
@testable import StillCore

final class UpdateTests: XCTestCase {
    func pack(count: Int = 1000, date: Date = Date(timeIntervalSince1970: 1000), revision: String = String(repeating: "a", count: 40)) -> ListPack {
        ListPack(revision: revision, publishedAt: date, downloadedAt: Date(), lists: Dictionary(uniqueKeysWithValues: StillCore.Category.allCases.map { ($0.rawValue, (0..<count).map { "safe\($0).fixture.test" }) }), hashes: [:])
    }
    func testActualBundledPackIntegrityAndLicencePinnedCounts() throws {
        let p = try ListStore.bundled()
        XCTAssertGreaterThan(p.lists["adult"]!.count, 200_000); XCTAssertGreaterThan(p.lists["gambling"]!.count, 9000); XCTAssertGreaterThan(p.lists["malware"]!.count, 40_000)
        XCTAssertEqual(p.revision, ListStore.pinnedRevision)
    }
    func testParserRejectsHTMLTruncationAndMalformedInput() {
        for text in ["<html>error</html>", "127.0.0.1", "https://bad.fixture.test", "bad..fixture.test", "localhost", "0.0.0.0"] { XCTAssertThrowsError(try ListStore.parse(Data(text.utf8))) }
        XCTAssertThrowsError(try ListStore.parse(Data("one.fixture.test".utf8), minimum: 10))
    }
    func testParserDeduplicatesAndHandlesComments() throws { XCTAssertEqual(try ListStore.parse(Data("# fixture\none.fixture.test\none.fixture.test\n".utf8)), ["one.fixture.test"]) }
    func testRollbackAndMassShrinkAreRejected() {
        let current = pack(); XCTAssertThrowsError(try ListStore.validateReplacement(pack(date: Date(timeIntervalSince1970: 1)), current: current))
        XCTAssertThrowsError(try ListStore.validateReplacement(pack(count: 10), current: current))
        XCTAssertThrowsError(try ListStore.validateReplacement(pack(count: 6000), current: current))
    }
    func testAtomicPersistenceAndCorruptionDetection() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("pack.json")
        let original = pack(); try ListStore.save(original, to: url)
        XCTAssertEqual(try ListStore.load(from: url).revision, original.revision)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        json["sha256"] = "bad"; try JSONSerialization.data(withJSONObject: json).write(to: url, options: .atomic)
        XCTAssertThrowsError(try ListStore.load(from: url))
    }
    func testNetworkFailureLeavesOriginalUsable() async {
        let current = pack()
        do { _ = try await ListUpdater(fetch: { _ in throw URLError(.notConnectedToInternet) }).refresh(current: current); XCTFail("Should fail") } catch {}
        XCTAssertEqual(current.index.count, 3000); XCTAssertEqual(current.revision, String(repeating: "a", count: 40))
    }
    func testInvalidCommitMetadataAndFutureDateRejected() async {
        for metadata in ["[]", "[{\"sha\":\"../../evil\",\"commit\":{\"committer\":{\"date\":\"2026-01-01T00:00:00Z\"}}}]", "[{\"sha\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"commit\":{\"committer\":{\"date\":\"2999-01-01T00:00:00Z\"}}}]"] {
            do { _ = try await ListUpdater(fetch: { _ in Data(metadata.utf8) }).refresh(current: pack()); XCTFail("Should reject metadata") } catch {}
        }
    }
    func testChangedLicenceStopsUpdate() async {
        let metadata = Data("[{\"sha\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"commit\":{\"committer\":{\"date\":\"2026-01-01T00:00:00Z\"}}}]".utf8)
        do {
            _ = try await ListUpdater(fetch: { url in url.host == "api.github.com" ? metadata : Data("different licence".utf8) }).refresh(current: pack())
            XCTFail("Should reject changed licence")
        } catch { XCTAssertTrue(error.localizedDescription.contains("licence")) }
    }
    func testCurrentRevisionSkipsDownload() async throws {
        let metadata = Data("[{\"sha\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"commit\":{\"committer\":{\"date\":\"2026-01-01T00:00:00Z\"}}}]".utf8)
        let result = try await ListUpdater(fetch: { url in XCTAssertEqual(url.host, "api.github.com"); return metadata }).refresh(current: pack())
        XCTAssertEqual(result.revision, pack().revision)
    }
    func testCompleteValidatedReplacementAndInterruptedTransaction() async throws {
        let metadata = Data("[{\"sha\":\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\"commit\":{\"committer\":{\"date\":\"2026-01-01T00:00:00Z\"}}}]".utf8)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let licence = try Data(contentsOf: root.appendingPathComponent("LICENSES/ShadowWhisperer-Unlicense.txt"))
        let entries = Data((0..<1000).map { "safe\($0).fixture.test" }.joined(separator: "\n").utf8)
        let updater = ListUpdater(fetch: { url in
            if url.host == "api.github.com" { return metadata }
            XCTAssertTrue(url.path.contains(String(repeating: "b", count: 40)))
            return url.lastPathComponent == "LICENSE" ? licence : entries
        })
        let current = pack(), candidate = try await updater.refresh(current: current)
        XCTAssertEqual(candidate.revision, String(repeating: "b", count: 40)); XCTAssertEqual(candidate.index.count, 3000)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("pack.json")
        try ListStore.save(current, to: destination)
        let previousBytes = try Data(contentsOf: destination)
        do {
            _ = try await ListUpdater(fetch: { url in
                if url.host == "api.github.com" { return metadata }
                if url.lastPathComponent == "LICENSE" { return licence }
                if url.lastPathComponent == "Gambling" { throw URLError(.networkConnectionLost) }
                return entries
            }).refresh(current: current)
            XCTFail("Interrupted replacement should fail")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: destination), previousBytes, "Partial updates must never replace the current pack")
    }
    func testInsecureAndUntrustedUpdateOriginsRejected() async {
        for text in ["http://api.github.com/x", "https://untrusted.fixture.test/x"] {
            do { _ = try await ListUpdater.download(URL(string: text)!); XCTFail("Should reject before network") } catch {}
        }
    }
}

final class ProxyParsingTests: XCTestCase {
    func testHTTPSConnectExposesOnlyHost() throws {
        let request = try ProxyRequest(header: Data("CONNECT safe.fixture.test:443 HTTP/1.1\r\nHost: safe.fixture.test:443\r\n\r\n".utf8))
        XCTAssertTrue(request.tunnel); XCTAssertEqual(request.host, "safe.fixture.test"); XCTAssertEqual(request.port, 443); XCTAssertTrue(request.forwardedHeader.isEmpty)
    }
    func testHTTPRewritesAbsoluteURIAndRemovesProxyCredentials() throws {
        let request = try ProxyRequest(header: Data("GET http://safe.fixture.test/path?q=test HTTP/1.1\r\nHost: safe.fixture.test\r\nProxy-Authorization: fixture-only\r\nProxy-Connection: keep-alive\r\n\r\n".utf8))
        let text = String(decoding: request.forwardedHeader, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("GET /path?q=test HTTP/1.1")); XCTAssertFalse(text.contains("Proxy-Authorization")); XCTAssertFalse(text.contains("Proxy-Connection"))
    }
    func testHostMismatchUnsupportedPortAndHeaderBombRejected() {
        for text in ["GET http://safe.fixture.test/ HTTP/1.1\r\nHost: bad.fixture.test\r\n\r\n", "CONNECT safe.fixture.test:22 HTTP/1.1\r\n\r\n", "GET http://safe.fixture.test:22/ HTTP/1.1\r\nHost: safe.fixture.test\r\n\r\n", String(repeating: "x", count: 16_385)] { XCTAssertThrowsError(try ProxyRequest(header: Data(text.utf8))) }
    }
    func testHTTPBodiesAndOtherMethodsRejectedAndCloseForced() throws {
        for header in ["POST http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\n\r\n", "GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\nTransfer-Encoding: chunked\r\n\r\n", "GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\nContent-Length: 3\r\n\r\n"] { XCTAssertThrowsError(try ProxyRequest(header: Data(header.utf8))) }
        let request = try ProxyRequest(header: Data("GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\nConnection: keep-alive\r\n\r\n".utf8))
        let text = String(decoding: request.forwardedHeader, as: UTF8.self)
        XCTAssertTrue(text.contains("Connection: close")); XCTAssertFalse(text.contains("keep-alive"))
    }
    func testEncodedPathCannotInjectHeadersAndFoldedHeadersRejected() throws {
        let header = "GET http://safe.fixture.test/a%20b%0D%0AX-Fake%3Ayes?q=a%26b HTTP/1.1\r\nHost: safe.fixture.test\r\n\r\n"
        let request = try ProxyRequest(header: Data(header.utf8))
        let forwarded = String(decoding: request.forwardedHeader, as: UTF8.self)
        XCTAssertTrue(forwarded.hasPrefix("GET /a%20b%0D%0AX-Fake%3Ayes?q=a%26b HTTP/1.1"))
        XCTAssertFalse(forwarded.contains("\r\nX-Fake:"))
        for extra in [" Host: other.fixture.test", "Bad Name: value", "Bad: value\u{01}"] {
            XCTAssertThrowsError(try ProxyRequest(header: Data("GET http://safe.fixture.test/ HTTP/1.1\r\nHost: safe.fixture.test\r\n\(extra)\r\n\r\n".utf8)))
        }
    }
}
