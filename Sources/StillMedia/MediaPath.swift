import Foundation

/// The two X media hosts. The decision flow keys on these exact names, as
/// the Python does; other platforms only get content-type rules.
public enum XHost {
    public static let images = "pbs.twimg.com"
    public static let video = "video.twimg.com"
    public static let all: Set<String> = [images, video]
}

/// Port of `checkpoint/media.py` URL helpers. Pure string work, no regex
/// engine, so it behaves the same on Linux and Apple platforms.
///
/// X serves a video's thumbnail from pbs.twimg.com and the video itself from
/// video.twimg.com under the same id, for example:
///
///     pbs.twimg.com/ext_tw_video_thumb/<id>/pu/img/<name>.jpg
///     video.twimg.com/ext_tw_video/<id>/pu/vid/avc1/0/3000/720x1280/<name>.m4s
///
/// `mediaKey` maps both to "ext_tw_video:<id>", so a verdict on the thumbnail
/// can block the video before any of it is fetched.
public enum MediaPath {
    static let videoThumbPrefixes = ["/ext_tw_video_thumb/", "/amplify_video_thumb/", "/tweet_video_thumb/"]
    static let xStaticPrefixes = ["/profile_images/", "/profile_banners/", "/emoji/", "/hashflags/"]
    static let octetTypes: Set<String> = ["", "application/octet-stream", "binary/octet-stream"]

    /// Path without its query string.
    public static func stripQuery(_ path: String) -> String {
        if let q = path.firstIndex(of: "?") { return String(path[..<q]) }
        return path
    }

    /// Query string without the leading "?", or "".
    public static func query(_ path: String) -> String {
        if let q = path.firstIndex(of: "?") { return String(path[path.index(after: q)...]) }
        return ""
    }

    /// Host as the Python compares it: lower case, trailing dots removed.
    public static func normalizeHost(_ host: String) -> String {
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// Media type without parameters, trimmed and lower case.
    public static func baseContentType(_ contentType: String) -> String {
        let head = contentType.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        return head.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// `is_x_static_asset`: avatars, banners, emoji and hashflags.
    public static func isXStaticAsset(_ path: String) -> Bool {
        let p = stripQuery(path).lowercased()
        return xStaticPrefixes.contains { p.hasPrefix($0) }
    }

    /// `is_video_thumbnail`.
    public static func isVideoThumbnail(_ path: String) -> Bool {
        let p = stripQuery(path).lowercased()
        return videoThumbPrefixes.contains { p.hasPrefix($0) }
    }

    /// `is_video_path`: carries video bytes rather than a thumbnail.
    public static func isVideoPath(_ path: String) -> Bool {
        let p = stripQuery(path).lowercased()
        if isVideoThumbnail(p) { return false }
        return p.contains("/vid/") || [".mp4", ".m4v", ".m4s", ".ts"].contains { p.hasSuffix($0) }
    }

    /// `is_audio_path`: X audio tracks. Instagram audio-only bodies come back
    /// undecodable from the classifier and need no path rule.
    public static func isAudioPath(_ path: String) -> Bool {
        path.contains("/aud/") || path.contains("/mp4a/")
    }

    /// `_is_classifiable`: images and video bytes only; playlists, JSON and
    /// text pass.
    public static func isClassifiableContentType(_ contentType: String) -> Bool {
        let ct = baseContentType(contentType)
        return ct.hasPrefix("image/") || ct.hasPrefix("video/") || octetTypes.contains(ct)
    }

    /// `should_classify_media`: whether an X CDN response holds user media
    /// worth scoring. False for any non-X host.
    public static func shouldClassifyXMedia(host: String, path: String, contentType: String) -> Bool {
        guard XHost.all.contains(normalizeHost(host)) else { return false }
        if isXStaticAsset(path) { return false }
        return isClassifiableContentType(contentType)
    }

    /// `_should_classify`: X asset allowlist, content-type fallback elsewhere
    /// (Instagram path rules are unverified, so it is content type only).
    public static func shouldClassify(host: String, path: String, contentType: String) -> Bool {
        if XHost.all.contains(normalizeHost(host)) {
            return shouldClassifyXMedia(host: host, path: path, contentType: contentType)
        }
        return isClassifiableContentType(contentType)
    }

    /// `media_key`: shared key for a video and its thumbnail, or nil for plain
    /// images. Pass the path without its query.
    public static func mediaKey(_ path: String) -> String? {
        for (prefixes, family) in [
            (["/ext_tw_video/", "/ext_tw_video_thumb/"], "ext_tw_video"),
            (["/amplify_video/", "/amplify_video_thumb/"], "amplify_video"),
        ] {
            for prefix in prefixes where path.hasPrefix(prefix) {
                // (\d+)/
                let rest = path.dropFirst(prefix.count)
                let digits = rest.prefix { $0.isASCII && $0.isNumber }
                if !digits.isEmpty, rest.dropFirst(digits.count).first == "/" {
                    return "\(family):\(digits)"
                }
            }
        }
        for prefix in ["/tweet_video/", "/tweet_video_thumb/"] where path.hasPrefix(prefix) {
            // ([A-Za-z0-9_-]+)\.
            let rest = path.dropFirst(prefix.count)
            let name = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            if !name.isEmpty, rest.dropFirst(name.count).first == "." {
                return "tweet_video:\(name)"
            }
        }
        // Instagram/Facebook CDN video: progressive MP4 fetched in byte ranges
        // (bytestart/byteend in the query). All ranges share the path, so one
        // explicit chunk flags the rest. ^(/.+\.(?:mp4|m4v))$
        if path.hasPrefix("/"), path.count >= 6, !path.contains("\n"),
           path.hasSuffix(".mp4") || path.hasSuffix(".m4v") {
            return "mp4:\(path)"
        }
        return nil
    }

    /// `resolution`: the first "/<w>x<h>/" segment, or "".
    public static func resolution(_ path: String) -> String {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count >= 3 else { return "" }
        for segment in segments[1..<(segments.count - 1)] where isDimensions(segment, maxDigits: 5, minDigits: 2) {
            return String(segment)
        }
        return ""
    }

    /// `path_shape`: ids and names replaced, safe to log.
    public static func pathShape(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { segment -> String in
            var stem = Substring(segment)
            var tail = Substring("")
            if let dot = segment.firstIndex(of: ".") {
                stem = segment[..<dot]
                tail = segment[dot...]
            }
            let replaced: String
            if !stem.isEmpty, stem.allSatisfy({ $0.isNumber }) {
                replaced = "N"
            } else if isDimensions(stem, maxDigits: .max, minDigits: 1) {
                replaced = "NxN"
            } else if stem.unicodeScalars.count >= 12,
                      stem.contains(where: { ($0.isASCII && $0.isUppercase) || ($0.isASCII && $0.isNumber) }) {
                replaced = "X"
            } else {
                replaced = String(stem)
            }
            return replaced + tail
        }.joined(separator: "/")
    }

    private static func isDimensions(_ s: Substring, maxDigits: Int, minDigits: Int) -> Bool {
        let parts = s.split(separator: "x", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return parts.allSatisfy { part in
            part.count >= minDigits && part.count <= maxDigits && part.allSatisfy { $0.isASCII && $0.isNumber }
        }
    }
}
