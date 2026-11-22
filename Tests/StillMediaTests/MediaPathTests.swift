import Foundation
import XCTest
@testable import StillMedia

/// Ports of tests/test_media.py, plus edge cases checked against media.py.
final class MediaPathTests: XCTestCase {
    // MediaKeyTests
    func testThumbnailAndVideoShareAKey() {
        let thumb = MediaPath.mediaKey("/ext_tw_video_thumb/1851234567890/pu/img/AbC.jpg")
        let seg = MediaPath.mediaKey("/ext_tw_video/1851234567890/pu/vid/avc1/0/3000/720x1280/x.m4s")
        let playlist = MediaPath.mediaKey("/ext_tw_video/1851234567890/pu/pl/avc1/720x1280/y.m3u8")
        XCTAssertEqual(thumb, "ext_tw_video:1851234567890")
        XCTAssertEqual(thumb, seg)
        XCTAssertEqual(thumb, playlist)
    }

    func testAmplifyAndGifKeys() {
        XCTAssertEqual(MediaPath.mediaKey("/amplify_video_thumb/1799/img/a.jpg"),
                       MediaPath.mediaKey("/amplify_video/1799/vid/avc1/1280x720/b.mp4"))
        XCTAssertEqual(MediaPath.mediaKey("/tweet_video_thumb/GabcD-12.jpg"),
                       MediaPath.mediaKey("/tweet_video/GabcD-12.mp4"))
    }

    func testPlainImagesHaveNoKey() {
        XCTAssertNil(MediaPath.mediaKey("/media/GabcDEF.jpg"))
        XCTAssertNil(MediaPath.mediaKey("/profile_images/1/abc_normal.jpg"))
    }

    func testResolutionAndAudio() {
        XCTAssertEqual(MediaPath.resolution("/ext_tw_video/1/pu/vid/avc1/0/0/720x1280/a.mp4"), "720x1280")
        XCTAssertEqual(MediaPath.resolution("/media/a.jpg"), "")
        XCTAssertTrue(MediaPath.isAudioPath("/amplify_video/1/aud/mp4a/0/0/128000/a.mp4"))
        XCTAssertFalse(MediaPath.isAudioPath("/amplify_video/1/vid/avc1/0/0/720x1280/a.mp4"))
    }

    func testMediaKeyEdgeCasesMatchPython() {
        let cases: [(String, String?)] = [
            ("/tweet_video/abc", nil),
            ("/tweet_video/ab.c/d", "tweet_video:ab"),
            ("/ext_tw_video/12a/", nil),
            ("/ext_tw_video//x", nil),
            ("/.mp4", nil),
            ("/x.mp4", "mp4:/x.mp4"),
            ("/x.MP4", nil),
            ("/amplify_video/1/x", "amplify_video:1"),
        ]
        for (path, key) in cases {
            XCTAssertEqual(MediaPath.mediaKey(path), key, path)
        }
    }

    func testResolutionEdgeCasesMatchPython() {
        XCTAssertEqual(MediaPath.resolution("720x1280/a/1x1/22x33/"), "22x33")
        XCTAssertEqual(MediaPath.resolution("/1x22/22x333333/12x34/"), "12x34")
    }

    // PathShapeTests
    func testPathShapeStripsIdsAndNames() {
        XCTAssertEqual(
            MediaPath.pathShape("/ext_tw_video/1851234567890/pu/vid/avc1/0/3000/720x1280/AbCdEfGhIjKlMn.m4s"),
            "/ext_tw_video/N/pu/vid/avc1/N/N/NxN/X.m4s")
        XCTAssertEqual(MediaPath.pathShape("/media/GabcDEF12345.jpg"), "/media/X.jpg")
        XCTAssertEqual(MediaPath.pathShape("/v/t51.2885-15/123456_n.jpg"), "/v/t51.2885-15/123456_n.jpg")
        XCTAssertEqual(MediaPath.pathShape("/a/12x34/b.c.d"), "/a/NxN/b.c.d")
        XCTAssertEqual(MediaPath.pathShape("//x"), "//x")
        XCTAssertEqual(MediaPath.pathShape(""), "")
    }

    // InstagramKeys
    func testInstagramVideoRangesShareKey() {
        let p = "/o1/v/t2/f2/m86/AQNabc_DEF123.mp4"
        XCTAssertEqual(MediaPath.mediaKey(p), "mp4:" + p)
        XCTAssertNil(MediaPath.mediaKey("/v/t51.2885-15/123456_n.jpg"))
    }

    // XAssetClassificationTests
    func testProfileAndUIAssetsAreNotSentToTheClassifier() {
        for path in ["/profile_images/123/avatar_normal.jpg", "/profile_banners/123/456/1500x500",
                     "/emoji/v2/svg/1f44d.svg", "/hashflags/verified.svg"] {
            XCTAssertFalse(MediaPath.shouldClassifyXMedia(host: "pbs.twimg.com", path: path, contentType: "image/jpeg"), path)
            XCTAssertTrue(MediaPath.isXStaticAsset(path + "?name=small"), path)
        }
        XCTAssertTrue(MediaPath.isXStaticAsset("/PROFILE_IMAGES/1/a.jpg"))
    }

    func testPostMediaAndVideoThumbnailsAreClassified() {
        for (path, host, ctype) in [
            ("/media/AbCd.jpg", "pbs.twimg.com", "image/jpeg"),
            ("/ext_tw_video_thumb/123/pu/img/a.jpg", "pbs.twimg.com", "image/jpeg"),
            ("/ext_tw_video/123/pu/vid/avc1/720x1280/a.mp4", "video.twimg.com", "video/mp4"),
        ] {
            XCTAssertTrue(MediaPath.shouldClassifyXMedia(host: host, path: path, contentType: ctype), path)
        }
    }

    func testUnknownImageOrOctetIsStillChecked() {
        XCTAssertTrue(MediaPath.shouldClassifyXMedia(host: "pbs.twimg.com", path: "/unknown/a", contentType: "image/jpeg"))
        XCTAssertTrue(MediaPath.shouldClassifyXMedia(host: "pbs.twimg.com", path: "/card_img/123/a.jpg", contentType: "image/jpeg"))
        XCTAssertTrue(MediaPath.shouldClassifyXMedia(host: "pbs.twimg.com", path: "/unknown/a", contentType: "application/octet-stream"))
        XCTAssertTrue(MediaPath.shouldClassifyXMedia(host: "PBS.twimg.com.", path: "/media/a", contentType: " Image/JPEG; q=1"))
        XCTAssertFalse(MediaPath.shouldClassifyXMedia(host: "video.twimg.com", path: "/ext_tw_video/123/playlist.m3u8",
                                                      contentType: "application/x-mpegURL"))
        XCTAssertFalse(MediaPath.shouldClassifyXMedia(host: "abs.twimg.com", path: "/media/a", contentType: "image/jpeg"))
    }

    func testXPatternsWinOverGenericMp4() {
        XCTAssertEqual(MediaPath.mediaKey("/tweet_video/AbC123xyz.mp4"), "tweet_video:AbC123xyz")
    }

    func testVideoPathAndThumbnail() {
        XCTAssertTrue(MediaPath.isVideoThumbnail("/ext_tw_video_thumb/1/pu/img/a.jpg"))
        XCTAssertFalse(MediaPath.isVideoPath("/ext_tw_video_thumb/1/pu/img/a.mp4"))
        XCTAssertTrue(MediaPath.isVideoPath("/ext_tw_video/1/pu/vid/avc1/0/0/720x1280/a.m4s?x=1"))
        XCTAssertTrue(MediaPath.isVideoPath("/tweet_video/abc.mp4"))
        XCTAssertTrue(MediaPath.isVideoPath("/x/seg.ts"))
        XCTAssertFalse(MediaPath.isVideoPath("/ext_tw_video/1/pu/pl/avc1/720x1280/y.m3u8"))
    }

    func testInstagramFallsBackToContentType() {
        let host = "scontent-lhr8-1.cdninstagram.com"
        XCTAssertTrue(MediaPath.shouldClassify(host: host, path: "/profile_images/a.jpg", contentType: "image/jpeg"))
        XCTAssertTrue(MediaPath.shouldClassify(host: host, path: "/v/a.mp4", contentType: ""))
        XCTAssertFalse(MediaPath.shouldClassify(host: host, path: "/v/a.json", contentType: "application/json"))
    }
}
