// SPDX-License-Identifier: Apache-2.0

import Foundation
import XCTest
@testable import CodlingCore

final class ReinstallTests: XCTestCase {
    private func offer(_ source: String, _ version: String, architecture: String = "iphoneos-arm64e",
                       tag: String? = nil) -> PackageSummary {
        PackageSummary(source: source, package: "com.opa334.choicy", version: version, tag: tag,
                       architecture: architecture)
    }

    func testTheVersionInstalled() {
        let offers = [offer("chariz", "1.6.0"), offer("roothide", "1.5.4")]
        XCTAssertEqual(Reinstall.offer(installed: "1.5.4", offers: offers, architecture: "iphoneos-arm64e")?.source,
                       "roothide")
        XCTAssertEqual(Reinstall.offer(installed: "0:1.5.4", offers: offers, architecture: "iphoneos-arm64e")?.source,
                       "roothide")
        XCTAssertNil(Reinstall.offer(installed: "1.5.3", offers: offers, architecture: "iphoneos-arm64e"))
        XCTAssertNil(Reinstall.offer(installed: "1.5.4", offers: [], architecture: "iphoneos-arm64e"))
    }

    func testAllArchitectures() {
        let offers = [offer("nexus", "1.0.0", architecture: "all")]
        XCTAssertNotNil(Reinstall.offer(installed: "1.0.0", offers: offers, architecture: "iphoneos-arm64e"))
    }

    func testConvertedAndPaid() {
        // A rootless build on RootHide must be converted first.
        let rootless = [offer("chariz", "1.0", architecture: "iphoneos-arm64")]
        XCTAssertNil(Reinstall.offer(installed: "1.0", offers: rootless, architecture: "iphoneos-arm64e"))
        XCTAssertNotNil(Reinstall.offer(installed: "1.0", offers: rootless, architecture: "iphoneos-arm64"))
        // A paid package needs its checked download.
        let paid = [offer("havoc", "2.0", tag: "purpose::extension, cydia::commercial")]
        XCTAssertNil(Reinstall.offer(installed: "2.0", offers: paid, architecture: "iphoneos-arm64e"))
    }

    func testHelperArgument() {
        XCTAssertEqual(PackageOperation.reinstall("com.opa334.choicy").helperArgument, "=com.opa334.choicy")
        XCTAssertTrue(PackageOperation.reinstall("com.opa334.choicy").isValid)
        XCTAssertFalse(PackageOperation.reinstall("../x").isValid)
    }
}
