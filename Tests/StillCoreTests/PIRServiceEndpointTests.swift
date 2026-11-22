import XCTest
@testable import StillCore

final class PIRServiceEndpointTests: XCTestCase {
    func testDevelopmentHostsAndProductionGate() {
        for host in ["my-mac.local", "localhost", "127.0.0.1", "[::1]", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.2", "100.64.0.0", "100.64.0.22", "100.127.255.255"] {
            let url = URL(string: "http://\(host):8080")!
            XCTAssertTrue(PIRServiceEndpoint.isAllowed(url, allowDevelopmentHTTP: true), host)
            XCTAssertFalse(PIRServiceEndpoint.isAllowed(url), host)
        }
        for host in ["example.com", "local", "local.example.com", "host.local.example.com", "172.15.255.255", "172.32.0.0", "100.63.255.255", "100.128.0.0", "192.169.1.1", "8.8.8.8", "169.254.1.1", "127.0.0.2", "10.999.0.1", "010.0.0.1"] {
            XCTAssertFalse(PIRServiceEndpoint.isAllowed(URL(string: "http://\(host):8080")!, allowDevelopmentHTTP: true), host)
        }
        XCTAssertTrue(PIRServiceEndpoint.isAllowed(URL(string: "https://pir.example.com")!))
    }
    func testMalformedOrCredentialBearingEndpointsRejected() {
        for value in ["ftp://my-mac.local", "http://user:example@my-mac.local", "http://my-mac.local?token=example", "http://my-mac.local#fragment", "file:///tmp/pir"] {
            XCTAssertFalse(PIRServiceEndpoint.isAllowed(URL(string: value)!, allowDevelopmentHTTP: true), value)
        }
    }
}
