// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Whether apt's lists are recent enough for a review to use them as they
/// are, so that installing does not wait for apt-get update; and which
/// answers from apt say that they are out of date after all.
///
/// Codling brings apt's lists up to date in the background whenever it
/// refreshes, adds or removes sources. A review uses them as they are, and
/// reads them again first only when they are older than `window` or the
/// sources are not the same. Otherwise it reads them again only when apt's
/// answer shows that they are out of date: apt does not know a package, would
/// change nothing, installs an older version than Codling's index offers, or
/// cannot download a file.
public struct AptListsFreshness: Equatable {
    public static let window: TimeInterval = 24 * 60 * 60

    /// When apt-get update last finished, and the sources it read.
    public private(set) var updatedAt: Date?
    public private(set) var sources: [String] = []

    public init() {}

    /// sources: the addresses apt read, in any order.
    public mutating func recordUpdate(at date: Date, sources: [String]) {
        updatedAt = date
        self.sources = sources.sorted()
    }

    public mutating func invalidate() {
        updatedAt = nil
    }

    public func isFresh(now: Date, sources: [String]) -> Bool {
        guard let updatedAt else { return false }
        let age = now.timeIntervalSince(updatedAt)
        return age >= 0 && age < Self.window && self.sources == sources.sorted()
    }

    /// apt does not know a package or version the queue names, as when a
    /// source published it after apt's lists were read.
    public static func mentionsMissingPackage(_ output: String) -> Bool {
        let signs = ["Unable to locate package", "has no installation candidate", "' was not found",
                     "Couldn't find any package"]
        return signs.contains { output.contains($0) }
    }

    /// apt cannot satisfy a dependency with what its lists offer: it does
    /// not know the package, or knows only a version too old.
    public static func mentionsUnknownDependency(_ output: String) -> Bool {
        let signs = ["but it is not installable", " is to be installed"]
        return output.contains("unmet dependencies") && signs.contains { output.contains($0) }
    }

    /// Whether apt would install, for one of these packages, a version older
    /// than the newest one Codling's index offers (offered: package to
    /// version), as when a source published it after apt read its lists.
    public static func installsOlder(_ plan: AptPlan, than offered: [String: String]) -> Bool {
        plan.changes.contains { change in
            guard change.kind != .remove, let newest = offered[change.package] else { return false }
            return DebianVersion(change.version) < DebianVersion(newest)
        }
    }

    /// apt could not download a package, as when a source replaced the file
    /// that apt's lists name. apt downloads before it changes anything.
    public static func mentionsFailedDownload(_ output: String) -> Bool {
        let signs = ["Failed to fetch", "Unable to fetch some archives"]
        return signs.contains { output.contains($0) }
    }

    /// apt could not reach a source's server, or would not trust it. Reading
    /// the lists again would not help: they come from the same server.
    public static func mentionsConnectionFailure(_ output: String) -> Bool {
        let signs = ["could not connect", "unable to connect", "failed to connect", "connection timed out",
                     "connection failed", "connection refused", "operation timed out", "could not resolve",
                     "temporary failure resolving", "network is unreachable", "no route to host",
                     "certificate verification failed", "could not handshake"]
        let text = output.lowercased()
        return signs.contains { text.contains($0) }
    }
}
