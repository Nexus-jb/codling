// SPDX-License-Identifier: Apache-2.0

import Foundation

/// apt reads the package index of every source before it changes anything,
/// and one entry it cannot read stops it for the whole device: "Encountered
/// a section with no Package: header", then "Problem with MergeList". So
/// Codling keeps only the entries apt can read in apt's copy of an index,
/// and the same entries are the ones it shows.
///
/// apt reads an index as entries separated by an empty line (a line feed,
/// any carriage returns, then a line feed). A line that starts with a space
/// or a tab continues the field before it; any other line is a field, a
/// name and a colon on the same line. An entry needs a Package field with a
/// value. This check knows nothing about the values of other fields: a
/// Depends field apt cannot parse still stops it.
public enum AptIndexCheck {
    /// The index without the entries apt cannot read, and how many it left
    /// out. The data is returned as it is when every entry is readable.
    public static func readable(_ data: Data) -> (data: Data, dropped: Int) {
        let entries = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> [(range: Range<Int>, readable: Bool)] in
            let bytes = raw.bindMemory(to: UInt8.self)
            return split(bytes).map { ($0, isReadable(bytes, $0)) }
        }
        let dropped = entries.filter { !$0.readable }.count
        guard dropped > 0 else {
            return (data, 0)
        }
        // The ranges count from the first byte; a slice of Data may not.
        let base = data.startIndex
        var kept = Data()
        kept.reserveCapacity(data.count)
        for entry in entries where entry.readable {
            kept.append(data.subdata(in: (base + entry.range.lowerBound)..<(base + entry.range.upperBound)))
            // Each entry ends with an empty line.
            if data[base + entry.range.upperBound - 1] != lineFeed {
                kept.append(lineFeed)
            }
            kept.append(lineFeed)
        }
        return (kept, dropped)
    }

    private static let lineFeed: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D

    /// The entries, each from its first byte to its last line feed, or to the
    /// end of the data. The empty lines between them belong to none.
    private static func split(_ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        var entries: [Range<Int>] = []
        let count = bytes.count
        var position = 0
        while position < count {
            while position < count && (bytes[position] == lineFeed || bytes[position] == carriageReturn) {
                position += 1
            }
            guard position < count else { break }
            let start = position
            var end = count
            var scan = start
            while scan < count {
                guard bytes[scan] == lineFeed else {
                    scan += 1
                    continue
                }
                var after = scan + 1
                while after < count && bytes[after] == carriageReturn {
                    after += 1
                }
                if after >= count || bytes[after] == lineFeed {
                    end = scan + 1
                    break
                }
                scan = after
            }
            entries.append(start..<end)
            position = end
        }
        return entries
    }

    private static func isReadable(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
        var hasPackage = false
        var lineStart = range.lowerBound
        while lineStart < range.upperBound {
            var lineEnd = lineStart
            while lineEnd < range.upperBound && bytes[lineEnd] != lineFeed {
                lineEnd += 1
            }
            var contentEnd = lineEnd
            while contentEnd > lineStart && bytes[contentEnd - 1] == carriageReturn {
                contentEnd -= 1
            }
            let first = bytes[lineStart]
            if contentEnd > lineStart && first != 0x20 && first != 0x09 {
                guard let colon = (lineStart..<contentEnd).first(where: { bytes[$0] == 0x3A }) else {
                    return false
                }
                var nameEnd = colon
                while nameEnd > lineStart && (bytes[nameEnd - 1] == 0x20 || bytes[nameEnd - 1] == 0x09) {
                    nameEnd -= 1
                }
                guard nameEnd > lineStart else {
                    return false
                }
                if isPackage(bytes, lineStart..<nameEnd) {
                    let value = (colon + 1)..<contentEnd
                    hasPackage = hasPackage || value.contains { bytes[$0] != 0x20 && bytes[$0] != 0x09 }
                }
            }
            lineStart = lineEnd + 1
        }
        return hasPackage
    }

    private static let package = Array("package".utf8)

    private static func isPackage(_ bytes: UnsafeBufferPointer<UInt8>, _ name: Range<Int>) -> Bool {
        guard name.count == package.count else { return false }
        return zip(name, package).allSatisfy { index, letter in
            let byte = bytes[index]
            return (byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte) == letter
        }
    }
}
