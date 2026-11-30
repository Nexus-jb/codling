// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Dopamine's switch for loading tweaks at all. While tweak injection is off
/// in its settings, and after a userspace panic, when Dopamine turns it off
/// by itself, Dopamine marks it with basebin/.safe_mode in the jailbreak
/// root and loads no tweak loader into any process, until tweak injection is
/// turned back on and the userspace reboots. Restarting SpringBoard then
/// loads no tweak either.
public enum TweakInjection {
    public static func markerPath(jailbreakRoot: String) -> String {
        jailbreakRoot + "/basebin/.safe_mode"
    }

    public static func isOff(jailbreakRoot: String?,
                             fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard let jailbreakRoot else {
            return false
        }
        return fileExists(markerPath(jailbreakRoot: jailbreakRoot))
    }
}
