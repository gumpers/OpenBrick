import Foundation
import StillCore

@main struct StillCLI {
    static func main() async {
        do {
            var pack = try ListStore.bundled()
            let args = Array(CommandLine.arguments.dropFirst())
            if args.first == "update" {
                pack = try await ListUpdater().refresh(current: pack)
                let destination = URL(fileURLWithPath: args.count > 1 ? args[1] : "Artifacts/pack.json")
                try ListStore.save(pack, to: destination)
                print("Verified \(pack.index.count) category entries at \(pack.revision). Saved atomically."); return
            }
            if args.first == "dataset" {
                guard args.count >= 2 else { throw ListError.invalid("dataset OUTPUT [--policy FILE] [--server URL] [--issuer URL] [--valid-days N] [--fixtures]") }
                if let i = args.firstIndex(of: "--pack"), args.count > i + 1 {
                    let candidate = try ListStore.load(from: URL(fileURLWithPath: args[i + 1])); try ListStore.validateReplacement(candidate, current: pack); pack = candidate
                }
                var policy = Policy()
                if let i = args.firstIndex(of: "--policy"), args.count > i + 1 { policy = try JSONDecoder().decode(Policy.self, from: Data(contentsOf: URL(fileURLWithPath: args[i + 1]))) }
                if args.contains("--fixtures") {
                    pack.lists = ["adult": ["adult.fixture.test"], "malware": ["malware.fixture.test"], "gambling": ["gambling.fixture.test"]]
                }
                let server: URL
                if let i = args.firstIndex(of: "--server"), args.count > i + 1, let url = URL(string: args[i + 1]) { server = url }
                else { server = URL(string: "http://127.0.0.1:18780")! }
                var issuer: URL?
                if let i = args.firstIndex(of: "--issuer"), args.count > i + 1 {
                    guard let url = URL(string: args[i + 1]) else { throw ListError.invalid("Invalid --issuer URL") }
                    issuer = url
                }
                var validity = URLDataset.defaultValidity
                if let i = args.firstIndex(of: "--valid-days"), args.count > i + 1 {
                    guard let days = Int(args[i + 1]) else { throw ListError.invalid("Invalid --valid-days") }
                    validity = TimeInterval(days) * 86400
                }
                let dataset = try URLDataset(pack: pack, policy: policy)
                let bundleID: String
                if let i = args.firstIndex(of: "--bundle-id"), args.count > i + 1 { bundleID = args[i + 1] } else { bundleID = "dev.openbrick.still.phone-protection" }
                try dataset.write(to: URL(fileURLWithPath: args[1], isDirectory: true), serverURL: server, issuerURL: issuer, appBundleIdentifier: bundleID, validity: validity)
                print("Compiled \(dataset.keywords.count) matching Bloom/PIR rows; \(dataset.bloom.byteCount) Bloom bytes. Device protection has not been enabled."); return
            }
            if args.first == "benchmark" {
                let engine = PolicyEngine(index: pack.index), policy = Policy(), start = Date()
                for _ in 0..<50_000 { _ = engine.decide("unfamiliar.fixture.test", policy: policy) }
                print("\(pack.index.count) real category entries; 50,000 synthetic unknown-host decisions: \(Date().timeIntervalSince(start)) seconds"); return
            }
            if args.first == "serve" {
                let fixtures = args.contains("--fixtures")
                var entries = pack.index.entries
                if fixtures { entries[.adult, default: []].insert("adult.fixture.test"); entries[.malware, default: []].insert("malware.fixture.test") }
                let engine = PolicyEngine(index: DomainIndex(entries: entries))
                // Fixture hosts go to a local origin on this port, and CONNECT tunnels to the next one.
                var fixturePort: UInt16 = 19090
                if let position = args.firstIndex(of: "--fixture-port") {
                    // Without --fixtures the proxy forwards to the internet, so the flag would mislead.
                    guard fixtures else { throw ListError.invalid("--fixture-port needs --fixtures") }
                    guard args.count > position + 1, let value = UInt16(args[position + 1]), value > 1024, value < UInt16.max else { throw ListError.invalid("Use a fixture port between 1025 and 65534") }; fixturePort = value
                }
                let proxy = LoopbackProxy(fixturePort: fixtures ? fixturePort : nil) { engine.decide($0, policy: Policy()) }
                proxy.onState = { print($0); fflush(stdout) }
                // A listener that can't bind must not leave a process that looks like it's serving.
                proxy.onFailure = { error in fputs("Still: the local proxy failed (\(error)).\n", stderr); exit(1) }
                let port: UInt16
                if let position = args.firstIndex(of: "--port") {
                    guard args.count > position + 1, let value = UInt16(args[position + 1]), value == 0 || value > 1024 else { throw ListError.invalid("Use a local port between 1025 and 65535, or 0 for any free port") }; port = value
                } else { port = 18765 }
                try proxy.start(port: port); print("Still local proxy. No system settings changed. HTTPS host filtering only. Ctrl-C stops."); fflush(stdout)
                // Retain the proxy without blocking Network.framework's own queue.
                while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000_000); withExtendedLifetime(proxy) {} }
            } else if args.first == "check", args.count == 2 {
                let decision = PolicyEngine(index: pack.index).decide(args[1], policy: Policy())
                let data = try JSONEncoder().encode(decision); print(String(decoding: data, as: UTF8.self))
            } else { print("Still · \(pack.index.count) licensed category entries\nCommands: check HOST | serve [--fixtures [--fixture-port NUMBER]] [--port NUMBER] | update [OUTPUT] | benchmark\nNo browsing history is stored. serve changes no device settings.") }
        } catch { fputs("Still: \(error.localizedDescription)\n", stderr); exit(1) }
    }
}
