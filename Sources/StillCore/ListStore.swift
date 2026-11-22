import Foundation
import CryptoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ListPack: Codable, Sendable {
    public var revision: String
    public var publishedAt: Date
    public var downloadedAt: Date
    public var lists: [String: [String]]
    public var hashes: [String: String]
    public var index: DomainIndex { DomainIndex(entries: Dictionary(uniqueKeysWithValues: lists.compactMap { key, value in Category(rawValue: key).map { ($0, Set(value)) } })) }
}
public enum ListError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? { switch self { case .invalid(let message): return message } }
}
public enum ListStore {
    public static let repository = "ShadowWhisperer/BlockLists"
    public static let pinnedRevision = "d83f7df1f24b8641b04574de348e066298893473"
    public static let pinnedHashes: [Category: String] = [
        .adult: "c14ecbe5214352f826520b6eecb2ce08d3803bb972c7517d7e2a06445363bdba",
        .gambling: "22c467b6c31ced8f31f6687367f00fb3096ed60d2a0fd98d6441dd451be8ba65",
        .malware: "c81f56d601ffe569f8fe31e340936989bcf3dc0568ac04628f3ac5415f06cf65"
    ]
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    public static func parse(_ data: Data, minimum: Int = 1) throws -> [String] {
        guard data.count <= 16_000_000, let text = String(data: data, encoding: .utf8) else { throw ListError.invalid("List is too large or has invalid encoding") }
        var hosts = Set<String>()
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard !line.contains("/"), !line.contains(":"), let host = try? Domain.normalize(line), host.contains("."),
                  host != "localhost", host != "0.0.0.0", host != "127.0.0.1", !host.hasSuffix(".local") else {
                throw ListError.invalid("List contains a malformed entry; previous pack retained")
            }
            hosts.insert(host)
        }
        guard hosts.count >= minimum else { throw ListError.invalid("List unexpectedly small; previous pack retained") }
        return hosts.sorted()
    }
    public static func bundled() throws -> ListPack {
        #if SWIFT_PACKAGE
        let resourceBundle = Bundle.module
        #else
        let resourceBundle = Bundle.main
        #endif
        var lists: [String: [String]] = [:], hashes: [String: String] = [:]
        for category in Category.allCases {
            guard let url = resourceBundle.url(forResource: category.rawValue, withExtension: "txt", subdirectory: "CategoryData") else { throw ListError.invalid("Bundled category data missing") }
            let data = try Data(contentsOf: url)
            guard digest(data) == pinnedHashes[category] else { throw ListError.invalid("Bundled category integrity check failed") }
            lists[category.rawValue] = try parse(data, minimum: 1000); hashes[category.rawValue] = digest(data)
        }
        return ListPack(revision: pinnedRevision, publishedAt: ISO8601DateFormatter().date(from: "2026-10-23T01:49:43Z")!, downloadedAt: Date(), lists: lists, hashes: hashes)
    }
    public static func save(_ pack: ListPack, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = try JSONEncoder().encode(pack)
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(CacheEnvelope(payload: payload, sha256: digest(payload))).write(to: url, options: options)
    }
    public static func load(from url: URL) throws -> ListPack {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 35_000_000 else { throw ListError.invalid("Stored pack too large") }
        let data = try Data(contentsOf: url)
        guard data.count <= 35_000_000 else { throw ListError.invalid("Stored pack too large") }
        let envelope = try JSONDecoder().decode(CacheEnvelope.self, from: data)
        guard digest(envelope.payload) == envelope.sha256 else { throw ListError.invalid("Stored pack integrity failure") }
        let pack = try JSONDecoder().decode(ListPack.self, from: envelope.payload)
        guard Category.allCases.allSatisfy({ pack.lists[$0.rawValue]?.isEmpty == false }), pack.revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil else { throw ListError.invalid("Stored pack invalid") }
        // The saved pack is one atomic document. Raw upstream hashes remain provenance, not a signature.
        return pack
    }
    private struct CacheEnvelope: Codable { let payload: Data; let sha256: String }
    public static func validateReplacement(_ candidate: ListPack, current: ListPack) throws {
        guard candidate.publishedAt >= current.publishedAt else { throw ListError.invalid("Rollback rejected") }
        for category in Category.allCases {
            let old = current.lists[category.rawValue]?.count ?? 0, new = candidate.lists[category.rawValue]?.count ?? 0
            guard new >= max(1000, old / 2), new <= max(5000, old * 3) else { throw ListError.invalid("Unexpected category size change; previous pack retained") }
        }
    }
}

/// An HTTPS-only, immutable-commit updater. Trust is GitHub + the named upstream maintainer;
/// this is NOT a signed Still distribution service. No browsing destinations leave the app.
public struct ListUpdater {
    public typealias Fetch = (URL) async throws -> Data
    public let fetch: Fetch
    public init(fetch: @escaping Fetch = ListUpdater.download) { self.fetch = fetch }
    public static func download(_ url: URL) async throws -> Data {
        guard url.scheme == "https", ["api.github.com", "raw.githubusercontent.com"].contains(url.host) else { throw ListError.invalid("Untrusted update origin") }
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 20; config.timeoutIntervalForResource = 60
        config.httpCookieStorage = nil; config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url); request.setValue("Still-LocalFilter/1.0", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.host == url.host,
              response.expectedContentLength <= 16_000_000 else { throw ListError.invalid("Update could not be verified; previous pack retained") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 16_000_000 else { throw ListError.invalid("Update exceeds download limit") }
            data.append(byte)
        }
        return data
    }
    public func refresh(current: ListPack) async throws -> ListPack {
        struct Commit: Decodable { struct Info: Decodable { struct Person: Decodable { let date: String }; let committer: Person }; let sha: String; let commit: Info }
        let metadataURL = URL(string: "https://api.github.com/repos/\(ListStore.repository)/commits?path=Lists&per_page=1")!
        let metadata = try await fetch(metadataURL)
        guard metadata.count < 100_000, let commit = try JSONDecoder().decode([Commit].self, from: metadata).first,
              commit.sha.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              let date = ISO8601DateFormatter().date(from: commit.commit.committer.date), date <= Date().addingTimeInterval(3600) else { throw ListError.invalid("Invalid update metadata") }
        if commit.sha == current.revision { return current }
        let base = "https://raw.githubusercontent.com/\(ListStore.repository)/\(commit.sha)/"
        let licence = try await fetch(URL(string: base + "LICENSE")!)
        guard ListStore.digest(licence) == "6b0382b16279f26ff69014300541967a356a666eb0b91b422f6862f6b7dad17e" else { throw ListError.invalid("Upstream licence changed; review required") }
        var lists: [String: [String]] = [:], hashes: [String: String] = [:]
        for category in Category.allCases {
            let name = category.rawValue.prefix(1).uppercased() + category.rawValue.dropFirst()
            let data = try await fetch(URL(string: base + "Lists/" + name)!)
            lists[category.rawValue] = try ListStore.parse(data, minimum: 1000); hashes[category.rawValue] = ListStore.digest(data)
        }
        let pack = ListPack(revision: commit.sha, publishedAt: date, downloadedAt: Date(), lists: lists, hashes: hashes)
        try ListStore.validateReplacement(pack, current: current)
        return pack
    }
}
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
