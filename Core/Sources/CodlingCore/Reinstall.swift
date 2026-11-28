// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Where apt can install a package's installed version again from.
public enum Reinstall {
    /// A source's offer of the version installed that apt can install on
    /// this device as it is, or nil: none offers that version, or it must be
    /// bought or converted first. offers: each source's newest version, as
    /// IndexStore.offers(of:) gives them.
    public static func offer(installed version: String, offers: [PackageSummary],
                             architecture: String) -> PackageSummary? {
        let installed = DebianVersion(version)
        return offers.first { offer in
            DebianVersion(offer.version) == installed
                && !RootlessConversion.needsConversion(offer.architecture, on: architecture)
                && !PackageCatalog.tags(offer.tag).contains("cydia::commercial")
        }
    }
}
