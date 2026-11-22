import Foundation
import XCTest
@testable import StillMedia

/// The addon's decision flow. The first four tests port
/// tests/test_addon_assets.py; the rest pin the live behaviour list.
final class MediaDecisionEngineTests: XCTestCase {
    let videoPath = "/ext_tw_video/991234/pu/vid/avc1/0/0/720x1280/v.m4s"

    func engine(_ classifier: FakeClassifier, policy p: FilterPolicy = policy(),
                clock: ManualClock = ManualClock()) -> MediaDecisionEngine {
        MediaDecisionEngine(policy: p, classifier: classifier, clock: clock.mediaClock)
    }

    /// Run a request through all three phases like the addon does.
    func run(_ e: MediaDecisionEngine, _ response: MediaResponse) async -> ResponseDecision? {
        switch await e.requestDecision(host: response.host, path: response.path) {
        case .inspect:
            return await e.responseDecision(for: response)
        default:
            return nil
        }
    }

    // MARK: test_addon_assets.py

    func testAvatarIsStreamedWithoutClassifierOrBuffering() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        for path in ["/profile_images/123/avatar_normal.jpg", "/profile_banners/123/456/1500x500",
                     "/emoji/v2/svg/1f44d.svg", "/hashflags/verified.svg"] {
            let decision = await e.requestDecision(host: XHost.images, path: path)
            XCTAssertEqual(decision, .streamWithoutClassifying(.xStaticAsset), path)
            let buffer = await e.shouldBufferResponse(host: XHost.images, path: path, contentType: "image/jpeg")
            XCTAssertFalse(buffer, path)
            // Even if a caller asks anyway, it is not classified.
            let late = await e.responseDecision(for: image(path))
            XCTAssertEqual(late, .pass(.notCandidate), path)
        }
        XCTAssertEqual(c.calls, 0)
    }

    func testPostImageStillReachesClassifier() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let buffer = await e.shouldBufferResponse(host: XHost.images, path: "/media/AbCd.jpg", contentType: "image/jpeg")
        XCTAssertTrue(buffer)
        let decision = await run(e, image("/media/AbCd.jpg"))
        XCTAssertEqual(c.calls, 1)
        XCTAssertEqual(decision, .block(.imagePlaceholder, .explicit))
        let block = BlockResponse.imagePlaceholder
        XCTAssertEqual(block.statusCode, 200)
        XCTAssertEqual(block.headers["Content-Type"], "image/png")
        XCTAssertEqual(block.headers["Cache-Control"], "no-store")
        XCTAssertEqual(block.headers["X-Still-Media"], "blocked")
        let pngHead: [UInt8] = [0x89] + Array("PNG\r\n".utf8) + [0x1a, 0x0a, 0, 0, 0, 0x0d] + Array("IHDR".utf8)
            + [0, 0, 0x01, 0x40, 0, 0, 0, 0xb4]
        XCTAssertEqual(Array(block.body.prefix(24)), pngHead)  // 320x180, as the Python test pins
        XCTAssertEqual(Digest.sha256(block.body).hex, BlockedPlaceholder.sha256Hex)
    }

    func testOneHighVideoSegmentDoesNotStopPlayback() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let steps: [(String, String, ResponseDecision)] = [
            (videoPath, "segment-one", .allow(.awaitingVideoConfirmation)),
            (videoPath, "segment-one", .allow(.awaitingVideoConfirmation)),
            (videoPath + "?range=2", "segment-two", .block(.forbidden, .explicit)),
        ]
        for (path, body, expected) in steps {
            let d = await run(e, video(path, body))
            XCTAssertEqual(d, expected, body)
        }
        XCTAssertEqual(c.calls, 2)  // the repeat was a cache hit
    }

    func testPositiveThumbnailPreblocksItsVideo() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let thumb = await run(e, image("/ext_tw_video_thumb/991235/pu/img/a.jpg"))
        XCTAssertEqual(thumb, .block(.imagePlaceholder, .explicit))
        let video = await e.requestDecision(host: XHost.video, path: "/ext_tw_video/991235/pu/vid/avc1/0/0/720x1280/v.m4s")
        XCTAssertEqual(video, .preblock(.forbidden))
        XCTAssertEqual(BlockResponse.forbidden.statusCode, 403)
        XCTAssertEqual(BlockResponse.forbidden.body, Data())
        // Other videos are unaffected.
        let other = await e.requestDecision(host: XHost.video, path: "/ext_tw_video/1/pu/vid/avc1/0/0/720x1280/v.m4s")
        XCTAssertEqual(other, .inspect)
    }

    // MARK: X candidates

    func testScreenshotsMemesCardsAndThumbnailsAreCandidates() async {
        let c = FakeClassifier(always: negative)
        let e = engine(c)
        for path in ["/media/GabcDEF.jpg?format=jpg&name=small", "/card_img/1234/AbC?format=jpg",
                     "/ext_tw_video_thumb/1/pu/img/a.jpg", "/amplify_video_thumb/2/img/b.jpg",
                     "/tweet_video_thumb/GabcD-12.jpg"] {
            let d = await run(e, image(path, body: path))
            XCTAssertEqual(d, .allow(.belowThreshold), path)
        }
        XCTAssertEqual(c.calls, 5)
    }

    func testNegativeThumbnailDoesNotPreblock() async {
        let e = engine(FakeClassifier(always: negative))
        _ = await run(e, image("/ext_tw_video_thumb/7/pu/img/a.jpg"))
        let d = await e.requestDecision(host: XHost.video, path: "/ext_tw_video/7/pu/vid/avc1/0/0/720x1280/v.m4s")
        XCTAssertEqual(d, .inspect)
    }

    // MARK: video confirmation

    func testDistinctPositivesMoreThan30sApartPlay() async {
        let clock = ManualClock()
        let e = engine(FakeClassifier(always: positive), clock: clock)
        let first = await run(e, video(videoPath + "?n=1", "segment-1"))
        XCTAssertEqual(first, .allow(.awaitingVideoConfirmation))
        clock.advance(31)
        let second = await run(e, video(videoPath + "?n=2", "segment-2"))
        XCTAssertEqual(second, .allow(.awaitingVideoConfirmation))
        clock.advance(5)
        let third = await run(e, video(videoPath + "?n=3", "segment-3"))
        XCTAssertEqual(third, .block(.forbidden, .explicit))
    }

    func testLaterSingleFalsePositiveSegmentIsAllowed() async {
        let clock = ManualClock()
        let c = FakeClassifier { request in
            String(decoding: request.body, as: UTF8.self).hasPrefix("bad") ? positive : negative
        }
        let e = engine(c, clock: clock)
        let segments: [(String, ResponseDecision)] = [
            ("clean-1", .allow(.belowThreshold)),
            ("bad-2", .allow(.awaitingVideoConfirmation)),  // one false positive: plays
            ("clean-3", .allow(.belowThreshold)),
        ]
        for (i, (body, expected)) in segments.enumerated() {
            let d = await run(e, video(videoPath + "?n=\(i)", body))
            XCTAssertEqual(d, expected, body)
            clock.advance(4)
        }
        clock.advance(60)
        let lone = await run(e, video(videoPath + "?n=9", "bad-9"))
        XCTAssertEqual(lone, .allow(.awaitingVideoConfirmation))
    }

    func testAfterConfirmationSegmentsAreStillCheckedIndividually() async {
        let clock = ManualClock()
        let c = FakeClassifier { request in
            String(decoding: request.body, as: UTF8.self).hasPrefix("bad") ? positive : negative
        }
        let e = engine(c, clock: clock)
        let a = await run(e, video(videoPath + "?n=1", "bad-1"))
        XCTAssertEqual(a, .allow(.awaitingVideoConfirmation))
        clock.advance(2)
        let b = await run(e, video(videoPath + "?n=2", "bad-2"))
        XCTAssertEqual(b, .block(.forbidden, .explicit))
        // No blanket preblock: the next segment is fetched and classified.
        let next = await e.requestDecision(host: XHost.video, path: videoPath + "?n=3")
        XCTAssertEqual(next, .inspect)
        clock.advance(2)
        let clean = await run(e, video(videoPath + "?n=3", "clean-3"))
        XCTAssertEqual(clean, .allow(.belowThreshold))
        clock.advance(2)
        let bad = await run(e, video(videoPath + "?n=4", "bad-4"))
        XCTAssertEqual(bad, .block(.forbidden, .explicit))
        clock.advance(60)
        let lateLone = await run(e, video(videoPath + "?n=5", "bad-5"))
        XCTAssertEqual(lateLone, .allow(.awaitingVideoConfirmation))
    }

    func testConfirmedVideoFlagsItsThumbnail() async {
        let e = engine(FakeClassifier(always: positive))
        _ = await run(e, video(videoPath + "?n=1", "s1"))
        _ = await run(e, video(videoPath + "?n=2", "s2"))
        let thumb = await e.requestDecision(host: XHost.images, path: "/ext_tw_video_thumb/991234/pu/img/a.jpg")
        XCTAssertEqual(thumb, .preblock(.imagePlaceholder))
    }

    func testEvidenceIsScopedPerVideo() async {
        let e = engine(FakeClassifier(always: positive))
        let a = await run(e, video("/ext_tw_video/1/pu/vid/avc1/0/0/720x1280/v.m4s", "s1"))
        let b = await run(e, video("/ext_tw_video/2/pu/vid/avc1/0/0/720x1280/v.m4s", "s2"))
        XCTAssertEqual(a, .allow(.awaitingVideoConfirmation))
        XCTAssertEqual(b, .allow(.awaitingVideoConfirmation))
    }

    // MARK: classifier unavailable, undecodable, audio

    func testFailClosedBlocksAndIsNotCached() async {
        let c = FakeClassifier(always: nil)
        let e = engine(c, policy: policy(failMode: .closed))
        let img = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(img, .block(.imagePlaceholder, .failedClosed))
        let vid = await run(e, video(videoPath, "segment"))
        XCTAssertEqual(vid, .block(.forbidden, .failedClosed))
        c.setAnswer { _ in negative }
        let again = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(again, .allow(.belowThreshold))
        XCTAssertEqual(c.calls, 3)
    }

    func testFailOpenPasses() async {
        let c = FakeClassifier(always: nil)
        let e = engine(c, policy: policy(failMode: .open))
        let img = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(img, .pass(.failedOpen))
        c.setAnswer { _ in positive }
        let again = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(again, .block(.imagePlaceholder, .explicit))
    }

    func testUndecodableFollowsPolicyAndIsReappliedFromCache() async {
        let c = FakeClassifier(always: .undecodable(reason: "no-data"))
        let e = engine(c, policy: policy(undecodable: .pass))
        let first = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(first, .pass(.undecodable))
        await e.updatePolicy(policy(undecodable: .block))
        let second = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(second, .block(.imagePlaceholder, .undecodable))
        XCTAssertEqual(c.calls, 1)
        let vid = await run(e, video(videoPath, "garbage"))
        XCTAssertEqual(vid, .block(.forbidden, .undecodable))
    }

    func testUndecodableAudioAlwaysPasses() async {
        let c = FakeClassifier(always: .undecodable(reason: "audio"))
        let e = engine(c, policy: policy(undecodable: .block))
        let path = "/o1/v/t2/a.mp4"
        let host = "scontent-lhr8-1.cdninstagram.com"
        let first = await run(e, video(path, Array("audio".utf8), host: host))
        XCTAssertEqual(first, .pass(.undecodable))
        // Cached as clean.
        let second = await run(e, video(path, Array("audio".utf8), host: host))
        XCTAssertEqual(second, .allow(.belowThreshold))
        XCTAssertEqual(c.calls, 1)
    }

    func testXAudioPathsPassWithoutClassification() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let path = "/amplify_video/1/aud/mp4a/0/0/128000/a.mp4"
        let buffer = await e.shouldBufferResponse(host: XHost.video, path: path, contentType: "video/mp4")
        XCTAssertFalse(buffer)
        let d = await run(e, video(path, "audio-bytes"))
        XCTAssertEqual(d, .pass(.audio))
        XCTAssertEqual(c.calls, 0)
    }

    // MARK: fMP4 and progressive MP4

    func testInitSegmentIsKeptAndPrefixedToFragments() async {
        let c = FakeClassifier(always: negative)
        let e = engine(c)
        let initBytes = box("ftyp", Array("iso5".utf8)) + box("moov", [UInt8](repeating: 0, count: 32))
        let fragment = box("moof", [UInt8](repeating: 0, count: 16)) + box("mdat", [UInt8](repeating: 1, count: 64))
        let i = await run(e, video("/ext_tw_video/5/pu/vid/avc1/0/0/720x1280/init.mp4", initBytes))
        XCTAssertEqual(i, .pass(.initSegment))
        XCTAssertEqual(c.calls, 0)
        let exact = await run(e, video("/ext_tw_video/5/pu/vid/avc1/0/3000/720x1280/1.m4s", fragment))
        XCTAssertEqual(exact, .allow(.belowThreshold))
        XCTAssertEqual(c.requests.last?.body, Data(initBytes + fragment))
        XCTAssertEqual(c.requests.last?.contentType, "video/mp4")
        // Another resolution falls back to the latest init for the video.
        _ = await run(e, video("/ext_tw_video/5/pu/vid/avc1/0/3000/480x852/1.m4s", fragment))
        XCTAssertEqual(c.requests.last?.body, Data(initBytes + fragment))
        // A video without an init is classified on its own bytes.
        _ = await run(e, video("/ext_tw_video/6/pu/vid/avc1/0/3000/720x1280/1.m4s", fragment))
        XCTAssertEqual(c.requests.last?.body, Data(fragment))
    }

    func testProgressiveHeaderDecodesLaterRanges() async {
        let c = FakeClassifier(always: negative)
        let e = engine(c)
        let path = "/o1/v/t2/f2/m86/AQNabc.mp4"
        let host = "scontent-lhr8-1.cdninstagram.com"
        let header = box("ftyp", Array("isom".utf8)) + box("moov", [UInt8](repeating: 0, count: 40))
        let first = header + bigEndian32(10_000_000) + Array("mdat".utf8) + [UInt8](repeating: 1, count: 100)
        _ = await run(e, video(path + "?bytestart=0&byteend=163", first, host: host))
        XCTAssertEqual(c.requests.last?.body, Data(first))

        let later: [UInt8] = [UInt8](repeating: 2, count: 50)
        _ = await run(e, video(path + "?efg=x&bytestart=5000&byteend=5049", later, host: host))
        XCTAssertEqual(c.requests.last?.body, Data(header + later))
        XCTAssertEqual(c.requests.last?.contentType, "video/mp4")
        XCTAssertEqual(c.requests.last?.range, ProgressiveRange(headerLength: header.count, rangeStart: 5000, totalLength: nil))

        _ = await run(e, video(path, later, host: host, status: 206, contentRange: "bytes 6000-6049/90000"))
        XCTAssertEqual(c.requests.last?.range?.contractHeaders,
                       ["X-Header-Length": "\(header.count)", "X-Range-Start": "6000", "X-Total-Length": "90000"])

        // A range inside the header itself is sent alone.
        _ = await run(e, video(path + "?bytestart=10", later, host: host))
        XCTAssertEqual(c.requests.last?.body, Data(later))
    }

    // MARK: Instagram

    func testInstagramClassifiesByContentType() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let host = "scontent-lhr8-1.cdninstagram.com"
        let img = await run(e, image("/v/t51.2885-15/123456_n.jpg", host: host))
        XCTAssertEqual(img, .block(.imagePlaceholder, .explicit))
        let json = await run(e, image("/v/x", host: host, contentType: "application/json"))
        XCTAssertEqual(json, .pass(.notCandidate))
        // No static-asset rule on Instagram: an X-looking path is still checked.
        let avatarLike = await run(e, image("/profile_images/1/a.jpg", host: host, body: "other"))
        XCTAssertEqual(avatarLike, .block(.imagePlaceholder, .explicit))
    }

    func testInstagramVideoFlagPreblocksLaterRanges() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let host = "scontent.xx.fbcdn.net"
        let path = "/o1/v/t2/f2/m86/AQNabc.mp4"
        let d = await run(e, video(path + "?bytestart=0", Array("range-0".utf8), host: host))
        XCTAssertEqual(d, .block(.forbidden, .explicit))  // no 2-in-30s rule off X
        let next = await e.requestDecision(host: host, path: path + "?bytestart=1000")
        XCTAssertEqual(next, .preblock(.forbidden))
    }

    // MARK: caching

    func testStillImagesShareVerdictsAcrossURLsButVideoDoesNot() async {
        let c = FakeClassifier(always: negative)
        let e = engine(c)
        _ = await run(e, image("/media/a.jpg?name=small", body: "same"))
        _ = await run(e, image("/media/a.jpg?name=large", body: "same"))
        XCTAssertEqual(c.calls, 1)
        _ = await run(e, video(videoPath + "?n=1", "same"))
        _ = await run(e, video(videoPath + "?n=2", "same"))
        XCTAssertEqual(c.calls, 3)
    }

    func testCachedScoreUsesCurrentThreshold() async {
        let c = FakeClassifier(always: .scored(score: 0.4, explicit: false))
        let e = engine(c, policy: policy(threshold: 0.5))
        let first = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(first, .allow(.belowThreshold))
        await e.updatePolicy(policy(threshold: 0.35))
        let second = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(second, .block(.imagePlaceholder, .explicit))
        XCTAssertEqual(c.calls, 1)
    }

    func testCacheExpires() async {
        let clock = ManualClock()
        let c = FakeClassifier(always: negative)
        var limits = MediaLimits()
        limits.verdictTTL = 10
        let e = MediaDecisionEngine(policy: policy(), classifier: c, limits: limits, clock: clock.mediaClock)
        _ = await run(e, image("/media/a.jpg"))
        clock.advance(11)
        _ = await run(e, image("/media/a.jpg"))
        XCTAssertEqual(c.calls, 2)
    }

    // MARK: routing

    func testRoutingAndPolicyScope() async {
        let c = FakeClassifier(always: positive)
        let xOnly = engine(c, policy: policy(platforms: ["x"]))
        let ig = await xOnly.requestDecision(host: "scontent-lhr8-1.cdninstagram.com", path: "/v/a.jpg")
        XCTAssertEqual(ig, .streamWithoutClassifying(.platformNotFiltered))
        let igResponse = await xOnly.responseDecision(for: image("/v/a.jpg", host: "scontent-lhr8-1.cdninstagram.com"))
        XCTAssertEqual(igResponse, .pass(.platformNotFiltered))
        let unknown = await xOnly.requestDecision(host: "abs.twimg.com", path: "/a.js")
        XCTAssertEqual(unknown, .misdirected)

        let off = engine(c, policy: policy(enabled: false))
        let offRequest = await off.requestDecision(host: XHost.images, path: "/media/a.jpg")
        XCTAssertEqual(offRequest, .streamWithoutClassifying(.filterDisabled))
        let offResponse = await off.responseDecision(for: image("/media/a.jpg"))
        XCTAssertEqual(offResponse, .pass(.filterDisabled))
        XCTAssertEqual(c.calls, 0)
    }

    func testNonMediaResponsesPass() async {
        let c = FakeClassifier(always: positive)
        let e = engine(c)
        let notFound = await e.responseDecision(for: MediaResponse(host: XHost.images, path: "/media/a.jpg", statusCode: 404,
                                                                    contentType: "image/jpeg", body: Data("x".utf8)))
        XCTAssertEqual(notFound, .pass(.statusNotMedia))
        let empty = await e.responseDecision(for: MediaResponse(host: XHost.images, path: "/media/a.jpg",
                                                                 contentType: "image/jpeg", body: Data()))
        XCTAssertEqual(empty, .pass(.emptyBody))
        let playlist = await e.responseDecision(for: MediaResponse(host: XHost.video, path: "/ext_tw_video/1/pu/pl/a.m3u8",
                                                                    contentType: "application/x-mpegURL", body: Data("#EXTM3U".utf8)))
        XCTAssertEqual(playlist, .pass(.notCandidate))
        let buffer = await e.shouldBufferResponse(host: XHost.video, path: "/ext_tw_video/1/pu/pl/a.m3u8",
                                                  contentType: "application/x-mpegURL")
        XCTAssertFalse(buffer)
        XCTAssertEqual(c.calls, 0)
    }

    func testPbsBlocksAsImageWhateverTheContentType() async {
        let e = engine(FakeClassifier(always: positive))
        let d = await run(e, image("/media/a", contentType: "application/octet-stream"))
        XCTAssertEqual(d, .block(.imagePlaceholder, .explicit))
    }

    func testAltSvcIsStripped() {
        let out = MediaDecisionEngine.strippingAltSvc([
            (name: "Content-Type", value: "image/jpeg"),
            (name: "alt-svc", value: "h3=\":443\""),
            (name: "Alt-Svc", value: "clear"),
        ])
        XCTAssertEqual(out.map(\.name), ["Content-Type"])
    }

    func testClassifierChainFallsThroughUnavailableMembers() async {
        let down = FakeClassifier(identity: "down", always: nil)
        let up = FakeClassifier(identity: "up", always: positive)
        let chain = ClassifierChain([down, up])
        XCTAssertEqual(chain.identity, "chain(down|up)")
        let req = ClassificationRequest(body: Data(), contentType: "image/jpeg", url: "", range: nil)
        let v = await chain.classify(req)
        XCTAssertEqual(v, positive)
        let none = await ClassifierChain([down]).classify(req)
        XCTAssertNil(none)
    }
}
