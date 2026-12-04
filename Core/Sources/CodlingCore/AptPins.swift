// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The priorities apt gives sources and pinned versions, as apt-cache policy
/// prints them, so that Codling offers as an update only the version apt
/// would install.
///
/// Procursus pins its own source above every other (1001), so that no other
/// source replaces the jailbreak's system packages: apt keeps Procursus's
/// PreferenceLoader 2.2.6-1 although BigBoss offers 2.2.8.
public struct AptPins: Equatable {
    /// The priority apt gives a source it reads with no pin of its own.
    public static let defaultPriority = 500
    /// The priority of the version installed when no source offers it.
    public static let installedPriority = 100

    /// One package file apt reads: its address, suite and component, as
    /// apt-cache policy names it.
    struct PackageFile: Equatable {
        var uri: String
        var suite: String
        var component: String?
        var priority: Int
    }

    var files: [PackageFile] = []
    /// Versions pinned for one package: package, then version, to priority.
    var pinnedVersions: [String: [String: Int]] = [:]

    public init() {}

    /// Reads the output of apt-cache policy with no package named.
    public static func parse(_ output: String) -> AptPins {
        var pins = AptPins()
        var inPinned = false
        for line in output.components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Pinned packages:") {
                inPinned = true
                continue
            }
            if text.hasPrefix("Package files:") {
                inPinned = false
                continue
            }
            let words = text.split(separator: " ").map(String.init)
            if inPinned {
                // "preferenceloader -> 2.2.6-1 with priority 1001"
                guard words.count >= 6, words[1] == "->", words[3] == "with", words[4] == "priority",
                      let priority = Int(words[5]) else {
                    continue
                }
                pins.pinnedVersions[words[0], default: [:]][words[2]] = priority
                continue
            }
            // " 500 https://apt.procurs.us 1900/main iphoneos-arm64 Packages"
            // " 500 https://repo.chariz.com ./ Packages"
            guard words.count >= 4, words.last == "Packages", let priority = Int(words[0]),
                  words[1].contains("://") else {
                continue
            }
            let location = words[2]
            let file: PackageFile
            if location.hasSuffix("/") {
                file = PackageFile(uri: words[1], suite: location, component: nil, priority: priority)
            } else if let slash = location.lastIndex(of: "/") {
                file = PackageFile(uri: words[1], suite: String(location[..<slash]),
                                   component: String(location[location.index(after: slash)...]), priority: priority)
            } else {
                file = PackageFile(uri: words[1], suite: location, component: nil, priority: priority)
            }
            pins.files.append(file)
        }
        return pins
    }

    /// The priority of a version of a package from a source, written as
    /// Source.id writes it ("URI SUITE COMPONENT..."). A version pinned for
    /// the package takes its pin; a source apt has not read yet, as one
    /// just added, takes the default.
    public func priority(package: String, version: String, source: String) -> Int {
        if let pinned = pinnedVersions[package]?[version] {
            return pinned
        }
        let words = source.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return Self.defaultPriority }
        let uri = Self.trimmed(words[0])
        let suite = words[1]
        let components = Set(words.dropFirst(2))
        let matching = files.filter { file in
            Self.trimmed(file.uri) == uri && file.suite == suite
                && (file.component == nil || components.isEmpty || components.contains(file.component!))
        }
        return matching.map(\.priority).max() ?? Self.defaultPriority
    }

    private static func trimmed(_ uri: String) -> String {
        uri.hasSuffix("/") ? String(uri.dropLast()) : uri
    }
}
