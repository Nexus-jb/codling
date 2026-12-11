// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class AptIndexCheckTests: XCTestCase {
    private func check(_ text: String) -> (text: String, dropped: Int) {
        let result = AptIndexCheck.readable(Data(text.utf8))
        return (String(decoding: result.data, as: UTF8.self), result.dropped)
    }

    func testAReadableIndexIsLeftAsItIs() {
        let index = "Package: com.example.a\nVersion: 1.0\nDescription: A\n more\n .\n end\n\n\nPackage: com.example.b\nVersion: 2.0\n"
        let result = AptIndexCheck.readable(Data(index.utf8))
        XCTAssertEqual(result.dropped, 0)
        XCTAssertEqual(result.data, Data(index.utf8))
        // Field names are matched without regard to case, as apt does.
        XCTAssertEqual(check("package: com.example.a\nversion: 1.0\n").dropped, 0)
        // Carriage returns, as in an index written on Windows.
        XCTAssertEqual(check("Package: a\r\nVersion: 1\r\n\r\nPackage: b\r\nVersion: 2\r\n").dropped, 0)
        // Empty lines before the first entry, and none after the last.
        XCTAssertEqual(check("\n\nPackage: a\nVersion: 1").dropped, 0)
        XCTAssertEqual(check("").dropped, 0)
    }

    // The entry that stopped apt on the iPhone 14 Pro Max: an empty line in
    // the middle of a package, so the rest of it has no Package field.
    func testAnEntryWithNoPackageFieldIsLeftOut() {
        let index = """
        Package: com.example.a
        Version: 1.0
        Description: First

        Depiction: https://example.com/a
        Name: A

        Package: com.example.b
        Version: 2.0

        """
        let result = check(index)
        XCTAssertEqual(result.dropped, 1)
        XCTAssertEqual(result.text, "Package: com.example.a\nVersion: 1.0\nDescription: First\n\nPackage: com.example.b\nVersion: 2.0\n\n")
        let records = PackageIndex.parse(Data(result.text.utf8), architecture: "iphoneos-arm64")
        XCTAssertEqual(records.map(\.package), ["com.example.a", "com.example.b"])
        // Checked again, nothing is left out.
        XCTAssertEqual(check(result.text).dropped, 0)
    }

    func testEntriesAptCannotReadAreLeftOut() {
        // A Package field with no value.
        XCTAssertEqual(check("Package:\nVersion: 1\n\nPackage: b\nVersion: 2\n").text, "Package: b\nVersion: 2\n\n")
        // A line that is not a field: no colon, a comment, or no name.
        XCTAssertEqual(check("Package: a\nVersion: 1\nbroken line\n").dropped, 1)
        XCTAssertEqual(check("# made by hand\nPackage: a\nVersion: 1\n").dropped, 1)
        XCTAssertEqual(check("Package: a\n: 1\n").dropped, 1)
        // The last entry keeps its empty line, though the index had none.
        XCTAssertEqual(check("Junk: x\n\nPackage: b\nVersion: 2").text, "Package: b\nVersion: 2\n\n")
    }

    // A server that answers with a web page instead of the index.
    func testAWebPageLeavesNothing() {
        let page = "<!DOCTYPE html>\n<html>\n<head><title>Just a moment...</title></head>\n</html>\n"
        let result = check(page)
        XCTAssertEqual(result.dropped, 1)
        XCTAssertEqual(result.text, "")
    }

    func testASliceOfData() {
        let data = Data("XXJunk: x\n\nPackage: b\nVersion: 2\n".utf8).dropFirst(2)
        let result = AptIndexCheck.readable(data)
        XCTAssertEqual(result.dropped, 1)
        XCTAssertEqual(String(decoding: result.data, as: UTF8.self), "Package: b\nVersion: 2\n\n")
    }
}
