// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class AvailableUpdatesTests: XCTestCase {
    private func offer(_ source: String, _ package: String, _ version: String) -> PackageSummary {
        PackageSummary(source: source, package: package, version: version, name: package)
    }

    func testFindsNewerVersionsOnly() {
        let found = AvailableUpdates.find(
            installed: ["a": "1.0", "b": "2.0", "c": "1.0"],
            offers: [offer("s1", "a", "1.1"), offer("s1", "b", "2.0"), offer("s1", "c", "0.9"),
                     offer("s1", "d", "5.0")])
        XCTAssertEqual(found.map(\.package), ["a"])
    }

    func testTakesTheNewestOfferAndBreaksTiesByAddress() {
        let found = AvailableUpdates.find(
            installed: ["a": "1.0", "b": "1.0"],
            offers: [offer("https://z.example/", "a", "1.2"), offer("https://y.example/", "a", "1.3"),
                     offer("https://z.example/", "b", "2.0"), offer("https://a.example/", "b", "2.0")])
        XCTAssertEqual(found.map(\.source), ["https://y.example/", "https://a.example/"])
        XCTAssertEqual(found.map(\.version), ["1.3", "2.0"])
    }

    // apt-cache policy on an iPad (8th generation) with Dopamine 3,
    // iPadOS 17.5.1, trimmed.
    private let policy = """
        Package files:
         100 /var/lib/dpkg/status
             release a=now
         500 http://apt.thebigboss.org/repofiles/cydia stable/main iphoneos-arm64 Packages
             release o=BigBoss,a=stable,n=stable,l=BigBoss,c=main,b=iphoneos-arm64
             origin apt.thebigboss.org
         500 https://repo.chariz.com ./ Packages
             release o=Chariz,a=stable,n=stable,l=Chariz,c=
             origin repo.chariz.com
        1001 https://apt.procurs.us 1900/main iphoneos-arm64 Packages
             release o=Procursus,a=stable,n=1900,l=Procursus,c=main,b=iphoneos-arm64
             origin apt.procurs.us
        Pinned packages:
             com.example.held -> 1.0 with priority 1001
        """

    private let procursus = "https://apt.procurs.us/ 1900 main"
    private let bigBoss = "http://apt.thebigboss.org/repofiles/cydia/ stable main"
    private let chariz = "https://repo.chariz.com/ ./"

    func testReadsPriorities() {
        let pins = AptPins.parse(policy)
        XCTAssertEqual(pins.priority(package: "preferenceloader", version: "2.2.6-1", source: procursus), 1001)
        XCTAssertEqual(pins.priority(package: "preferenceloader", version: "2.2.8", source: bigBoss), 500)
        XCTAssertEqual(pins.priority(package: "com.example.tweak", version: "1.0", source: chariz), 500)
        // A source apt has not read yet.
        XCTAssertEqual(pins.priority(package: "x", version: "1.0", source: "https://new.example/ ./"), 500)
        // A version pinned for the package.
        XCTAssertEqual(pins.priority(package: "com.example.held", version: "1.0", source: chariz), 1001)
        XCTAssertEqual(pins.priority(package: "com.example.held", version: "2.0", source: chariz), 500)
        XCTAssertEqual(AptPins.parse("").priority(package: "x", version: "1", source: procursus), 500)
    }

    // apt keeps Procursus's PreferenceLoader, pinned at 1001, although
    // BigBoss offers a newer version at 500.
    func testAPinnedSourceKeepsItsVersion() {
        let pins = AptPins.parse(policy)
        let offers = [offer(procursus, "preferenceloader", "2.2.6-1"), offer(bigBoss, "preferenceloader", "2.2.8"),
                      offer(procursus, "uikittools", "2.1.8"), offer(bigBoss, "com.example.other", "2.0")]
        let found = AvailableUpdates.find(
            installed: ["preferenceloader": "2.2.6-1", "uikittools": "2.1.7", "com.example.other": "1.0"],
            offers: offers, pins: pins)
        XCTAssertEqual(found.map(\.package), ["com.example.other", "uikittools"])
        // Without apt's priorities, the newest version wins.
        XCTAssertEqual(AvailableUpdates.find(installed: ["preferenceloader": "2.2.6-1"], offers: offers).map(\.version),
                       ["2.2.8"])
    }

    // A newer version from the pinned source is still an update, and is
    // taken over a newer one from a source of lower priority.
    func testThePinnedSourceWinsOverNewerVersions() {
        let pins = AptPins.parse(policy)
        let found = AvailableUpdates.find(
            installed: ["preferenceloader": "2.2.6-1"],
            offers: [offer(procursus, "preferenceloader", "2.2.6-1"), offer(procursus, "preferenceloader", "2.2.7"),
                     offer(bigBoss, "preferenceloader", "2.2.8")],
            pins: pins)
        XCTAssertEqual(found.map(\.version), ["2.2.7"])
        XCTAssertEqual(found.map(\.source), [procursus])
    }

    // An installed version no source offers keeps the low priority of
    // dpkg's status file, so any newer version is an update.
    func testAVersionNoSourceOffers() {
        let pins = AptPins.parse(policy)
        let found = AvailableUpdates.find(installed: ["com.example.local": "1.0"],
                                          offers: [offer(chariz, "com.example.local", "1.1")], pins: pins)
        XCTAssertEqual(found.map(\.version), ["1.1"])
    }

    // With BigBoss's 2.2.8 installed over Procursus's 2.2.6-1, apt keeps
    // 2.2.8 although Procursus is pinned at 1001 ("preferenceloader is
    // already the newest version (2.2.8)"), and takes a newer BigBoss
    // version as an update.
    func testAnOlderPinnedVersionDoesNotHideAnUpdate() {
        let pins = AptPins.parse(policy)
        let offers = [offer(procursus, "preferenceloader", "2.2.6-1"), offer(bigBoss, "preferenceloader", "2.2.8"),
                      offer(bigBoss, "preferenceloader", "2.2.9")]
        XCTAssertEqual(AvailableUpdates.find(installed: ["preferenceloader": "2.2.8"], offers: offers, pins: pins)
                        .map(\.version), ["2.2.9"])
        XCTAssertTrue(AvailableUpdates.find(installed: ["preferenceloader": "2.2.9"], offers: offers, pins: pins).isEmpty)
    }

    // A version older than the installed one is never offered as an update,
    // even pinned at 1000 or more.
    func testNoDowngrades() {
        let pins = AptPins.parse(policy)
        let found = AvailableUpdates.find(installed: ["preferenceloader": "2.2.9"],
                                          offers: [offer(procursus, "preferenceloader", "2.2.6-1")], pins: pins)
        XCTAssertTrue(found.isEmpty)
    }
}
