import Foundation
import Darwin
import dnssd
import StillTunnelCore

/// Builds the plain DNS response a `DNSServiceQueryRecord` answer amounts to,
/// so it goes through `DNSForwardingValidator` like any upstream bytes:
/// CNAME chains to synthesized names and stray records still fail closed.
enum DNSResponseBuilder {
    struct Record: Equatable {
        var name: String
        var type: UInt16
        var ttl: UInt32
        var data: [UInt8]
    }

    static func encode(name: String) -> [UInt8]? {
        var out: [UInt8] = []
        let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
        for label in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
            let bytes = Array(label.utf8)
            guard !bytes.isEmpty, bytes.count <= 63 else { return nil }
            out.append(UInt8(bytes.count)); out += bytes
        }
        out.append(0)
        return out.count <= 255 ? out : nil
    }

    /// A response to `query` (raw bytes from `DNSForwarder`) with these answers.
    static func response(to query: [UInt8], rcode: UInt8, answers: [Record]) -> [UInt8]? {
        guard let message = try? DNSMessage(parsing: query), let question = message.questions.first,
              let qname = encode(name: question.name.description) else { return nil }
        var out: [UInt8] = [query[0], query[1]]
        let rd: UInt8 = message.header.recursionDesired ? 0x01 : 0
        out += [0x80 | rd, 0x80 | (rcode & 0x0F)]  // QR, RD as asked; RA
        out += [0, 1]
        out += [UInt8(answers.count >> 8), UInt8(truncatingIfNeeded: answers.count), 0, 0, 0, 0]
        out += qname
        out += [UInt8(question.type.rawValue >> 8), UInt8(truncatingIfNeeded: question.type.rawValue), 0, 1]
        for record in answers {
            guard let owner = encode(name: record.name), record.data.count <= UInt16.max else { return nil }
            out += owner
            out += [UInt8(record.type >> 8), UInt8(truncatingIfNeeded: record.type), 0, 1]
            out += [UInt8(record.ttl >> 24), UInt8(truncatingIfNeeded: record.ttl >> 16),
                    UInt8(truncatingIfNeeded: record.ttl >> 8), UInt8(truncatingIfNeeded: record.ttl)]
            out += [UInt8(record.data.count >> 8), UInt8(truncatingIfNeeded: record.data.count)]
            out += record.data
        }
        return out.count <= DNSForwardingValidator.maximumDatagram ? out : nil
    }

    /// CNAME rdata from mDNSResponder is an uncompressed name; re-encode it
    /// so the validator can parse it with the rest of the message.
    static func decodeName(_ rdata: [UInt8]) -> String? {
        var labels: [String] = []
        var i = 0
        while i < rdata.count {
            let length = Int(rdata[i]); i += 1
            if length == 0 { return labels.joined(separator: ".") }
            guard length <= 63, i + length <= rdata.count,
                  let label = String(bytes: rdata[i..<(i + length)], encoding: .utf8) else { return nil }
            labels.append(label); i += length
        }
        return nil
    }
}

/// S1b candidate `scopedDNSService`: asks mDNSResponder for one record type,
/// scoped to a physical interface index, with CNAME intermediates.
final class ScopedDNSServiceTransport: DNSUpstreamTransport, @unchecked Sendable {
    let interfaceIndex: UInt32
    private let queue: DispatchQueue
    private let timeout: TimeInterval

    init?(interfaceIndex: UInt32, timeout: TimeInterval = 2,
          queue: DispatchQueue = DispatchQueue(label: "still.dns-service")) {
        guard interfaceIndex != 0, timeout > 0, timeout <= 10 else { return nil }
        self.interfaceIndex = interfaceIndex
        self.timeout = timeout
        self.queue = queue
    }

    private final class Pending {
        let query: [UInt8]
        let completion: (Result<[UInt8], Error>) -> Void
        var records: [DNSResponseBuilder.Record] = []
        var ref: DNSServiceRef?
        var done = false
        init(query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void) {
            self.query = query; self.completion = completion
        }
    }

    func send(_ query: [UInt8], completion: @escaping (Result<[UInt8], Error>) -> Void) {
        guard let message = try? DNSMessage(parsing: query), let question = message.questions.first else {
            completion(.failure(DNSForwardingResult.malformedUpstreamResponse)); return
        }
        let pending = Pending(query: query, completion: completion)
        let context = Unmanaged.passRetained(pending).toOpaque()
        queue.async {
            var ref: DNSServiceRef?
            let flags = DNSServiceFlags(kDNSServiceFlagsReturnIntermediates | kDNSServiceFlagsTimeout)
            let error = DNSServiceQueryRecord(&ref, flags, self.interfaceIndex, question.name.description,
                                              question.type.rawValue, UInt16(kDNSServiceClass_IN),
                                              scopedQueryCallback, context)
            guard error == DNSServiceErrorType(kDNSServiceErr_NoError), let ref else {
                Self.finish(pending, result: .failure(DNSForwardingResult.upstreamFailed)); return
            }
            pending.ref = ref
            DNSServiceSetDispatchQueue(ref, self.queue)
            // Holds `pending` strongly, so it is safe after the context is released.
            self.queue.asyncAfter(deadline: .now() + self.timeout) {
                Self.finish(pending, result: pending.records.isEmpty ? .failure(DNSForwardingResult.upstreamFailed) : nil)
            }
        }
    }

    /// Completes once: with `result`, or (nil) with whatever was collected.
    /// Releases the context retain taken in `send` exactly once. Runs on `queue`.
    private static func finish(_ pending: Pending, result: Result<[UInt8], Error>?) {
        guard !pending.done else { return }
        pending.done = true
        if let ref = pending.ref { DNSServiceRefDeallocate(ref) }
        let final: Result<[UInt8], Error>
        if let result {
            final = result
        } else if let bytes = DNSResponseBuilder.response(to: pending.query, rcode: 0, answers: pending.records) {
            final = .success(bytes)
        } else {
            final = .failure(DNSForwardingResult.responseTooLarge)
        }
        pending.completion(final)
        Unmanaged.passUnretained(pending).release()
    }

    fileprivate static func received(_ context: UnsafeMutableRawPointer, flags: DNSServiceFlags, error: DNSServiceErrorType,
                                     name: String?, type: UInt16, ttl: UInt32, data: [UInt8]) {
        let pending = Unmanaged<Pending>.fromOpaque(context).takeUnretainedValue()
        guard !pending.done else { return }
        switch error {
        case DNSServiceErrorType(kDNSServiceErr_NoError):
            break
        case DNSServiceErrorType(kDNSServiceErr_NoSuchRecord):
            // Negative answer for this type. NODATA unless something arrives.
            if flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 { finish(pending, result: nil) }
            return
        case DNSServiceErrorType(kDNSServiceErr_NoSuchName):
            finish(pending, result: DNSResponseBuilder.response(to: pending.query, rcode: 3, answers: []).map { .success($0) }
                   ?? .failure(DNSForwardingResult.upstreamFailed))
            return
        default:
            finish(pending, result: .failure(DNSForwardingResult.upstreamFailed))
            return
        }
        guard flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let name else { return }
        var rdata = data
        if type == DNSRecordType.cname.rawValue {
            guard let target = DNSResponseBuilder.decodeName(data), let encoded = DNSResponseBuilder.encode(name: target) else {
                finish(pending, result: .failure(DNSForwardingResult.malformedUpstreamResponse)); return
            }
            rdata = encoded
        }
        pending.records.append(.init(name: name, type: type, ttl: ttl, data: rdata))
        // An address record for the queried type ends the chain.
        if type != DNSRecordType.cname.rawValue && flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 {
            finish(pending, result: nil)
        }
    }
}

private func scopedQueryCallback(_ ref: DNSServiceRef?, _ flags: DNSServiceFlags, _ interface: UInt32,
                                 _ error: DNSServiceErrorType, _ name: UnsafePointer<CChar>?, _ type: UInt16,
                                 _ rrclass: UInt16, _ length: UInt16, _ rdata: UnsafeRawPointer?, _ ttl: UInt32,
                                 _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let bytes = rdata.map { Array(UnsafeRawBufferPointer(start: $0, count: Int(length))) } ?? []
    ScopedDNSServiceTransport.received(context, flags: flags, error: error, name: name.map { String(cString: $0) },
                                       type: type, ttl: ttl, data: bytes)
}

/// The provider's own lookup of a media host through the ordinary system
/// resolver, as its upstream connection would do. A synthetic answer means
/// the provider's lookups loop back into its own resolver (S1b).
public enum SelfLookup {
    public static func resolve(_ host: String) -> (addresses: [String], error: String?, seconds: Double) {
        let started = DispatchTime.now()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, "443", &hints, &result)
        defer { if let result { freeaddrinfo(result) } }
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
        guard status == 0 else { return ([], String(cString: gai_strerror(status)), seconds) }
        var out: [String] = []
        var cursor = result
        while let info = cursor?.pointee {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if let addr = info.ai_addr,
               getnameinfo(addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let text = String(cString: buffer)
                if !out.contains(text) { out.append(text) }
            }
            cursor = info.ai_next
        }
        return (out, nil, seconds)
    }
}
