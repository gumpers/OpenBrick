import Foundation
import XCTest
@testable import StillMedia

final class PolicyTests: XCTestCase {
    // test_policy.test_decide_uses_score_then_bool
    func testDecideUsesScoreThenBool() {
        let teen = policy(threshold: 0.35)
        XCTAssertTrue(teen.decide(score: 0.4, explicit: false))
        XCTAssertFalse(policy(threshold: 0.5).decide(score: 0.4, explicit: true))
        XCTAssertTrue(teen.decide(score: nil, explicit: true))
        XCTAssertFalse(teen.decide(score: nil, explicit: nil))
        XCTAssertTrue(policy(threshold: 0.5).decide(score: 0.5, explicit: false))
    }

    func testThresholdIsValidated() {
        XCTAssertThrowsError(try FilterPolicy(threshold: 1.5))
        XCTAssertThrowsError(try FilterPolicy(threshold: -0.1))
        XCTAssertThrowsError(try FilterPolicy(threshold: .nan))
        let defaults = try! FilterPolicy()
        XCTAssertEqual(defaults.threshold, 0.5)
        XCTAssertEqual(defaults.failMode, .closed)
        XCTAssertEqual(defaults.undecodable, .pass)
        XCTAssertEqual(defaults.platforms, ["x", "instagram"])
    }

    func testPlatformTable() {
        let table = PlatformTable.default
        XCTAssertEqual(table.platform(for: "pbs.twimg.com"), "x")
        XCTAssertEqual(table.platform(for: "VIDEO.twimg.com."), "x")
        XCTAssertNil(table.platform(for: "abs.twimg.com"))
        XCTAssertNil(table.platform(for: "api.x.com"))
        XCTAssertEqual(table.platform(for: "scontent-lhr8-1.cdninstagram.com"), "instagram")
        XCTAssertEqual(table.platform(for: "scontent.xx.fbcdn.net"), "instagram")
        XCTAssertEqual(table.platform(for: "fbcdn.net"), "instagram")
        XCTAssertNil(table.platform(for: "notfbcdn.net"))
        XCTAssertNil(table.platform(for: "instagram.com"))
    }

    func testHostPatternParsing() {
        XCTAssertEqual(HostPattern("*.fbcdn.net"), .zone("fbcdn.net"))
        XCTAssertEqual(HostPattern("scontent*.fbcdn.net"), .labelPrefix("scontent", zone: "fbcdn.net"))
        XCTAssertEqual(HostPattern("PBS.twimg.com."), .exact("pbs.twimg.com"))
        let shards = MediaPlatform(name: "ig", hosts: MediaPlatform.instagramShardHosts)
        XCTAssertTrue(shards.matches("scontent-lhr8-1.cdninstagram.com"))
        XCTAssertTrue(shards.matches("scontent.xx.fbcdn.net"))
        XCTAssertFalse(shards.matches("static.cdninstagram.com"))
        XCTAssertFalse(shards.matches("scontent.evil.com"))
        XCTAssertEqual(MediaPlatform.instagram.hosts.map(\.description), ["*.cdninstagram.com", "*.fbcdn.net"])
    }

    /// The CA's name constraints and the DNS match domains come from
    /// `InterceptionZones`, so every host pattern must sit inside a zone.
    func testEveryPlatformHostIsInsideAnInterceptionZone() {
        let patterns = PlatformTable.default.platforms.flatMap(\.hosts) + MediaPlatform.instagramShardHosts
        for pattern in patterns {
            let name: String
            switch pattern {
            case .exact(let host): name = host
            case .zone(let zone), .labelPrefix(_, let zone): name = zone
            }
            XCTAssertNotNil(InterceptionZones.zone(containing: name), "\(pattern) is outside InterceptionZones.all")
        }
        XCTAssertEqual(InterceptionZones.zone(containing: "PBS.twimg.com."), "twimg.com")
        XCTAssertNil(InterceptionZones.zone(containing: "nottwimg.com"))
        XCTAssertNil(InterceptionZones.zone(containing: "example.com"))
    }
}

final class VerdictCacheTests: XCTestCase {
    /// Byte-for-byte the same keys as verdicts.cache_key (values from Python).
    func testCacheKeyMatchesPython() {
        XCTAssertEqual(
            MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=small", body: Data("image".utf8), contentOnly: true).hex,
            "9a4afb5c098ba76fe95aff43186f99f86e0d4bb2a9d43977f493c2ac94e96884")
        XCTAssertEqual(
            MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=small", body: Data("image".utf8), contentOnly: true,
                               context: "ctx").hex,
            "21eb2a03679021206164a0d76b5bda18bd2d8abe305827a12278e0183edf872a")
        XCTAssertEqual(
            MediaCacheKey.make(url: "https://video.twimg.com/ext_tw_video/1/pu/vid/a.m4s", body: Data([0, 1] + Array("segment".utf8)),
                               contentOnly: false, context: "video/mp4\0id").hex,
            "2e8c90ea6b7cb138c752a04d2b9983e2c5dd9e63274f032db604d64bfddc0fe8")
    }

    // test_image_body_cache_shares_variants_but_not_different_bytes
    func testImageBodyCacheSharesVariantsButNotDifferentBytes() {
        let image = Data("image".utf8)
        let a = MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=small", body: image, contentOnly: true)
        XCTAssertEqual(a, MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=large", body: image, contentOnly: true))
        XCTAssertNotEqual(a, MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=small", body: Data("other".utf8), contentOnly: true))
        XCTAssertNotEqual(a, MediaCacheKey.make(url: "https://pbs.twimg.com/media/a?name=small", body: image, contentOnly: true,
                                                context: "different backend"))
        XCTAssertNotEqual(MediaCacheKey.make(url: "one", body: Data("video".utf8), contentOnly: false),
                          MediaCacheKey.make(url: "two", body: Data("video".utf8), contentOnly: false))
    }

    func testScoreSharedAcrossThresholds() {
        var c = VerdictCache()
        let k = MediaCacheKey.make(url: "https://pbs.twimg.com/media/a.jpg", body: Data("bytes".utf8), contentOnly: false)
        c.put(k, score: 0.4, explicit: false)
        let hit = c.get(k)!
        XCTAssertEqual(hit.score, 0.4)
        XCTAssertTrue(policy(threshold: 0.35).decide(score: hit.score, explicit: hit.explicit))
        XCTAssertFalse(policy(threshold: 0.5).decide(score: hit.score, explicit: hit.explicit))
    }

    // test_flags_keep_highest_score
    func testFlagsKeepHighestScore() {
        var c = VerdictCache()
        c.raiseFlag("ext_tw_video:1", score: 0.4, explicit: false)
        c.raiseFlag("ext_tw_video:1", score: 0.9, explicit: true)
        c.raiseFlag("ext_tw_video:1", score: 0.6, explicit: true)
        c.raiseFlag("ext_tw_video:1", score: nil, explicit: false)
        XCTAssertEqual(c.flag("ext_tw_video:1")?.score, 0.9)
        XCTAssertNil(c.flag("ext_tw_video:2"))
        // An unscored flag is replaced by any later one.
        c.raiseFlag("k", score: nil, explicit: true)
        c.raiseFlag("k", score: 0.2, explicit: false)
        XCTAssertEqual(c.flag("k")?.score, 0.2)
    }

    // test_ttl
    func testTTL() {
        let clock = ManualClock()
        var zero = VerdictCache(ttl: 0, clock: clock.mediaClock)
        let k = Digest.sha256("k")
        zero.put(k, score: 0.9, explicit: true)
        XCTAssertNil(zero.get(k))

        var c = VerdictCache(ttl: 60, clock: clock.mediaClock)
        c.put(k, score: 0.9, explicit: true)
        clock.advance(59)
        XCTAssertNotNil(c.get(k))
        clock.advance(1)
        XCTAssertNil(c.get(k))
        XCTAssertEqual(c.count, 0)
    }

    func testBoundedByEntries() {
        var c = VerdictCache(maxEntries: 3)
        for i in 0..<10 { c.put(Digest.sha256("\(i)"), score: Double(i) / 10, explicit: nil) }
        XCTAssertEqual(c.count, 3)
        XCTAssertNil(c.get(Digest.sha256("6")))
        XCTAssertNotNil(c.get(Digest.sha256("9")))
    }
}

final class BoundedStoreTests: XCTestCase {
    func testEvictsOldestWriteByCount() {
        var s = BoundedStore<String, Int>(maxEntries: 2)
        s.set("a", 1)
        s.set("b", 2)
        s.set("a", 3)  // rewrite refreshes "a"
        _ = s.peek("b")  // reads do not
        s.set("c", 4)
        XCTAssertEqual(s.keysOldestFirst, ["a", "c"])
        XCTAssertEqual(s.peek("a"), 3)
        XCTAssertNil(s.peek("b"))
    }

    func testByteBudget() {
        var s = BoundedStore<String, Int>(maxEntries: 10, maxTotalCost: 100)
        XCTAssertTrue(s.set("a", 1, cost: 60))
        XCTAssertTrue(s.set("b", 2, cost: 30))
        XCTAssertTrue(s.set("c", 3, cost: 30))  // evicts "a"
        XCTAssertEqual(s.keysOldestFirst, ["b", "c"])
        XCTAssertEqual(s.totalCost, 60)
        XCTAssertFalse(s.set("huge", 4, cost: 101))  // never stored, evicts nothing
        XCTAssertEqual(s.keysOldestFirst, ["b", "c"])
        s.set("b", 5, cost: 10)
        XCTAssertEqual(s.totalCost, 40)
        XCTAssertEqual(s.removeValue(forKey: "c"), 3)
        XCTAssertEqual(s.totalCost, 10)
        for i in 0..<50 { s.set("k\(i)", i, cost: 5) }
        XCTAssertEqual(s.count, 10)
        XCTAssertLessThanOrEqual(s.totalCost, 100)
        XCTAssertEqual(s.keysOldestFirst.count, 10)
    }
}

final class VideoEvidenceTests: XCTestCase {
    let scope = Digest.sha256("ext_tw_video:1")
    let p = policy()

    func testTwoDistinctPositivesWithinWindowConfirm() {
        let clock = ManualClock()
        var e = VideoEvidence(clock: clock.mediaClock)
        XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("a"), score: 0.9, explicit: true, policy: p))
        clock.advance(29)
        XCTAssertTrue(e.record(scope: scope, segment: Digest.sha256("b"), score: 0.9, explicit: true, policy: p))
    }

    func testSameSegmentCountsOnce() {
        var e = VideoEvidence(clock: ManualClock().mediaClock)
        for _ in 0..<5 {
            XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("a"), score: 0.9, explicit: true, policy: p))
        }
    }

    func testPositivesFurtherApartThanWindowDoNotConfirm() {
        let clock = ManualClock()
        var e = VideoEvidence(clock: clock.mediaClock)
        XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("a"), score: 0.9, explicit: true, policy: p))
        clock.advance(30.5)
        XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("b"), score: 0.9, explicit: true, policy: p))
        clock.advance(10)
        XCTAssertTrue(e.record(scope: scope, segment: Digest.sha256("c"), score: 0.9, explicit: true, policy: p))
    }

    func testScopesAreIndependentAndBounded() {
        var e = VideoEvidence(maxScopes: 2, clock: ManualClock().mediaClock)
        XCTAssertFalse(e.record(scope: Digest.sha256("v1"), segment: Digest.sha256("a"), score: 0.9, explicit: true, policy: p))
        XCTAssertFalse(e.record(scope: Digest.sha256("v2"), segment: Digest.sha256("b"), score: 0.9, explicit: true, policy: p))
        XCTAssertFalse(e.record(scope: Digest.sha256("v3"), segment: Digest.sha256("c"), score: 0.9, explicit: true, policy: p))
        XCTAssertEqual(e.scopeCount, 2)
        // v1 was evicted, so its earlier positive no longer counts.
        XCTAssertFalse(e.record(scope: Digest.sha256("v1"), segment: Digest.sha256("d"), score: 0.9, explicit: true, policy: p))
    }

    func testStoredScoresAreJudgedByTheCurrentPolicy() {
        var e = VideoEvidence(clock: ManualClock().mediaClock)
        XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("a"), score: 0.4, explicit: nil, policy: policy(threshold: 0.3)))
        XCTAssertFalse(e.record(scope: scope, segment: Digest.sha256("b"), score: 0.9, explicit: nil, policy: policy(threshold: 0.5)))
    }
}

final class InitStoreTests: XCTestCase {
    func testExactThenFallback() {
        var s = InitSegmentStore()
        s.remember(mediaKey: "k", resolution: "720x1280", initSegment: Data("init-720".utf8))
        s.remember(mediaKey: "k", resolution: "480x852", initSegment: Data("init-480".utf8))
        XCTAssertEqual(s.lookup(mediaKey: "k", resolution: "720x1280")?.source, .exact)
        XCTAssertEqual(s.lookup(mediaKey: "k", resolution: "720x1280")?.data, Data("init-720".utf8))
        let fb = s.lookup(mediaKey: "k", resolution: "1080x1920")
        XCTAssertEqual(fb?.source, .fallback)
        XCTAssertEqual(fb?.data, Data("init-480".utf8))
        XCTAssertNil(s.lookup(mediaKey: "other", resolution: "720x1280"))
    }

    func testInitsOverOneMiBAreNotKept() {
        var s = InitSegmentStore()
        XCTAssertFalse(s.remember(mediaKey: "k", resolution: "", initSegment: Data(count: 1024 * 1024 + 1)))
        XCTAssertTrue(s.remember(mediaKey: "k", resolution: "", initSegment: Data(count: 1024 * 1024)))
        XCTAssertEqual(s.totalBytes, 1024 * 1024)
    }

    func testTotalBytesBounded() {
        var s = InitSegmentStore(maxInitBytes: 100, maxEntries: 100, maxTotalBytes: 250)
        for i in 0..<10 { s.remember(mediaKey: "k\(i)", resolution: "", initSegment: Data(count: 100)) }
        XCTAssertEqual(s.count, 2)
        XCTAssertLessThanOrEqual(s.totalBytes, 250)
        XCTAssertNotNil(s.lookup(mediaKey: "k9", resolution: ""))
        XCTAssertNil(s.lookup(mediaKey: "k0", resolution: ""))
    }

    func testStoredSliceDoesNotPinTheWholeBody() {
        var s = InitSegmentStore()
        let big = Data(count: 512 * 1024)
        s.remember(mediaKey: "k", resolution: "", initSegment: big[0..<16])
        let stored = s.lookup(mediaKey: "k", resolution: "")!.data
        XCTAssertEqual(stored.count, 16)
        XCTAssertEqual(stored.startIndex, 0)
    }

    func testHeaderStore() {
        var h = HeaderStore(maxEntries: 2, maxTotalBytes: 1000)
        XCTAssertTrue(h.remember(path: "/a.mp4", header: Data(count: 400)))
        XCTAssertTrue(h.remember(path: "/b.mp4", header: Data(count: 400)))
        XCTAssertTrue(h.remember(path: "/c.mp4", header: Data(count: 400)))
        XCTAssertNil(h.header(for: "/a.mp4"))
        XCTAssertEqual(h.header(for: "/c.mp4")?.count, 400)
        XCTAssertLessThanOrEqual(h.totalBytes, 1000)
        XCTAssertFalse(h.remember(path: "/d.mp4", header: Data(count: MP4Inspector.headerMaxBytes + 1)))
    }
}
