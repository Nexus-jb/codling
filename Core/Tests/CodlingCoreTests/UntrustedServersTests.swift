// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class UntrustedServersTests: XCTestCase {
    // As apt-get install -y -q --download-only printed it on a device.
    private let output = """
        WARNING: The following packages cannot be authenticated!
          net.limneos.audiorecorderxs-rootless
        Authentication warning overridden.
        E: Failed to fetch https://limneos.net/repo/./net.limneos.audiorecorderxs-rootless_5.2-18_iphoneos-arm64.deb  Certificate verification failed: The certificate is NOT trusted. The certificate issuer is unknown.  Could not handshake: Error in the certificate verification. [IP: 192.0.2.1 443]
        E: Some files failed to download
        """

    func testRefusedAddresses() {
        XCTAssertEqual(UntrustedServers.refusedAddresses(in: output),
                       ["https://limneos.net/repo/net.limneos.audiorecorderxs-rootless_5.2-18_iphoneos-arm64.deb"])
    }

    func testOtherFailuresAreLeftOut() {
        XCTAssertTrue(UntrustedServers.refusedAddresses(
            in: "E: Failed to fetch https://repo.example/debs/a.deb  404  Not Found [IP: 192.0.2.1 443]").isEmpty)
        XCTAssertTrue(UntrustedServers.refusedAddresses(
            in: "E: Failed to fetch https://repo.example/debs/a.deb  Could not connect to repo.example:443 (192.0.2.1), connection timed out").isEmpty)
        XCTAssertTrue(UntrustedServers.refusedAddresses(in: "").isEmpty)
    }

    // The address Codling resolves from the source's index compares equal to
    // apt's.
    func testTheIndexAddressMatches() {
        let base = URL(string: "https://limneos.net/repo/")
        let resolved = DepictionURL.web("./net.limneos.audiorecorderxs-rootless_5.2-18_iphoneos-arm64.deb", base: base)
        XCTAssertEqual(resolved.map { UntrustedServers.address($0.absoluteString) },
                       "https://limneos.net/repo/net.limneos.audiorecorderxs-rootless_5.2-18_iphoneos-arm64.deb")
        XCTAssertEqual(UntrustedServers.address("https://Repo.Example/./pool/a%2Bb_1%3a2.0_iphoneos-arm64.deb"),
                       "https://repo.example/pool/a+b_1:2.0_iphoneos-arm64.deb")
        XCTAssertEqual(UntrustedServers.address("https://repo.example/pool/A.deb"), "https://repo.example/pool/A.deb")
    }
}
