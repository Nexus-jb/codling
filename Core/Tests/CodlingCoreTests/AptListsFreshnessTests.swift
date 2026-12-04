// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class AptListsFreshnessTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let sources = ["https://repo.chariz.com/", "https://havoc.app/"]

    func testNeverUpdated() {
        XCTAssertFalse(AptListsFreshness().isFresh(now: start, sources: sources))
    }

    func testFreshWithinTheWindow() {
        var lists = AptListsFreshness()
        lists.recordUpdate(at: start, sources: sources.reversed())
        XCTAssertTrue(lists.isFresh(now: start, sources: sources))
        XCTAssertTrue(lists.isFresh(now: start.addingTimeInterval(AptListsFreshness.window - 1), sources: sources))
        XCTAssertFalse(lists.isFresh(now: start.addingTimeInterval(AptListsFreshness.window), sources: sources))
        // A clock set back is not trusted.
        XCTAssertFalse(lists.isFresh(now: start.addingTimeInterval(-60), sources: sources))
    }

    func testSourcesChanged() {
        var lists = AptListsFreshness()
        lists.recordUpdate(at: start, sources: sources)
        XCTAssertFalse(lists.isFresh(now: start, sources: sources + ["https://repo.nexusjb.com/"]))
        XCTAssertFalse(lists.isFresh(now: start, sources: [sources[0]]))
    }

    func testInvalidate() {
        var lists = AptListsFreshness()
        lists.recordUpdate(at: start, sources: sources)
        lists.invalidate()
        XCTAssertFalse(lists.isFresh(now: start, sources: sources))
    }

    func testAptAnswers() {
        XCTAssertTrue(AptListsFreshness.mentionsMissingPackage("E: Unable to locate package com.example.new"))
        XCTAssertTrue(AptListsFreshness.mentionsMissingPackage("E: Version '1.2' for 'com.example.tweak' was not found"))
        XCTAssertTrue(AptListsFreshness.mentionsMissingPackage("E: Package 'x' has no installation candidate"))
        XCTAssertFalse(AptListsFreshness.mentionsMissingPackage("E: Unmet dependencies."))
        XCTAssertTrue(AptListsFreshness.mentionsFailedDownload(
            "E: Failed to fetch https://havoc.app/debs/x.deb  404  Not Found\nE: Unable to fetch some archives"))
        XCTAssertFalse(AptListsFreshness.mentionsFailedDownload("dpkg: error processing archive"))
    }

    func testUnknownDependency() {
        let older = """
            The following packages have unmet dependencies:
             com.example.tweak : Depends: com.example.lib (>= 2.0) but 1.0 is to be installed
            E: Unable to correct problems, you have held broken packages.
            """
        XCTAssertTrue(AptListsFreshness.mentionsUnknownDependency(older))
        XCTAssertTrue(AptListsFreshness.mentionsUnknownDependency("""
            The following packages have unmet dependencies:
             com.example.tweak : Depends: com.example.new but it is not installable
            """))
        // A conflict is no sign of lists out of date.
        XCTAssertFalse(AptListsFreshness.mentionsUnknownDependency("""
            The following packages have unmet dependencies:
             com.example.tweak : Conflicts: com.example.other but 1.0 is installed
            """))
        XCTAssertFalse(AptListsFreshness.mentionsUnknownDependency("E: dpkg was interrupted"))
    }

    // apt's lists know an older version than Codling's index.
    func testInstallsOlder() {
        let plan = AptPlan.parse("""
            Inst com.example.tweak [1.0] (1.2 Example Repo:./ [iphoneos-arm64]) []
            Inst com.example.lib (2.0 Example Repo:./ [iphoneos-arm64])
            Conf com.example.lib (2.0 Example Repo:./ [iphoneos-arm64])
            Conf com.example.tweak (1.2 Example Repo:./ [iphoneos-arm64])
            """)
        XCTAssertTrue(AptListsFreshness.installsOlder(plan, than: ["com.example.tweak": "1.3"]))
        XCTAssertTrue(AptListsFreshness.installsOlder(plan, than: ["com.example.tweak": "1:1.0"]))
        XCTAssertFalse(AptListsFreshness.installsOlder(plan, than: ["com.example.tweak": "1.2"]))
        XCTAssertFalse(AptListsFreshness.installsOlder(plan, than: ["com.example.tweak": "1.1"]))
        // Only the packages Codling's index was asked about count.
        XCTAssertFalse(AptListsFreshness.installsOlder(plan, than: [:]))
        XCTAssertFalse(AptListsFreshness.installsOlder(plan, than: ["com.example.other": "9.0"]))
    }

    // A server that cannot be reached or trusted is no sign of lists out of
    // date.
    func testConnectionFailure() {
        XCTAssertTrue(AptListsFreshness.mentionsConnectionFailure(
            "E: Failed to fetch https://repo.example/debs/a.deb  Could not connect to repo.example:443 (192.0.2.1), connection timed out"))
        XCTAssertTrue(AptListsFreshness.mentionsConnectionFailure(
            "E: Failed to fetch https://repo.example/debs/a.deb  Temporary failure resolving 'repo.example'"))
        XCTAssertTrue(AptListsFreshness.mentionsConnectionFailure(
            "E: Failed to fetch https://repo.example/./a.deb  Certificate verification failed: The certificate is NOT trusted. "
                + "The certificate issuer is unknown.  Could not handshake: Error in the certificate verification. [IP: 192.0.2.1 443]"))
        XCTAssertFalse(AptListsFreshness.mentionsConnectionFailure(
            "E: Failed to fetch https://havoc.app/debs/x.deb  404  Not Found\nE: Unable to fetch some archives"))
        XCTAssertFalse(AptListsFreshness.mentionsConnectionFailure(
            "E: Failed to fetch https://repo.example/debs/a.deb  Hash Sum mismatch"))
    }
}
