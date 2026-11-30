// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Whether Codling's own package was installed again while Codling was
/// open, as when a new build is opened from Files and installed with
/// Codling. The running copy keeps going, but it may no longer start its
/// helper ("Operation not permitted") until it is closed and opened again.
/// dpkg writes each file of the new package under a new name and renames it
/// over the old one, so the executable's file changes even when the
/// version stays the same.
enum SelfUpdate {
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private static var atLaunch: Identity?

    private static func current() -> Identity? {
        guard let path = Bundle.main.executablePath else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(device: info.st_dev, inode: info.st_ino)
    }

    /// Notes which file Codling started from. Call it once, at launch.
    static func noteLaunch() {
        if atLaunch == nil {
            atLaunch = current()
        }
    }

    static var installedWhileOpen: Bool {
        guard let atLaunch, let now = current() else { return false }
        return now != atLaunch
    }

    static let advice = "Close Codling in the app switcher and open it again to use the copy just installed."
}
