import Foundation
import ExtensionFoundation
import NetworkExtension
import os

/// Refuses startup unless the bundled artifact is valid and no readable saved setting
/// contradicts it. This is a genuine provider entry point, not a simulated native filter.
@main
final class StillURLFilterControlProvider: NEURLFilterControlProvider {
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "StillURLFilter", category: "control-provider")

    required init() {}

    func start() async throws {
        log.notice("start requested")
        _ = try await checkedArtifact()
        log.notice("start succeeded")
    }

    func stop(reason: NEProviderStopReason) async throws {
        log.notice("stop reason=\(reason.rawValue, privacy: .public)")
        // No browsing state, resources or background connections to release.
    }

    func fetchPrefilter(existingPrefilterTag: String?) async throws -> NEURLFilterPrefilter? {
        let artifact = try await checkedArtifact()
        guard existingPrefilterTag != artifact.manifest.sha256 else {
            log.notice("fetchPrefilter: existing tag current")
            return nil
        }
        log.notice("fetchPrefilter: returning \(artifact.bytes.count, privacy: .public) bytes")
        // Large filters go through a temporary file, as Apple recommends for anything not small.
        let data: NEURLFilterPrefilter.PrefilterData
        if artifact.bytes.count <= 64 * 1024 {
            data = .smallFilter(artifact.bytes)
        } else {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("prefilter-\(artifact.manifest.sha256).bin")
            try artifact.bytes.write(to: file, options: .atomic)
            data = .temporaryFilepath(file)
        }
        return NEURLFilterPrefilter(
            data: data,
            tag: artifact.manifest.sha256,
            bitCount: artifact.manifest.bitCount,
            hashCount: artifact.manifest.hashCount,
            murmurSeed: artifact.manifest.murmurSeed
        )
    }

    private func checkedArtifact() async throws -> URLPrefilterArtifact {
        let artifact: URLPrefilterArtifact
        do { artifact = try URLPrefilterArtifact.load() } catch {
            log.error("artifact load failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        if artifact.isExpired() {
            log.error("bundled list expired \(artifact.manifest.expiresAt, privacy: .public); still serving it so blocking continues")
        }
        // Reading saved preferences is best effort from extension context. It never
        // enables or saves a filter, and the token value is never logged.
        var provider: String?
        var server: URL?
        var issuer: URL?
        do {
            let manager = NEURLFilterManager.shared
            try await manager.loadFromPreferences()
            provider = manager.controlProviderBundleIdentifier
            server = manager.pirServerURL
            issuer = manager.pirPrivacyPassIssuerURL
            log.notice("""
                preferences readable: enabled=\(manager.isEnabled, privacy: .public) \
                provider=\(provider ?? "nil", privacy: .public) server=\(server?.absoluteString ?? "nil", privacy: .public) \
                appBundle=\(manager.appBundleIdentifier ?? "nil", privacy: .public) \
                tokenVisible=\(manager.pirAuthenticationToken?.isEmpty == false, privacy: .public)
                """)
        } catch {
            let ns = error as NSError
            log.notice("preferences not readable here: \(ns.domain, privacy: .public)/\(ns.code, privacy: .public)")
        }
        if let problem = URLFilterPairing.problem(manifest: artifact.manifest, ownIdentifier: Bundle.main.bundleIdentifier,
                                                  savedControlProvider: provider, savedServerURL: server, savedIssuerURL: issuer) {
            log.error("refusing start: \(problem, privacy: .public)")
            throw URLArtifactError.missingPIRConfiguration
        }
        return artifact
    }
}
