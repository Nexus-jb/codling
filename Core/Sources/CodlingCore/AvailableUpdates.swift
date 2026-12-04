// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Which installed packages the sources offer newer versions of.
public enum AvailableUpdates {
    /// For each installed package, the version apt would install when asked
    /// for it, when that is newer than what is installed; sorted by name.
    ///
    /// apt takes, of the version installed and the newer ones, the version
    /// with the highest priority (AptPins), and of those the newest. It does
    /// not go back to an older version, even one pinned higher, as when
    /// BigBoss's PreferenceLoader 2.2.8 was installed over Procursus's
    /// 2.2.6-1 at 1001. A negative priority never counts. The version
    /// installed takes the highest priority of the sources that offer it, and
    /// at least AptPins.installedPriority. When sources offer the chosen
    /// version at the same priority, the first by source address is taken, so
    /// that no source is preferred for any other reason.
    public static func find(installed: [String: String], offers: [PackageSummary],
                            pins: AptPins = AptPins()) -> [PackageSummary] {
        var byPackage: [String: [PackageSummary]] = [:]
        for offer in offers where installed[offer.package] != nil {
            byPackage[offer.package, default: []].append(offer)
        }
        var updates: [PackageSummary] = []
        for (package, packageOffers) in byPackage {
            guard let current = installed[package] else { continue }
            let currentVersion = DebianVersion(current)
            func priority(_ offer: PackageSummary) -> Int {
                pins.priority(package: package, version: offer.version, source: offer.source)
            }
            let installedPriority = packageOffers
                .filter { DebianVersion($0.version) == currentVersion }
                .map(priority)
                .reduce(AptPins.installedPriority, max)
            var best: (version: DebianVersion, priority: Int, offer: PackageSummary?) =
                (currentVersion, installedPriority, nil)
            for offer in packageOffers {
                let version = DebianVersion(offer.version)
                let rank = priority(offer)
                guard rank >= 0, version > currentVersion else {
                    continue
                }
                let order = DebianVersion.compare(version, best.version)
                let better = rank > best.priority || (rank == best.priority && order > 0)
                    || (rank == best.priority && order == 0 && best.offer.map { offer.source < $0.source } == true)
                if better {
                    best = (version, rank, offer)
                }
            }
            if let offer = best.offer, best.version > currentVersion {
                updates.append(offer)
            }
        }
        return updates.sorted(by: PackageCatalog.byName)
    }
}
