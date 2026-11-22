#if os(macOS)
import XCTest
import WebKit
import AppKit
import Network
@testable import StillCore

@MainActor final class BrowserEnforcementTests: XCTestCase {
    final class Navigation: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { done?.resume(); done = nil }
    }
    final class Origin: @unchecked Sendable {
        let listener: NWListener
        let lock = NSLock()
        var requests = 0
        var port: UInt16 { listener.port!.rawValue }
        init() throws { let parameters = NWParameters.tcp; parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any); listener = try NWListener(using: parameters) }
        func start() async {
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .global())
                connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                    guard let self, let data else { return }
                    self.lock.lock(); self.requests += 1; self.lock.unlock()
                    let request = String(decoding: data, as: UTF8.self)
                    let response: String
                    if request.contains("GET /redirect ") { response = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(self.port)/denied\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
                    else { response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\nSAFE" }
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
            await withCheckedContinuation { ready in
                listener.stateUpdateHandler = { state in if case .ready = state { ready.resume() } }
                listener.start(queue: .global())
            }
        }
        func count() -> Int { lock.lock(); defer { lock.unlock() }; return requests }
    }
    func pack() -> ListPack { ListPack(revision: String(repeating: "a", count: 40), publishedAt: Date(), downloadedAt: Date(), lists: ["adult": ["127.0.0.1"], "malware": [], "gambling": []], hashes: [:]) }
    func render(_ html: String, pack: ListPack, policy: Policy, media: Bool = false) async throws {
        _ = NSApplication.shared
        let configuration = WKWebViewConfiguration(); configuration.websiteDataStore = .nonPersistent()
        let batches = try BrowserRules.batches(pack: pack, policy: policy, batchSize: 1, hideMedia: media)
        for (i, json) in batches.enumerated() {
            let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "still-test-\(UUID())-\(i)", encodedContentRuleList: json)
            configuration.userContentController.add(try XCTUnwrap(list))
        }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400), configuration: configuration)
        let delegate = Navigation(); web.navigationDelegate = delegate
        await withCheckedContinuation { done in delegate.done = done; web.loadHTMLString(html, baseURL: URL(string: "http://localhost/")) }
        web.stopLoading()
    }
    func testCategoryStopsImageRequestBeforeOriginAndExceptionRestoresIt() async throws {
        let origin = try Origin(); await origin.start(); defer { origin.listener.cancel() }
        let html = "<html><body>SAFE<img src='http://127.0.0.1:\(origin.port)/image'></body></html>"
        try await render(html, pack: pack(), policy: Policy())
        XCTAssertEqual(origin.count(), 0, "Blocked content must never reach origin; there can be no image flash")
        var allowed = Policy(); allowed.exceptions = [try ExceptionRule(host: "127.0.0.1", action: .allow)]
        try await render(html, pack: pack(), policy: allowed)
        XCTAssertEqual(origin.count(), 1)
        allowed.exceptions.append(try ExceptionRule(host: "127.0.0.1", action: .block))
        try await render(html, pack: pack(), policy: allowed)
        XCTAssertEqual(origin.count(), 1, "Explicit block wins over allow")
    }
    func testBlanketMediaPreventionAndRedirect() async throws {
        let origin = try Origin(); await origin.start(); defer { origin.listener.cancel() }
        var p = Policy(); p.blockedCategories = []
        try await render("<img src='http://127.0.0.1:\(origin.port)/media'>", pack: pack(), policy: p, media: true)
        XCTAssertEqual(origin.count(), 0)
        let html = "<iframe src='http://localhost:\(origin.port)/redirect'></iframe>"
        try await render(html, pack: pack(), policy: Policy())
        XCTAssertEqual(origin.count(), 1, "Only allowed redirect response arrives; denied destination never receives a request")
    }
    func testFullLicensedCorpusCompilesInActualWebKit() async throws {
        let started = ContinuousClock.now
        let batches = try BrowserRules.batches(pack: ListStore.bundled(), policy: Policy())
        for (i, json) in batches.enumerated() {
            let id = "still-full-test-\(i)"
            let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
            XCTAssertNotNil(list)
        }
        print("Full licensed WebKit category rules: \(batches.count) batches compiled in \(started.duration(to: .now))")
    }
}
#endif
