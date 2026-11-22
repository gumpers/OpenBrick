// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = []
var targets: [Target] = []

// StillCore and the apps need Apple frameworks (CryptoKit and friends), so
// they are only declared where those exist. That keeps
// `swift test --filter StillMediaTests` working on Linux (swift:6.2 image).
#if canImport(Darwin)
products += [
    .library(name: "StillCore", targets: ["StillCore"]),
    .library(name: "StillPacketTunnel", targets: ["StillPacketTunnel"]),
    .executable(name: "Still", targets: ["StillApp"]),
    .executable(name: "stillctl", targets: ["StillCLI"])
]
targets += [
    .target(name: "StillCore", resources: [.copy("CategoryData")]),
    .target(name: "StillPacketTunnel", dependencies: ["StillTunnelCore", "StillCertificates", "StillMedia"]),
    .testTarget(name: "StillPacketTunnelTests", dependencies: ["StillPacketTunnel", "StillTunnelCore", "StillCertificates", "StillMedia", "StillCore"]),
    .executableTarget(name: "StillApp", dependencies: ["StillCore"]),
    .executableTarget(name: "StillCLI", dependencies: ["StillCore"]),
    .testTarget(name: "StillCoreTests", dependencies: ["StillCore"])
]
#endif

// Portable media-filter decision logic for the packet tunnel. Foundation
// only; StillCore does not depend on it.
products.append(.library(name: "StillMedia", targets: ["StillMedia"]))
targets += [
    .target(name: "StillMedia", exclude: ["README.md"], swiftSettings: [.swiftLanguageMode(.v6)]),
    .testTarget(name: "StillMediaTests", dependencies: ["StillMedia"], swiftSettings: [.swiftLanguageMode(.v6)])
]

// Signed, versioned static data shared by the media tunnel and URL filter.
// The implementation is Foundation-only and deliberately declared outside
// the Darwin guard so the verifier and its tests run in the Linux CI image.
products.append(.library(name: "StillData", targets: ["StillData"]))
targets += [
    .target(name: "StillData", dependencies: ["StillMedia"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
    .testTarget(name: "StillDataTests", dependencies: ["StillData", "StillMedia"],
                swiftSettings: [.swiftLanguageMode(.v6)])
]

// Per-device CA, leaf certificates and the VPN profile that carries the CA.
// Foundation only, like StillMedia; it takes the permitted zones from
// StillMedia's InterceptionZones table.
products.append(.library(name: "StillCertificates", targets: ["StillCertificates"]))
targets += [
    .target(name: "StillCertificates", dependencies: ["StillMedia"], exclude: ["README.md"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
    .testTarget(name: "StillCertificatesTests", dependencies: ["StillCertificates", "StillMedia"],
                swiftSettings: [.swiftLanguageMode(.v6)])
]

// Portable logic of the packet tunnel provider: DNS, synthetic addresses,
// network settings plan, flow table and memory budget. Foundation only; the
// test target also checks it against StillCertificates' name constraints.
products.append(.library(name: "StillTunnelCore", targets: ["StillTunnelCore"]))
targets += [
    .target(name: "StillTunnelCore", dependencies: ["StillMedia"], exclude: ["README.md"],
            swiftSettings: [.swiftLanguageMode(.v6)]),
    .testTarget(name: "StillTunnelCoreTests", dependencies: ["StillTunnelCore", "StillMedia", "StillCertificates"],
                swiftSettings: [.swiftLanguageMode(.v6)])
]

let package = Package(
    name: "Still",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
