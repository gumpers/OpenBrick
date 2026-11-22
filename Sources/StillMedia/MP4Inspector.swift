import Foundation

/// What a video body is, judged by its top-level boxes (`mp4_kind`).
public enum MP4Kind: String, Sendable {
    /// ftyp+moov with no media (fMP4 header; no frames on its own).
    case initSegment = "init"
    /// moof/mdat fragment; needs the matching init to decode.
    case segment
    /// Self-contained file (moov + mdat).
    case full
    /// MPEG-TS segment (self-contained).
    case ts
    /// Not recognised.
    case other
}

/// Port of the MP4 helpers in `checkpoint/media.py`. Reads box headers only;
/// never copies media except `header`, which returns a prefix slice.
public enum MP4Inspector {
    /// Largest progressive-MP4 header (ftyp..moov) kept to decode later
    /// byte ranges. Same cap as Python's `HEADER_MAX_BYTES`.
    public static let headerMaxBytes = 4 * 1024 * 1024

    static let headerPrelude: Set<UInt32> = Set(["ftyp", "free", "skip", "wide", "uuid", "pdin"].map(fourCC))
    static let moov = fourCC("moov")
    static let mdat = fourCC("mdat")
    static let moof = fourCC("moof")
    static let styp = fourCC("styp")

    static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    /// `mp4_kind`.
    public static func kind(_ body: Data) -> MP4Kind {
        body.withUnsafeBytes { kind(bytes: $0) }
    }

    static func kind(bytes: UnsafeRawBufferPointer) -> MP4Kind {
        if bytes.count > 188, bytes[0] == 0x47, bytes[188] == 0x47 {
            return .ts
        }
        var boxes = Set<UInt32>()
        var off = 0
        for _ in 0..<64 {
            guard off + 8 <= bytes.count else { break }
            var size = readUInt(bytes, off, 4)
            let type = boxType(bytes, off)
            if size == 1, off + 16 <= bytes.count {
                size = readUInt(bytes, off + 8, 8)
            } else if size == 0 {
                size = UInt64(bytes.count - off)
            }
            if size < 8 { break }
            boxes.insert(type)
            guard size <= UInt64(bytes.count - off) else { break }  // next box is past the end
            off += Int(size)
        }
        if boxes.contains(moov) {
            return boxes.contains(mdat) || boxes.contains(moof) ? .full : .initSegment
        }
        if boxes.contains(moof) || (boxes.contains(mdat) && boxes.contains(styp)) {
            return .segment
        }
        return .other
    }

    /// `mp4_header`: the leading ftyp..moov bytes of a progressive
    /// (faststart) MP4, or nil. Returned only when every box before moov is
    /// metadata and moov is complete, so it never includes media data.
    public static func header(_ body: Data) -> Data? {
        body.withUnsafeBytes { bytes in
            headerLength(bytes: bytes).map { Data(bytes: bytes.baseAddress!, count: $0) }  // a copy, not a slice of `body`
        }
    }

    static func headerLength(bytes: UnsafeRawBufferPointer) -> Int? {
        var off = 0
        for _ in 0..<16 {
            guard off + 8 <= bytes.count else { return nil }
            var size = readUInt(bytes, off, 4)
            let type = boxType(bytes, off)
            if size == 1, off + 16 <= bytes.count {
                size = readUInt(bytes, off + 8, 8)
            }
            if size < 8 { return nil }
            if type == moov {
                let remaining = UInt64(bytes.count - off)
                guard size <= remaining else { return nil }
                let end = off + Int(size)
                guard end <= headerMaxBytes else { return nil }
                return end
            }
            guard headerPrelude.contains(type) else { return nil }
            guard size <= UInt64(bytes.count - off) else { return nil }
            off += Int(size)
        }
        return nil
    }

    /// `byte_range`: (start offset, total length) of a partial body, from a
    /// Content-Range header (206) or Instagram's `bytestart=` query (200).
    public static func byteRange(query: String, contentRange: String) -> (start: Int?, total: Int?) {
        if let r = parseContentRange(contentRange) {
            return r
        }
        // (?:^|&)bytestart=(\d+)
        for part in query.split(separator: "&", omittingEmptySubsequences: false) where part.hasPrefix("bytestart=") {
            let digits = part.dropFirst("bytestart=".count).prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty, let start = Int(digits) {
                return (start, nil)
            }
        }
        return (nil, nil)
    }

    /// bytes\s+(\d+)-(\d+)/(\d+|\*), searched anywhere in the header.
    private static func parseContentRange(_ header: String) -> (start: Int?, total: Int?)? {
        let chars = Array(header)
        var i = 0
        while i + 5 <= chars.count {
            defer { i += 1 }
            guard String(chars[i..<(i + 5)]) == "bytes" else { continue }
            var j = i + 5
            let wsStart = j
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            guard j > wsStart else { continue }
            guard let (start, afterStart) = digits(chars, j), afterStart < chars.count, chars[afterStart] == "-" else { continue }
            guard let (_, afterEnd) = digits(chars, afterStart + 1), afterEnd < chars.count, chars[afterEnd] == "/" else { continue }
            if let (total, _) = digits(chars, afterEnd + 1) {
                return (start, total)
            }
            if afterEnd + 1 < chars.count, chars[afterEnd + 1] == "*" {
                return (start, nil)
            }
        }
        return nil
    }

    private static func digits(_ chars: [Character], _ from: Int) -> (Int, Int)? {
        var j = from
        while j < chars.count, chars[j].isASCII, chars[j].isNumber { j += 1 }
        guard j > from, let value = Int(String(chars[from..<j])) else { return nil }
        return (value, j)
    }

    private static func readUInt(_ bytes: UnsafeRawBufferPointer, _ off: Int, _ width: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<width { v = (v << 8) | UInt64(bytes[off + i]) }
        return v
    }

    private static func boxType(_ bytes: UnsafeRawBufferPointer, _ off: Int) -> UInt32 {
        UInt32(readUInt(bytes, off + 4, 4))
    }
}
