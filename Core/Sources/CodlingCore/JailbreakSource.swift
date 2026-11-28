// SPDX-License-Identifier: Apache-2.0

import Foundation

extension Source {
    /// Whether the jailbreak installs and updates its own packages from this
    /// source: Procursus on rootless Dopamine, or RootHide's build of
    /// Procursus on RootHide Dopamine, which Dopamine lists in
    /// default.sources beside the release downloads of RootHide's GitHub
    /// repository, where its larger packages are.
    public var isJailbreakSource: Bool {
        if file.hasSuffix("/procursus.sources") {
            return true
        }
        guard let url = URL(string: uri), let host = url.host?.lowercased() else {
            return false
        }
        let path = url.path.lowercased()
        switch host {
        case "roothide.github.io":
            return path == "/procursus" || path.hasPrefix("/procursus/")
        case "github.com":
            return path.hasPrefix("/roothide/roothide.github.io/releases/download/")
        default:
            return host == "procurs.us" || host.hasSuffix(".procurs.us")
        }
    }
}
