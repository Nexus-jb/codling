// SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import CodlingCore

final class BurrowStateTests: XCTestCase {
    /// The shape burrowctl json prints, with keys sorted as it sorts them.
    let sample = """
    {"daemonRunning":true,"disabledEverywhere":["Old"],\
    "disabledInProcesses":{"backboardd":["*"],"com.apple.springboard":["Baz","Foo"],"com.example.bank":["Foo"]},\
    "engine":"Burrow","events":[\
    {"action":"safe-mode","date":"2026-11-19T08:12:03Z","process":"com.apple.springboard","tweak":"Foo",\
    "text":"turned off Foo in com.apple.springboard: EXC_BAD_ACCESS (SIGSEGV) in Foo.dylib"},\
    {"action":"off","date":"2026-11-20T15:00:00Z","process":"com.example.bank","tweak":"Foo",\
    "text":"turned Foo off in com.example.bank with burrowctl disable"},\
    {"action":"safe-mode","date":null,"process":"com.example.app","tweak":"Bar",\
    "text":"turned off Bar in com.example.app: an uncaught exception"}],\
    "format":1,"loader":"Burrow","safeModeSince":"2026-11-19T02:00:00Z","settings":"valid",\
    "settingsPath":"/var/jb/etc/burrow/loader.plist","trialUntil":null,"tweakDirectory":"/var/jb/usr/lib/TweakInject",\
    "tweaks":[\
    {"bundles":["com.apple.springboard"],"classes":[],"executables":[],"manager":false,"name":"Foo",\
    "package":"com.example.foo","packageName":"Foo Tweak","packageVersion":"1.2"},\
    {"bundles":["com.apple.UIKit"],"classes":[],"executables":[],"manager":false,"name":"Bar"},\
    {"bundles":["com.example.bank"],"classes":[],"executables":[],"manager":false,"name":"FooApp",\
    "package":"com.example.foo","packageName":"Foo Tweak","packageVersion":"1.2"},\
    {"bundles":["com.apple.WebKit"],"classes":[],"executables":["Preferences"],"manager":false,"name":"Web",\
    "package":"com.example.web","packageName":null,"packageVersion":"2"},\
    {"bundles":["com.apple.Foundation"],"classes":[],"executables":[],"manager":true,"name":"Choicy"},\
    {"bundles":[],"classes":[],"executables":[],"manager":false,"name":"Nothing"}],\
    "wentBack":null}
    """

    func testDecoding() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        XCTAssertEqual(state.format, 1)
        XCTAssertTrue(state.usesBurrowLoader)
        XCTAssertTrue(state.canChangeSettings)
        XCTAssertEqual(state.safeModeSince, Date(timeIntervalSince1970: 1_795_053_600))
        XCTAssertNil(state.trialUntil)
        XCTAssertNil(state.wentBack)
        XCTAssertEqual(state.tweaks.map(\.name), ["Foo", "Bar", "FooApp", "Web", "Choicy", "Nothing"])
        XCTAssertEqual(state.tweaks[0].displayName, "Foo Tweak")
        XCTAssertEqual(state.tweaks[1].displayName, "Bar")
        XCTAssertEqual(state.tweaks[3].displayName, "Web")
        XCTAssertNil(state.events[2].date)
    }

    func testWhereTweaksAreOff() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        XCTAssertTrue(state.isOffEverywhere("Old"))
        XCTAssertFalse(state.isOffEverywhere("Foo"))
        XCTAssertEqual(state.placesOff("Foo"), [
            .init(process: "backboardd", everyTweak: true),
            .init(process: "com.apple.springboard", everyTweak: false),
            .init(process: "com.example.bank", everyTweak: false),
        ])
        XCTAssertEqual(state.placesOff("Bar"), [.init(process: "backboardd", everyTweak: true)])
        XCTAssertEqual(state.processesWithEveryTweakOff, ["backboardd"])

        // Safe Mode's events, newest first, and whether each is still off.
        XCTAssertEqual(state.safeModeEvents.map(\.tweak), ["Bar", "Foo"])
        XCTAssertFalse(state.isStillOff(state.safeModeEvents[0]))
        XCTAssertTrue(state.isStillOff(state.safeModeEvents[1]))
    }

    func testRemovedTweaksLeaveSafeModesList() throws {
        // Safe Mode turned Gone off in SpringBoard, and it has been removed
        // since; Foo is still installed.
        let removed = sample
            .replacingOccurrences(of: #""com.apple.springboard":["Baz","Foo"]"#,
                                  with: #""com.apple.springboard":["Baz","Foo","Gone"]"#)
            .replacingOccurrences(of: #""events":["#, with: #""events":[{"action":"safe-mode","date":"2026-11-21T01:06:00Z","process":"com.apple.springboard","tweak":"Gone","text":"turned off Gone in com.apple.springboard"},"#)
        let state = try BurrowState.decode(Data(removed.utf8))
        XCTAssertEqual(state.safeModeEvents.map(\.tweak), ["Bar", "Foo", "Gone"])
        XCTAssertTrue(state.isStillOff(state.safeModeEvents[2]))
        XCTAssertEqual(state.turnedOffBySafeMode.map(\.tweak), ["Foo"])
    }

    func testATweakTurnedOffAgainShowsOnce() throws {
        // On the iPhone 14 Pro Max, Safe Mode turned the SpringBoard probe
        // off, it was turned back on, and Safe Mode turned it off again; the
        // list showed every one of those events while it was off.
        let again = sample.replacingOccurrences(
            of: #""text":"turned off Bar in com.example.app: an uncaught exception"}],"#,
            with: #""text":"turned off Bar in com.example.app: an uncaught exception"},{"action":"on","date":"2026-11-30T21:07:00Z","process":"com.apple.springboard","tweak":"Foo","text":"turned Foo back on in com.apple.springboard"},{"action":"safe-mode","date":"2026-11-30T22:19:00Z","process":"com.apple.springboard","tweak":"Foo","text":"turned off Foo in com.apple.springboard: again"}],"#)
        let state = try BurrowState.decode(Data(again.utf8))
        XCTAssertEqual(state.safeModeEvents.filter { $0.tweak == "Foo" }.count, 2)
        XCTAssertEqual(state.turnedOffBySafeMode.map(\.text), ["turned off Foo in com.apple.springboard: again"])
    }

    func testSafeModesTweaksCanBeRemovedWithTheirPackage() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        let byTweak = Dictionary(state.safeModeEvents.map { ($0.tweak, $0) }, uniquingKeysWith: { first, _ in first })
        // Foo came with com.example.foo, which also installed FooApp.
        let foo = try XCTUnwrap(byTweak["Foo"])
        XCTAssertEqual(state.removableTweak(for: foo)?.package, "com.example.foo")
        XCTAssertEqual(state.removableTweak(for: foo)?.displayName, "Foo Tweak")
        // Bar is a file no package installed.
        let bar = try XCTUnwrap(byTweak["Bar"])
        XCTAssertNil(state.removableTweak(for: bar))
        // Every tweak, or a tweak removed since, has no package to remove.
        var every = foo
        every.tweak = BurrowState.everyTweak
        XCTAssertNil(state.removableTweak(for: every))
        var gone = foo
        gone.tweak = "Gone"
        XCTAssertNil(state.removableTweak(for: gone))
    }

    func testSafeModeGroupsAPackageTurnedOffTogether() throws {
        // Burrow turned off Foo and FooApp, both from com.example.foo, in
        // SpringBoard for a crash that pointed to Foo three times, and every
        // tweak in backboardd. Bar's event comes from an older Burrow, with
        // no package or suspect.
        let together = sample
            .replacingOccurrences(of: #""com.apple.springboard":["Baz","Foo"]"#,
                                  with: #""com.apple.springboard":["Baz","Foo","FooApp"]"#)
            .replacingOccurrences(of: #""events":["#, with: #""events":[{"action":"safe-mode","date":"2026-11-18T00:00:00Z","process":"com.example.app","tweak":"Bar","text":"turned off Bar in com.example.app"},"#)
            .replacingOccurrences(
                of: #""text":"turned off Bar in com.example.app: an uncaught exception"}],"#,
                with: #""text":"turned off Bar in com.example.app: an uncaught exception"},{"action":"safe-mode","date":"2026-12-04T10:00:00Z","process":"com.apple.springboard","tweak":"Foo","package":"com.example.foo","suspect":"Foo","text":"turned off Foo in com.apple.springboard: crashed 3 times"},{"action":"safe-mode","date":"2026-12-04T10:00:00Z","process":"com.apple.springboard","tweak":"FooApp","package":"com.example.foo","suspect":"Foo","text":"turned off FooApp in com.apple.springboard: in the same package as Foo"},{"action":"safe-mode","date":"2026-12-04T10:05:00Z","process":"backboardd","tweak":"*","package":null,"suspect":null,"text":"turned off every tweak in backboardd"}],"#)
            .replacingOccurrences(of: #""disabledInProcesses":{"#, with: #""disabledInProcesses":{"com.example.app":["Bar"],"#)
        let state = try BurrowState.decode(Data(together.utf8))
        let groups = state.turnedOffBySafeModeGroups
        XCTAssertEqual(groups.map(\.process), ["backboardd", "com.apple.springboard", "com.example.app"])
        XCTAssertTrue(groups[0].everyTweak)
        XCTAssertNil(groups[0].package)
        // The package's two tweaks are one group, with the suspect's reason.
        XCTAssertEqual(groups[1].package, "com.example.foo")
        XCTAssertEqual(groups[1].tweaks, ["Foo", "FooApp"])
        XCTAssertEqual(groups[1].event.text, "turned off Foo in com.apple.springboard: crashed 3 times")
        // Without a package from Burrow, the tweak's own package or name.
        XCTAssertNil(groups[2].package)
        XCTAssertEqual(groups[2].tweaks, ["Bar"])
        XCTAssertEqual(Set(groups.map(\.id)).count, 3)
    }

    func testOnlyRepeatedCrashesAreReportable() throws {
        func crash(_ incident: Int, tweak: String?, process: String) -> String {
            let suspect = tweak.map { #""tweak":"\#($0)","# } ?? ""
            return #"{"bundleIdentifier":"\#(process)","date":null,"device":null,"exception":null,"frames":[],"incident":"\#(incident)","packages":{},"process":"P","reason":null,"system":null,\#(suspect)"tweaks":["Bar","Foo"]}"#
        }
        let crashes = [crash(1, tweak: "Foo", process: "com.apple.springboard"),
                       crash(2, tweak: "Foo", process: "com.example.app"),
                       crash(3, tweak: "Foo", process: "com.apple.springboard"),
                       crash(4, tweak: "Bar", process: "com.apple.springboard"),
                       crash(5, tweak: "Foo", process: "com.apple.springboard")]
        let state = try BurrowState.decode(Data(sample.replacingOccurrences(
            of: #""wentBack":null}"#, with: #""wentBack":null,"crashes":[\#(crashes.joined(separator: ","))]}"#).utf8))
        XCTAssertEqual(state.crashLog.map { state.repeats(of: $0) }, [3, 1, 3, 1, 3])
        XCTAssertEqual(state.reportableCrashes.map(\.id), ["1", "3", "5"])
        XCTAssertEqual(state.crashLog[0].otherTweaks, ["Bar"])
        XCTAssertEqual(state.crashLog[0].processKey, "com.apple.springboard")
    }

    func testCrashesWithoutSuspect() throws {
        func crash(_ incident: Int, tweak: String?, date: String?) -> String {
            let suspect = tweak.map { #""\#($0)""# } ?? "null"
            let when = date.map { #""\#($0)""# } ?? "null"
            return #"{"bundleIdentifier":"com.example.app","date":\#(when),"device":null,"exception":null,"frames":[],"incident":"\#(incident)","packages":{},"process":"Example","reason":"EXC_CRASH (SIGABRT) in UIKitCore","system":null,"tweak":\#(suspect),"tweaks":["Bar","Foo"]}"#
        }
        let suspected = [crash(1, tweak: "Foo", date: "2026-12-16T08:40:00Z"),
                         crash(2, tweak: "Foo", date: "2026-12-16T08:30:00Z")]
        let unsuspected = [crash(3, tweak: nil, date: "2026-12-16T08:45:00Z"),
                           crash(4, tweak: nil, date: "2026-12-16T08:35:00Z"),
                           crash(5, tweak: nil, date: nil)]
        let json = sample.replacingOccurrences(
            of: #""wentBack":null}"#,
            with: #""wentBack":null,"crashes":[\#(suspected.joined(separator: ","))],"crashesWithoutSuspect":[\#(unsuspected.joined(separator: ","))]}"#)
        let state = try BurrowState.decode(Data(json.utf8))
        // Newest first, with and without a suspect together; no date last.
        XCTAssertEqual(state.allCrashes.map(\.id), ["3", "1", "4", "2", "5"])
        XCTAssertEqual(state.allCrashes.map(\.hasSuspect), [false, true, false, true, false])
        // Only crashes with a suspect may be reported, and they count no
        // crash without one.
        XCTAssertEqual(state.crashLog.map(\.id), ["1", "2"])
        XCTAssertEqual(state.reportableCrashes.map(\.id), [])
        let unblamed = state.allCrashes[0]
        XCTAssertEqual(state.repeats(of: unblamed), 0)
        XCTAssertNil(unblamed.package)
        XCTAssertNil(Reports.CrashReport(crash: unblamed, id: "x", architecture: "iphoneos-arm64",
                                         device: Reports.Device(model: "iPhone15,3", system: "16.3.1", build: nil,
                                                                jailbreak: "rootless", loader: "burrow", client: "Codling")))
        // Every tweak that was loaded, none left out as a suspect.
        XCTAssertEqual(unblamed.otherTweaks, ["Bar", "Foo"])
        XCTAssertTrue(state.otherTweaks(loadingInto: unblamed).contains("Bar"))
        // An older Burrow gives none.
        XCTAssertEqual(try BurrowState.decode(Data(sample.utf8)).allCrashes, [])
    }

    func testOtherTweaksLoadedInACrashedProcess() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        func crash(_ bundle: String?, _ process: String, suspect: String?, inReport: [String]) throws -> BurrowState.Crash {
            let bundleJSON = bundle.map { #""\#($0)""# } ?? "null"
            let suspectJSON = suspect.map { #""\#($0)""# } ?? "null"
            let report = inReport.map { #""\#($0)""# }.joined(separator: ",")
            let json = #"{"bundleIdentifier":\#(bundleJSON),"process":"\#(process)","tweak":\#(suspectJSON),"tweaks":[\#(report)],"packages":{},"frames":[]}"#
            return try JSONDecoder().decode(BurrowState.Crash.self, from: Data(json.utf8))
        }
        // SpringBoard: Foo was in the report, though it is off there now;
        // Choicy loads into every process. Bar is the suspect.
        let springboard = try crash("com.apple.springboard", "SpringBoard", suspect: "Bar", inReport: ["Bar", "Foo"])
        XCTAssertEqual(state.otherTweaks(loadingInto: springboard), ["Choicy", "Foo Tweak"])
        // An app: every-app tweaks load into it; Web's filter names
        // Preferences, but Web is the suspect.
        let preferences = try crash("com.apple.Preferences", "Preferences", suspect: "Web", inReport: ["Web"])
        XCTAssertEqual(state.otherTweaks(loadingInto: preferences), ["Bar", "Choicy"])
        // The bank app: FooApp, of Foo Tweak, by name.
        let bank = try crash("com.example.bank", "Bank", suspect: "Bar", inReport: ["Bar"])
        XCTAssertEqual(state.otherTweaks(loadingInto: bank), ["Choicy", "Foo Tweak"])
        // A daemon with every tweak off now: only what the report showed.
        let daemon = try crash(nil, "backboardd", suspect: nil, inReport: ["Choicy"])
        XCTAssertEqual(state.otherTweaks(loadingInto: daemon), ["Choicy"])
    }

    func testGroupsByPackage() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        // The two tweaks of com.example.foo are one group, under its name.
        XCTAssertEqual(state.tweakGroups.map(\.title), ["Bar", "Choicy", "Foo Tweak", "Nothing", "Web"])
        XCTAssertEqual(state.tweakGroups[2].id, "com.example.foo")
        XCTAssertEqual(state.tweakGroups[2].tweaks.map(\.name), ["Foo", "FooApp"])
        XCTAssertEqual(state.tweakGroups[0].id, "tweak:Bar")
    }

    func testReach() throws {
        let state = try BurrowState.decode(Data(sample.utf8))
        let tweaks = Dictionary(uniqueKeysWithValues: state.tweaks.map { ($0.name, $0) })
        let apps: Set<String> = ["com.apple.Preferences", "com.example.bank"]
        XCTAssertEqual(tweaks["Foo"]?.reach, .named)
        XCTAssertEqual(tweaks["Foo"]?.namedTargets, ["com.apple.springboard"])
        XCTAssertEqual(tweaks["Foo"]?.mayLoadIntoAnyApp(installedApps: apps), false)
        XCTAssertEqual(tweaks["Bar"]?.reach, .everyApp)
        XCTAssertEqual(tweaks["Bar"]?.namedTargets, [])
        XCTAssertEqual(tweaks["Web"]?.reach, .named)
        XCTAssertEqual(tweaks["Web"]?.namedTargets, ["com.apple.WebKit", "Preferences"])
        XCTAssertEqual(tweaks["Web"]?.mayLoadIntoAnyApp(installedApps: apps), true)
        XCTAssertEqual(tweaks["Choicy"]?.reach, .everyProcess)
        XCTAssertEqual(tweaks["Nothing"]?.reach, .nothing)
        XCTAssertEqual(tweaks["Nothing"]?.mayLoadIntoAnyApp(installedApps: apps), false)
    }

    func testWhenSettingsCannotChange() throws {
        var state = try BurrowState.decode(Data(sample.utf8))
        state.loader = "ElleKit"
        XCTAssertFalse(state.canChangeSettings)
        state.loader = "Burrow"
        state.settings = "invalid"
        XCTAssertFalse(state.canChangeSettings)
        state.settings = "none"
        XCTAssertTrue(state.canChangeSettings)
        state.format = 2
        XCTAssertFalse(state.canChangeSettings)
    }

    func testReadingOutput() throws {
        // A line a library wrote before the report does not get in the way.
        let output = "objc[123]: Class Foo is implemented in both A and B.\n" + sample + "\n"
        guard case .success(let state) = BurrowState.decode(output: output) else {
            return XCTFail("the report was not read")
        }
        XCTAssertEqual(state.tweaks.count, 6)

        // A Bool written as 1 says which key.
        let numbers = sample.replacingOccurrences(of: "\"daemonRunning\":true", with: "\"daemonRunning\":1")
        guard case .failure(let error) = BurrowState.decode(output: numbers) else {
            return XCTFail("1 was read as a Bool")
        }
        XCTAssertTrue(error.detail.hasPrefix("daemonRunning: "), error.detail)

        guard case .failure(let missing) = BurrowState.decode(output: "usage: burrowctl status") else {
            return XCTFail("text was read as a report")
        }
        XCTAssertTrue(missing.detail.hasPrefix("burrowctl printed no report"))
    }

    func testWentBack() throws {
        let text = sample.replacingOccurrences(of: "\"wentBack\":null",
                                               with: "\"wentBack\":{\"date\":\"2026-11-18T10:00:00Z\",\"reason\":\"SpringBoard crashed twice\"}")
        let state = try BurrowState.decode(Data(text.utf8))
        XCTAssertEqual(state.wentBack?.reason, "SpringBoard crashed twice")
        XCTAssertNotNil(state.wentBack?.date)
    }
}
