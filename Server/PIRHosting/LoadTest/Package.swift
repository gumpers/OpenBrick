// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "pir-loadtest", dependencies: [
  .package(name: "pir-service-example", path: "../../../Vendor/ApplePIR"),
  .package(url: "https://github.com/swift-server/async-http-client.git", exact: "1.28.0"),
  .package(url: "https://github.com/hummingbird-project/hummingbird", exact: "2.16.0"),
  .package(url: "https://github.com/apple/swift-nio.git", exact: "2.86.2"),
  .package(url: "https://github.com/apple/swift-http-types.git", exact: "1.4.0"),
  .package(url: "https://github.com/apple/swift-homomorphic-encryption", branch: "release/1.1"),
], targets: [.executableTarget(name: "pir-loadtest", dependencies: [
  .product(name: "PIRServiceTesting", package: "pir-service-example"),
  .product(name: "HummingbirdTesting", package: "hummingbird"),
  .product(name: "AsyncHTTPClient", package: "async-http-client"),
  .product(name: "NIOCore", package: "swift-nio"),
  .product(name: "HTTPTypes", package: "swift-http-types"),
  .product(name: "HomomorphicEncryption", package: "swift-homomorphic-encryption"),
  .product(name: "PrivateInformationRetrieval", package: "swift-homomorphic-encryption"),
  .product(name: "PrivacyPass", package: "pir-service-example"),
])])
