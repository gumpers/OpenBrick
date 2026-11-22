import Foundation
import StillMedia
@testable import StillTunnelCore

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

/// Seeded generator, so a fuzz failure can be replayed.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

func bytes(hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var it = hex.filter { !$0.isWhitespace }.makeIterator()
    while let a = it.next(), let b = it.next() { out.append(UInt8(String([a, b]), radix: 16)!) }
    return out
}

func query(_ name: String, _ type: DNSRecordType = .a, id: UInt16 = 0x1234, edns: DNSEDNS? = nil) -> [UInt8] {
    DNSQuery.build(id: id, name: DNSName(name)!, type: type, edns: edns)
}

func makeResponder(clock: ManualClock = ManualClock(), maxEntries: Int = 2_048,
                   policy: ResolverPolicy = ResolverPolicy(),
                   ipv6: IPv6AnswerPolicy = .synthesize) -> TunnelDNSResponder {
    TunnelDNSResponder(policy: policy,
                       pool: SyntheticAddressPool(configuration: .init(maxEntries: maxEntries), clock: clock.mediaClock),
                       ipv6Answers: ipv6)
}

extension DNSResponderAction {
    var replyBytes: [UInt8]? {
        if case .reply(let b) = self { return b }
        return nil
    }

    var reply: DNSMessage? { replyBytes.flatMap { try? DNSMessage(parsing: $0) } }

    var isDrop: Bool {
        if case .drop = self { return true }
        return false
    }
}
