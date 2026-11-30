// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class TweakInjectionTests: XCTestCase {
    func testMarker() {
        XCTAssertEqual(TweakInjection.markerPath(jailbreakRoot: "/var/jb"), "/var/jb/basebin/.safe_mode")
        let hidden = "/var/containers/Bundle/Application/.jbroot-33D9566218651BB8"
        XCTAssertTrue(TweakInjection.isOff(jailbreakRoot: hidden) { $0 == hidden + "/basebin/.safe_mode" })
        XCTAssertFalse(TweakInjection.isOff(jailbreakRoot: "/var/jb") { _ in false })
        // No jailbreak root, nothing to say.
        XCTAssertFalse(TweakInjection.isOff(jailbreakRoot: nil) { _ in true })
    }

    func testOnDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try FileManager.default.createDirectory(atPath: root + "/basebin", withIntermediateDirectories: true)
        XCTAssertFalse(TweakInjection.isOff(jailbreakRoot: root))
        XCTAssertTrue(FileManager.default.createFile(atPath: root + "/basebin/.safe_mode", contents: Data()))
        XCTAssertTrue(TweakInjection.isOff(jailbreakRoot: root))
    }
}
