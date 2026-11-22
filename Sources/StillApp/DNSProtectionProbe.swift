import Foundation
import os
import SwiftUI
import StillCore
import Darwin

/// On-device observation of resolver selection and a tailnet canary. It cannot prove that AdGuard
/// or another destination filter evaluated a request, so a successful resolver and canary stay
/// unverified until a configured filter-owned canary exists. This probe answers three questions every
/// few minutes while Still is open:
///   (a) is the system resolver the tailnet resolver (or the PC itself)?
///   (b) does a MagicDNS name resolve, and how fast?
///   (c) does a public name resolve, and how fast?
/// Samples go to the App Group ring (`dns-probe.json`); a protection-drop marker is written to the
/// shared `protection-drops.json` ledger when the filter path is off or sustainedly unreachable.
///
/// The probe reads settings and performs two name lookups. It never changes DNS, VPN or any
/// device setting, and it records resolver addresses only, never the names other apps look up.
@MainActor final class DNSProtectionProbe: ObservableObject {
    struct LookupResult: Sendable, Equatable {
        var ok: Bool
        var ms: Double?
    }
    /// Resolves `host` within `timeout` seconds and reports success plus the wall-clock time taken.
    typealias Lookup = @Sendable (_ host: String, _ timeout: TimeInterval) async -> LookupResult
    /// Lists the system resolver addresses in OS order; `nil` when the list could not be read at all.
    typealias ResolverListing = @Sendable () -> [String]?

    @Published var status = "The DNS check hasn’t run yet."
    @Published var statusDetail = "It runs shortly after OpenBrick opens, then every 5 minutes while OpenBrick is open."
    @Published var latest: DNSProbeSample?
    @Published var verdict: DNSProtectionVerdict = .unknown
    /// The most recent DNS protection-drop marker in the shared ledger, if any.
    @Published var lastDrop: ProtectionDropEvent?
    @Published var busy = false
    /// False after a run in which the resolver list could not be read (libresolv unavailable).
    @Published private(set) var resolversReadable = true

    private(set) var log = DNSProbeLog()
    private var lastRun: Date?
    private let lookup: Lookup
    private let listResolvers: ResolverListing
    private let directory: URL?

    nonisolated static let lookupTimeout: TimeInterval = 5
    /// Minimum spacing between two DNS protection-drop markers.
    nonisolated static let dropSpacing: TimeInterval = 600

    init(directory: URL? = DNSProtectionProbe.stateDirectory,
         lookup: @escaping Lookup = DNSLookup.timed,
         resolvers: @escaping ResolverListing = SystemResolvers.list) {
        self.directory = directory
        self.lookup = lookup
        self.listResolvers = resolvers
        if let url = directory?.appendingPathComponent(DNSProbeLog.fileName),
           let data = try? Data(contentsOf: url), let saved = try? DNSProbeLog.decode(data) {
            log = saved
            latest = saved.latest
            verdict = saved.verdict
            if let sample = saved.latest {
                resolversReadable = !sample.resolvers.isEmpty || sample.resolverIsFilter
                applyCopy(for: sample, stale: true)
            }
        }
        reloadLastDrop()
    }

    // MARK: - Running

    /// Probe at most once per `interval` seconds; the first call after launch always runs.
    func runIfDue(interval: TimeInterval) async {
        if let lastRun, Date().timeIntervalSince(lastRun) < interval { return }
        await run()
    }

    /// Take one sample now, persist it, update the readout, and record a drop marker if warranted.
    func run() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        lastRun = Date()
        let listed = listResolvers()
        resolversReadable = listed != nil
        let resolvers = listed ?? []
        async let tailnet = lookup(FilterDNS.tailnetCanary, Self.lookupTimeout)
        async let publicName = lookup(FilterDNS.publicCanary, Self.lookupTimeout)
        let (tailnetResult, publicResult) = await (tailnet, publicName)
        let sample = DNSProbeSample(resolverIsFilter: FilterDNS.isFilter(resolvers: resolvers), resolvers: resolvers,
                                    tailnetMs: tailnetResult.ms, publicMs: publicResult.ms,
                                    tailnetOK: tailnetResult.ok, publicOK: publicResult.ok)
        log = log.appending(sample)
        persistLog()
        latest = sample
        verdict = log.verdict
        applyCopy(for: sample, stale: false)
        recordDropIfNeeded(for: sample)
    }

    // MARK: - Copy

    private static func ms(_ value: Double?) -> String {
        guard let value else { return "failed" }
        return "\(Int(value.rounded())) ms"
    }

    private func applyCopy(for sample: DNSProbeSample, stale: Bool) {
        let when = stale ? "Last checked \(sample.at.formatted(date: .abbreviated, time: .shortened))." : "Checked \(sample.at.formatted(date: .omitted, time: .shortened))."
        let publicLine = sample.publicOK ? "Public lookup \(Self.ms(sample.publicMs))." : "The public lookup failed too, so the network itself may be down."
        switch DNSProtectionVerdict.verdict(for: sample) {
        case .active:
            status = "DNS reaches the filter. Its lookup took \(Self.ms(sample.tailnetMs))."
            statusDetail = "A name the filter owns resolved. \(publicLine) \(when)"
        case .resolverNotFilter:
            status = "DNS isn’t going through the filter. Tailscale DNS may be off."
            statusDetail = "The first system resolver is \(sample.resolvers.first ?? "unknown"), not the tailnet resolver. Turn Tailscale on and check its DNS setting. \(publicLine) \(when)"
        case .tailnetUnreachable:
            status = "OpenBrick can’t reach the filter’s DNS, so it’s unverified."
            statusDetail = "The resolver is right, but \(FilterDNS.tailnetCanary) didn’t resolve within \(Int(Self.lookupTimeout)) s. The PC or the tunnel may be down. \(publicLine) \(when)"
        case .unknown:
            if resolversReadable {
                status = "The system resolver list is empty, so DNS is unverified."
                statusDetail = "No nameserver is set right now. Tailnet lookup \(sample.tailnetOK ? Self.ms(sample.tailnetMs) : "failed"). \(publicLine) \(when)"
            } else {
                status = "OpenBrick couldn’t read the system resolvers, so DNS is unverified."
                statusDetail = "OpenBrick couldn’t read this device’s resolver list, so it can’t confirm DNS reaches the filter. Tailnet lookup \(sample.tailnetOK ? Self.ms(sample.tailnetMs) : "failed"). \(publicLine) \(when)"
            }
        }
    }

    // MARK: - Protection-drop ledger

    private func recordDropIfNeeded(for sample: DNSProbeSample) {
        let sustainedFailure = log.consecutiveTailnetFailures >= DNSProbeLog.dropThreshold
        guard verdict == .resolverNotFilter || sustainedFailure else { return }
        guard let url = directory?.appendingPathComponent(ProtectionDropLog.fileName) else { return }
        // An existing log that can't be read is left alone rather than replaced (AppGroupLog).
        guard case let .contents(existing) = AppGroupLog.existing(at: url, empty: [ProtectionDropEvent](), decode: ProtectionDropLog.decode) else {
            Logger(subsystem: "OpenBrick", category: "dns-probe").error("protection drop log unreadable; not overwriting it")
            return
        }
        if let previous = existing.last(where: { $0.kind == .dnsProtectionDropped }),
           Date().timeIntervalSince(previous.at) < Self.dropSpacing {
            lastDrop = previous
            return
        }
        let detail: String
        if verdict == .resolverNotFilter {
            detail = "DNS probe: first system resolver \(sample.resolvers.first ?? "unknown") is not the filter; Tailscale DNS may be off."
        } else {
            detail = "DNS probe: \(FilterDNS.tailnetCanary) failed to resolve for \(log.consecutiveTailnetFailures) consecutive checks; filter DNS unreachable."
        }
        let event = ProtectionDropEvent(kind: .dnsProtectionDropped, detail: detail)
        let next = ProtectionDropLog.appending(event, to: existing)
        if let data = try? ProtectionDropLog.encode(next), let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            lastDrop = event
        }
    }

    /// Re-read the newest DNS drop marker from the shared ledger.
    func reloadLastDrop() {
        guard let url = directory?.appendingPathComponent(ProtectionDropLog.fileName),
              let data = try? Data(contentsOf: url), let events = try? ProtectionDropLog.decode(data) else {
            lastDrop = nil
            return
        }
        lastDrop = events.filter { $0.kind == .dnsProtectionDropped }.max { $0.at < $1.at }
    }

    // MARK: - Storage

    private func persistLog() {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try DNSProbeLog.encode(log).write(to: directory.appendingPathComponent(DNSProbeLog.fileName), options: .atomic)
        } catch {
            // The in-memory readout still works; history just won't survive relaunch.
        }
    }

    /// Same lookup as `AppModel`: explicit `--state-directory`, then the App Group, then Application Support.
    nonisolated static var stateDirectory: URL? {
        if let index = CommandLine.arguments.firstIndex(of: "--state-directory"), CommandLine.arguments.count > index + 1 {
            return URL(fileURLWithPath: CommandLine.arguments[index + 1], isDirectory: true)
        }
        if let group = Bundle.main.object(forInfoDictionaryKey: "StillAppGroupIdentifier") as? String,
           let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            return directory
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Still", isDirectory: true)
    }
}

// MARK: - System resolver list (libresolv)

/// Reads the nameserver list through libresolv's `res_9_ninit` / `res_9_getservers`. The SDK does
/// not expose `<resolv.h>` to Swift without a bridging header, so the library is opened with `dlopen`
/// and its `res_state` is treated as an opaque, over-allocated buffer. `res_9_getservers` copies
/// each server into a 128-byte `res_sockaddr_union`, whose family byte and address fields sit at
/// the standard `sockaddr_in` / `sockaddr_in6` offsets. Verified against the macOS and iOS 27 SDKs:
/// `sizeof(struct __res_state) == 552`, `sizeof(union res_sockaddr_union) == 128`, `MAXNS == 3`.
enum SystemResolvers {
    private typealias NInit = @convention(c) (UnsafeMutableRawPointer) -> Int32
    private typealias GetServers = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int32) -> Int32
    private typealias NDestroy = @convention(c) (UnsafeMutableRawPointer) -> Void

    private static let stateBytes = 4096      // comfortably above sizeof(struct __res_state)
    private static let unionBytes = 128       // sizeof(union res_sockaddr_union)
    private static let maxServers = 3         // MAXNS

    /// Returns the resolver addresses in OS order, or `nil` when libresolv or its symbols are unavailable.
    static let list: @Sendable () -> [String]? = {
        guard let handle = dlopen("/usr/lib/libresolv.9.dylib", RTLD_NOW) ?? dlopen("libresolv.dylib", RTLD_NOW),
              let initSymbol = dlsym(handle, "res_9_ninit"),
              let serversSymbol = dlsym(handle, "res_9_getservers"),
              let destroySymbol = dlsym(handle, "res_9_ndestroy") else { return nil }
        let ninit = unsafeBitCast(initSymbol, to: NInit.self)
        let getServers = unsafeBitCast(serversSymbol, to: GetServers.self)
        let ndestroy = unsafeBitCast(destroySymbol, to: NDestroy.self)

        let state = UnsafeMutableRawPointer.allocate(byteCount: stateBytes, alignment: 16)
        state.initializeMemory(as: UInt8.self, repeating: 0, count: stateBytes)
        defer { state.deallocate() }
        guard ninit(state) == 0 else { return nil }
        defer { ndestroy(state) }

        let servers = UnsafeMutableRawPointer.allocate(byteCount: unionBytes * maxServers, alignment: 16)
        servers.initializeMemory(as: UInt8.self, repeating: 0, count: unionBytes * maxServers)
        defer { servers.deallocate() }
        let count = Int(getServers(state, servers, Int32(maxServers)))
        guard count > 0 else { return [] }

        var addresses: [String] = []
        for index in 0..<min(count, maxServers) {
            let entry = servers + index * unionBytes
            let family = Int32(entry.load(fromByteOffset: 1, as: UInt8.self)) // sa_family
            var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if family == AF_INET {
                var address = entry.load(fromByteOffset: 4, as: in_addr.self)   // sockaddr_in.sin_addr
                if inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil { addresses.append(String(cString: text)) }
            } else if family == AF_INET6 {
                var address = entry.load(fromByteOffset: 8, as: in6_addr.self)  // sockaddr_in6.sin6_addr
                if inet_ntop(AF_INET6, &address, &text, socklen_t(text.count)) != nil { addresses.append(String(cString: text)) }
            }
        }
        return addresses
    }
}

// MARK: - Timed lookup (getaddrinfo)

/// Times a blocking `getaddrinfo` on a GCD worker thread and races it against a timeout, so the
/// main actor and the Swift cooperative pool are never blocked. A lookup that outlives the timeout
/// finishes quietly on its worker thread; its late result is discarded.
enum DNSLookup {
    private final class OnceResume: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<DNSProtectionProbe.LookupResult, Never>?
        init(_ continuation: CheckedContinuation<DNSProtectionProbe.LookupResult, Never>) { self.continuation = continuation }
        func resume(_ result: DNSProtectionProbe.LookupResult) {
            lock.lock(); let pending = continuation; continuation = nil; lock.unlock()
            pending?.resume(returning: result)
        }
    }

    static let timed: DNSProtectionProbe.Lookup = { host, timeout in
        await withCheckedContinuation { (continuation: CheckedContinuation<DNSProtectionProbe.LookupResult, Never>) in
            let once = OnceResume(continuation)
            DispatchQueue.global(qos: .utility).async {
                let start = DispatchTime.now()
                var hints = addrinfo()
                hints.ai_socktype = SOCK_STREAM
                var results: UnsafeMutablePointer<addrinfo>?
                let code = getaddrinfo(host, nil, &hints, &results)
                if let results { freeaddrinfo(results) }
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
                once.resume(DNSProtectionProbe.LookupResult(ok: code == 0, ms: code == 0 ? elapsed : nil))
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                once.resume(DNSProtectionProbe.LookupResult(ok: false, ms: nil))
            }
        }
    }
}
