// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The downloads apt refused because it could not verify the HTTPS
/// certificate of their server.
///
/// iOS may trust a server that apt does not: it completes a certificate
/// chain that the server leaves short, and keeps its own list of trusted
/// certificates. Sileo and Zebra download every package with iOS. Codling
/// leaves downloads to apt, and downloads a package itself only when apt
/// refuses its server's certificate.
public enum UntrustedServers {
    /// The addresses of the files apt would not download for that reason,
    /// written as `address(_:)` writes them.
    public static func refusedAddresses(in output: String) -> Set<String> {
        var found = Set<String>()
        for line in output.components(separatedBy: "\n") {
            guard let marker = line.range(of: "Failed to fetch ") else { continue }
            let rest = line[marker.upperBound...]
            let reason = rest.lowercased()
            guard reason.contains("certificate verification failed") || reason.contains("could not handshake")
                || reason.contains("certificate is not trusted") else {
                continue
            }
            let uri = String(rest.prefix { !$0.isWhitespace })
            // Only https has a certificate to refuse.
            guard uri.lowercased().hasPrefix("https://") else { continue }
            found.insert(address(uri))
        }
        return found
    }

    /// An address with its escapes decoded, "/./" taken out and its scheme
    /// and host in lower case, so that apt's way of writing a file's address
    /// and the one Codling resolves from the source's index compare equal.
    public static func address(_ text: String) -> String {
        var result = text.removingPercentEncoding ?? text
        while let range = result.range(of: "/./") {
            result.replaceSubrange(range, with: "/")
        }
        if let separator = result.range(of: "://") {
            let hostEnd = result[separator.upperBound...].firstIndex(of: "/") ?? result.endIndex
            result = result[..<hostEnd].lowercased() + result[hostEnd...]
        }
        return result
    }
}
