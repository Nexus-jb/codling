// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What Burrow's `burrowctl json` reports: the tweak loader in use, the
/// loader settings, every tweak and Safe Mode's events. See Burrow's
/// docs/safe-mode.md and docs/loader.md.
public struct BurrowState: Decodable, Equatable {
    /// The only format this reader knows. A newer format may change what a
    /// key means, so Codling shows it but changes nothing.
    public static let knownFormat = 1

    public var format: Int
    /// "Burrow", "ElleKit", "none", or the path the system loader leads to.
    public var loader: String
    public var engine: String
    public var daemonRunning: Bool
    /// When Burrow's loader took over, which is when Safe Mode started; nil
    /// while another loader loads the tweaks.
    public var safeModeSince: Date?
    /// The end of the guard's close watch after a switch to Burrow's loader.
    public var trialUntil: Date?
    /// Why the guard went back to ElleKit's loader, when it did.
    public var wentBack: WentBack?
    /// "none", "valid" or "invalid". With invalid settings the loader loads
    /// no tweaks at all until they are fixed.
    public var settings: String
    public var disabledEverywhere: [String]
    public var disabledInProcesses: [String: [String]]
    public var tweaks: [Tweak]
    public var events: [Event]
    /// The newest crashes with a suspect, newest first. Older Burrow builds
    /// do not give them.
    public var crashes: [Crash]?
    /// The newest crashes with no suspect, newest first: no tweak's code was
    /// to blame. Only to show; they go to no developer. Older Burrow builds
    /// do not give them.
    public var crashesWithoutSuspect: [Crash]?

    /// The crash log, empty when Burrow does not give it.
    public var crashLog: [Crash] { crashes ?? [] }

    /// Every crash Burrow gives, with a suspect or not, newest first. A
    /// crash with no date comes after those with one.
    public var allCrashes: [Crash] {
        let unsuspected = (crashesWithoutSuspect ?? []).filter { !$0.hasSuspect }
        let known = Set(crashLog.map(\.id))
        let list = crashLog + unsuspected.filter { !known.contains($0.id) }
        return list.enumerated().sorted { first, second in
            let a = first.element.date ?? .distantPast
            let b = second.element.date ?? .distantPast
            return a != b ? a > b : first.offset < second.offset
        }.map(\.element)
    }

    /// A crash from Burrow's crash log, as `burrowctl json` gives it.
    public struct Crash: Decodable, Equatable, Identifiable {
        public struct Package: Decodable, Equatable {
            public var package: String?
            public var name: String?
            public var version: String?

            public init(package: String?, name: String? = nil, version: String?) {
                self.package = package
                self.name = name
                self.version = version
            }
        }

        public struct Exception: Decodable, Equatable {
            public var type: String?
            public var signal: String?
            public var subtype: String?
            /// An uncaught Objective-C exception's name and message.
            public var name: String?
            public var message: String?
        }

        public struct Frame: Decodable, Equatable {
            /// The image's file name, never its path.
            public var image: String?
            public var offset: UInt64
            public var symbol: String?
            public var symbolOffset: UInt64
        }

        /// The crash report's incident identifier, which tells crashes
        /// apart.
        public var incident: String?
        public var date: Date?
        public var process: String?
        public var bundleIdentifier: String?
        /// The suspect: the tweak the crash happened in. Where it crashed,
        /// not proof that it caused the crash.
        public var tweak: String?
        /// Every tweak loaded in the process.
        public var tweaks: [String]
        /// The package that installed each tweak, by tweak.
        public var packages: [String: Package]
        public var reason: String?
        /// Such as "iPhone OS 16.3.1 (20D67)".
        public var system: String?
        public var device: String?
        public var exception: Exception?
        public var frames: [Frame]

        public var id: String {
            incident ?? [process, tweak, date.map { String($0.timeIntervalSince1970) }].compactMap { $0 }.joined(separator: " ")
        }

        /// The package that installed the suspect.
        public var package: Package? { tweak.flatMap { packages[$0] } }

        /// Whether a tweak is suspected. A crash with none happened outside
        /// every tweak's code.
        public var hasSuspect: Bool { tweak != nil }

        /// The watchdog killed the process for not responding: a hang, not
        /// a crash. Burrow's reason says so, and its Safe Mode turns the
        /// suspect off at the first one when a tweak was being loaded.
        public var isHang: Bool { reason?.hasPrefix("killed by the watchdog") == true }

        /// The process, as Burrow's Safe Mode names it.
        public var processKey: String? { bundleIdentifier ?? process }

        /// The other tweaks in the crash report, sorted. A report lists
        /// only the libraries on its threads' stacks, so these are not every
        /// tweak that was loaded: see BurrowState.otherTweaks(loadingInto:).
        public var otherTweaks: [String] { tweaks.filter { $0 != tweak }.sorted() }
    }

    public struct WentBack: Decodable, Equatable {
        public var date: Date?
        public var reason: String
    }

    public struct Tweak: Decodable, Equatable, Identifiable {
        public var name: String
        public var bundles: [String]
        public var executables: [String]
        public var classes: [String]
        /// A tweak that decides about other tweaks, such as one that turns
        /// tweaks off per app.
        public var manager: Bool
        public var package: String?
        public var packageName: String?
        public var packageVersion: String?

        public var id: String { name }

        public init(name: String, bundles: [String] = [], executables: [String] = [], classes: [String] = [],
                    manager: Bool = false, package: String? = nil, packageName: String? = nil,
                    packageVersion: String? = nil) {
            self.name = name
            self.bundles = bundles
            self.executables = executables
            self.classes = classes
            self.manager = manager
            self.package = package
            self.packageName = packageName
            self.packageVersion = packageVersion
        }
    }

    public struct Event: Decodable, Equatable {
        public var date: Date?
        public var process: String
        public var tweak: String
        /// "safe-mode" when Safe Mode turned the tweak off, "off" or "on"
        /// when someone did.
        public var action: String
        /// One line for people, written by Burrow.
        public var text: String
        /// The package Safe Mode turned off, when Burrow knows it. Older
        /// Burrow builds do not give it.
        public var package: String?
        /// The tweak the repeated crash pointed to, the same for every tweak
        /// of a package turned off together. Older Burrow builds do not give
        /// it.
        public var suspect: String?
    }

    /// Reads `burrowctl json`.
    public static func decode(_ data: Data) throws -> BurrowState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BurrowState.self, from: data)
    }

    /// Reads what burrowctl printed, errors included: a library loaded into
    /// it may write a line of its own, so the report is the last line that
    /// is a JSON object.
    public static func decode(output: String) -> Result<BurrowState, ReadError> {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let line = lines.last(where: { $0.hasPrefix("{") }) else {
            return .failure(ReadError(detail: "burrowctl printed no report: \(output.prefix(200))"))
        }
        do {
            return .success(try decode(Data(line.utf8)))
        } catch let error as DecodingError {
            return .failure(ReadError(detail: describe(error)))
        } catch {
            return .failure(ReadError(detail: error.localizedDescription))
        }
    }

    public struct ReadError: Error, Equatable {
        public var detail: String
    }

    /// A decoding error as a line for people: the key and what was wrong.
    static func describe(_ error: DecodingError) -> String {
        func path(_ keys: [CodingKey]) -> String {
            keys.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".")
        }
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return context.codingPath.isEmpty ? context.debugDescription
                : "\(path(context.codingPath)): \(context.debugDescription)"
        case .keyNotFound(let key, let context):
            return "\(path(context.codingPath + [key])) is missing"
        @unknown default:
            return "\(error)"
        }
    }

    public var usesBurrowLoader: Bool { loader == "Burrow" }

    /// Whether Codling may change the settings: Burrow's loader reads them,
    /// they are valid, and the format is one Codling knows.
    public var canChangeSettings: Bool {
        usesBurrowLoader && settings != "invalid" && format == Self.knownFormat
    }

    /// Whether a tweak is off in every process.
    public func isOffEverywhere(_ tweak: String) -> Bool {
        disabledEverywhere.contains(tweak) || disabledEverywhere.contains(Self.everyTweak)
    }

    /// A process where a tweak is off, and whether only because every tweak
    /// is off there.
    public struct OffPlace: Equatable, Identifiable {
        public var process: String
        public var everyTweak: Bool

        public var id: String { process }
    }

    /// The processes where a tweak is off, by name.
    public func placesOff(_ tweak: String) -> [OffPlace] {
        disabledInProcesses.keys.sorted().compactMap { process in
            let list = disabledInProcesses[process] ?? []
            if list.contains(tweak) {
                return OffPlace(process: process, everyTweak: false)
            }
            if list.contains(Self.everyTweak) {
                return OffPlace(process: process, everyTweak: true)
            }
            return nil
        }
    }

    /// The processes where Safe Mode or someone turned every tweak off.
    public var processesWithEveryTweakOff: [String] {
        disabledInProcesses.keys.sorted().filter { disabledInProcesses[$0]?.contains(Self.everyTweak) == true }
    }

    /// Safe Mode's own events, newest first.
    public var safeModeEvents: [Event] {
        events.filter { $0.action == "safe-mode" }.reversed()
    }

    /// Whether what an event turned off is still off.
    public func isStillOff(_ event: Event) -> Bool {
        if event.process == Self.everyTweak {
            return disabledEverywhere.contains(event.tweak)
        }
        return disabledInProcesses[event.process]?.contains(event.tweak) == true
    }

    /// What Safe Mode turned off that is still off and still installed,
    /// newest first. A tweak removed since is left out: there is nothing to
    /// turn back on. Its setting stays, so if it comes back it shows here
    /// again, still off where it crashed. A tweak turned off in the same
    /// process more than once, turned back on in between, shows once, with
    /// the latest crash: the earlier events are about the same setting.
    public var turnedOffBySafeMode: [Event] {
        let installed = Set(tweaks.map(\.name))
        var seen = Set<String>()
        return safeModeEvents.filter { event in
            guard isStillOff(event) && (event.tweak == Self.everyTweak || installed.contains(event.tweak)) else {
                return false
            }
            return seen.insert(event.tweak + "\u{0}" + event.process).inserted
        }
    }

    /// How many crashes in the crash log point to the same suspect in the
    /// same process as this one, this one included.
    public func repeats(of crash: Crash) -> Int {
        guard let tweak = crash.tweak else { return 0 }
        return crashLog.filter { $0.tweak == tweak && $0.processKey == crash.processKey }.count
    }

    /// The other tweaks that were loaded in a crashed process, as well as
    /// Codling can tell: those in the crash report, and those whose filter
    /// loads them there now (every process, every app for a process with a
    /// bundle identifier, or the process named), unless they are off there.
    /// A tweak that loads by a class or a framework its filter names cannot
    /// be told, so it is not listed. Display names, sorted, each once.
    public func otherTweaks(loadingInto crash: Crash) -> [String] {
        let process = crash.processKey ?? ""
        var names = Set<String>()
        for name in crash.otherTweaks {
            names.insert(tweaks.first { $0.name == name }?.displayName ?? name)
        }
        for tweak in tweaks where tweak.name != crash.tweak {
            let loads: Bool
            switch tweak.reach {
            case .everyProcess:
                loads = true
            case .everyApp:
                loads = crash.bundleIdentifier != nil
            case .named:
                let targets = Set(tweak.namedTargets)
                loads = [crash.bundleIdentifier, crash.process].contains { $0.map(targets.contains) ?? false }
            case .nothing:
                loads = false
            }
            let off = isOffEverywhere(tweak.name) || placesOff(tweak.name).contains { $0.process == process }
            if loads && !off {
                names.insert(tweak.displayName)
            }
        }
        if let suspect = crash.tweak {
            names.remove(tweaks.first { $0.name == suspect }?.displayName ?? suspect)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The crashes whose reports may go to a developer: only a crash that
    /// came back, since one crash does not show that its suspect caused it.
    public static let reportableRepeats = 3

    public var reportableCrashes: [Crash] {
        crashLog.filter { repeats(of: $0) >= Self.reportableRepeats }
    }

    /// What Safe Mode turned off in one process at one time: a package's
    /// tweaks, a tweak no package installed, or every tweak.
    public struct SafeModeGroup: Identifiable, Equatable {
        public var id: String
        public var process: String
        /// The package, when it is known.
        public var package: String?
        /// The tweaks still off, sorted; "*" for every tweak.
        public var tweaks: [String]
        /// The suspect's event, or the newest one.
        public var event: Event

        public var everyTweak: Bool { tweaks == [BurrowState.everyTweak] }
    }

    /// What Safe Mode turned off, still off and installed, by package and
    /// process, newest first.
    public var turnedOffBySafeModeGroups: [SafeModeGroup] {
        var groups: [SafeModeGroup] = []
        var index: [String: Int] = [:]
        for event in turnedOffBySafeMode {
            let package = event.tweak == Self.everyTweak ? nil
                : event.package ?? tweaks.first { $0.name == event.tweak }?.package
            let key = event.process + "\u{0}" + (package ?? "tweak:" + event.tweak)
            if let at = index[key] {
                groups[at].tweaks.append(event.tweak)
                groups[at].tweaks.sort()
                if event.suspect == event.tweak {
                    groups[at].event = event
                }
            } else {
                index[key] = groups.count
                groups.append(SafeModeGroup(id: key, process: event.process, package: package, tweaks: [event.tweak],
                                            event: event))
            }
        }
        return groups
    }

    /// The tweak to remove for what Safe Mode turned off, with the package
    /// that installed it. Nil for every tweak, and for a tweak no package
    /// installed, which only its own files can take away.
    public func removableTweak(for event: Event) -> Tweak? {
        guard event.tweak != Self.everyTweak else { return nil }
        return tweaks.first { $0.name == event.tweak && !($0.package ?? "").isEmpty }
    }

    /// The name burrowctl uses for every tweak, and for every process in
    /// events.
    public static let everyTweak = "*"

    /// The tweaks one package installed, such as one for SpringBoard and one
    /// for an app, which people know as one thing.
    public struct TweakGroup: Identifiable, Equatable {
        /// The package, or the tweak's own name for one no package installed.
        public var id: String
        public var title: String
        public var tweaks: [Tweak]
    }

    /// The tweaks by package, by title.
    public var tweakGroups: [TweakGroup] {
        var groups: [TweakGroup] = []
        var index: [String: Int] = [:]
        for tweak in tweaks {
            let id = tweak.package ?? "tweak:" + tweak.name
            if let at = index[id] {
                groups[at].tweaks.append(tweak)
            } else {
                index[id] = groups.count
                groups.append(TweakGroup(id: id, title: tweak.displayName, tweaks: [tweak]))
            }
        }
        return groups.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

extension BurrowState.Tweak {
    /// Bundle identifiers of frameworks that every app, or every process,
    /// loads: a tweak filtered on them loads into each of those.
    static let everyAppBundles: Set<String> = ["com.apple.UIKit"]
    static let everyProcessBundles: Set<String> = ["com.apple.Foundation", "com.apple.CoreFoundation", "com.apple.security"]

    public enum Reach: Equatable {
        /// Every process: daemons too.
        case everyProcess
        /// Every app with a user interface.
        case everyApp
        /// The processes its filter names, and those that load a framework
        /// or class it names, which Codling cannot list.
        case named
        /// Its filter names nothing, so no loader loads it.
        case nothing
    }

    public var reach: Reach {
        if bundles.contains(where: Self.everyProcessBundles.contains) {
            return .everyProcess
        }
        if bundles.contains(where: Self.everyAppBundles.contains) {
            return .everyApp
        }
        if bundles.isEmpty && executables.isEmpty && classes.isEmpty {
            return .nothing
        }
        return .named
    }

    /// The bundle identifiers and executables its filter names, which may be
    /// apps, SpringBoard, daemons or frameworks.
    public var namedTargets: [String] {
        let frameworks = Self.everyAppBundles.union(Self.everyProcessBundles)
        var seen = Set<String>()
        return (bundles.filter { !frameworks.contains($0) } + executables).filter { seen.insert($0).inserted }
    }

    /// Whether the tweak may load into an app Codling cannot tell from its
    /// filter alone: the filter names a framework, such as WebKit, or a
    /// class, so any app might load it. installedApps holds the bundle
    /// identifiers of the installed apps.
    public func mayLoadIntoAnyApp(installedApps: Set<String>) -> Bool {
        switch reach {
        case .everyProcess, .everyApp:
            return true
        case .nothing:
            return false
        case .named:
            if !classes.isEmpty {
                return true
            }
            // An Apple bundle identifier that is no app, SpringBoard aside,
            // is a framework.
            return bundles.contains { bundle in
                bundle.hasPrefix("com.apple.") && bundle != "com.apple.springboard" && !installedApps.contains(bundle)
            }
        }
    }

    /// The name a person knows the tweak by: its package's, when it has one.
    public var displayName: String {
        if let packageName, !packageName.isEmpty {
            return packageName
        }
        return name
    }
}
