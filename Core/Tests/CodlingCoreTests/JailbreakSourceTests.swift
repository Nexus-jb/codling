// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class JailbreakSourceTests: XCTestCase {
    func testRootless() {
        // As rootless Dopamine writes it.
        XCTAssertTrue(Source(uri: "https://apt.procurs.us/", suite: "1900", components: ["main"],
                             file: "/var/jb/etc/apt/sources.list.d/procursus.sources").isJailbreakSource)
        XCTAssertTrue(Source(uri: "https://apt.procurs.us/", suite: "1900", components: ["main"]).isJailbreakSource)
    }

    func testRootHide() {
        // As RootHide Dopamine writes them in default.sources.
        let file = "/etc/apt/sources.list.d/default.sources"
        XCTAssertTrue(Source(uri: "https://roothide.github.io/procursus", suite: "iphoneos-arm64e/1900",
                             components: ["main"], file: file).isJailbreakSource)
        XCTAssertTrue(Source(uri: "https://github.com/roothide/roothide.github.io/releases/download/1900/",
                             suite: "./", components: [], file: file).isJailbreakSource)
        // RootHide's own repository of tweaks and tools is the user's to keep
        // or remove.
        XCTAssertFalse(Source(uri: "https://roothide.github.io/", suite: "./", components: [],
                              file: file).isJailbreakSource)
    }

    func testOthers() {
        for uri in ["https://havoc.app/", "https://repo.chariz.com/", "https://repo.nexusjb.com/",
                    "https://ellekit.space/", "https://roothide.github.io.example.com/procursus/",
                    "https://example.com/roothide.github.io/procursus/", "https://github.com/roothide/other/",
                    "https://notprocurs.us/"] {
            XCTAssertFalse(Source(uri: uri, suite: "./", components: []).isJailbreakSource, uri)
        }
    }
}
