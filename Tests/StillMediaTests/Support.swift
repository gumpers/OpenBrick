import Foundation
@testable import StillMedia

/// A clock tests can move by hand.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Double

    init(_ start: Double = 1000) { t = start }

    var now: Double {
        lock.lock(); defer { lock.unlock() }
        return t
    }

    func advance(_ seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        t += seconds
    }

    var mediaClock: MediaClock { MediaClock { [self] in now } }
}

/// Scripted classifier that records what it was asked.
final class FakeClassifier: MediaClassifier, @unchecked Sendable {
    let identity: String
    private let lock = NSLock()
    private var answer: @Sendable (ClassificationRequest) -> ClassifierVerdict?
    private var _requests: [ClassificationRequest] = []

    init(identity: String = "fake", _ answer: @escaping @Sendable (ClassificationRequest) -> ClassifierVerdict?) {
        self.identity = identity
        self.answer = answer
    }

    /// Always the same answer.
    convenience init(identity: String = "fake", always verdict: ClassifierVerdict?) {
        self.init(identity: identity) { _ in verdict }
    }

    func setAnswer(_ answer: @escaping @Sendable (ClassificationRequest) -> ClassifierVerdict?) {
        lock.lock(); defer { lock.unlock() }
        self.answer = answer
    }

    var requests: [ClassificationRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    var calls: Int { requests.count }

    func classify(_ request: ClassificationRequest) async -> ClassifierVerdict? {
        record(request)(request)
    }

    private func record(_ request: ClassificationRequest) -> @Sendable (ClassificationRequest) -> ClassifierVerdict? {
        lock.lock(); defer { lock.unlock() }
        _requests.append(request)
        return answer
    }
}

let positive = ClassifierVerdict.scored(score: 0.9, explicit: true)
let negative = ClassifierVerdict.scored(score: 0.1, explicit: false)

func box(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
    let size = UInt32(8 + payload.count)
    return [UInt8(size >> 24), UInt8((size >> 16) & 0xff), UInt8((size >> 8) & 0xff), UInt8(size & 0xff)]
        + Array(type.utf8) + payload
}

func bigEndian32(_ v: UInt32) -> [UInt8] {
    [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
}

func policy(
    threshold: Double = 0.5, failMode: FailMode = .closed, undecodable: UndecodableMode = .pass,
    platforms: Set<String> = ["x", "instagram"], enabled: Bool = true
) -> FilterPolicy {
    try! FilterPolicy(threshold: threshold, failMode: failMode, undecodable: undecodable,
                      platforms: platforms, enabled: enabled)
}

func image(_ path: String, host: String = XHost.images, contentType: String = "image/jpeg",
           body: String = "not a body") -> MediaResponse {
    MediaResponse(host: host, path: path, contentType: contentType, body: Data(body.utf8))
}

func video(_ path: String, _ body: [UInt8], host: String = XHost.video, contentType: String = "video/mp4",
           status: Int = 200, contentRange: String = "") -> MediaResponse {
    MediaResponse(host: host, path: path, statusCode: status, contentType: contentType,
                  contentRange: contentRange, body: Data(body))
}

func video(_ path: String, _ body: String) -> MediaResponse {
    video(path, Array(body.utf8))
}
