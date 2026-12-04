// SPDX-License-Identifier: Apache-2.0

import SwiftUI
import UIKit

/// A change Codling made, kept so that it can be undone: the packages
/// before and after it, and the versions it backed up.
struct ChangeRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let title: String
    let before: [String: String]
    let after: [String: String]
    /// Package name to the version the helper backed up before the change.
    let backups: [String: String]
    /// The names of the packages the change touched, as lists showed them,
    /// so that undoing it names a package no list knows any more, such as
    /// one converted for RootHide. Records from before Codling kept them
    /// have none.
    var names: [String: String]? = nil
}

/// The changes Codling made, newest last, in Application Support.
enum ChangeHistory {
    static let limit = 20

    private static var url: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("com.nexusjb.codling/history.json")
    }

    static func load() -> [ChangeRecord] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ChangeRecord].self, from: data)) ?? []
    }

    static func save(_ records: [ChangeRecord]) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(Array(records.suffix(limit))).write(to: url, options: .atomic)
    }
}

/// The changes the user has asked for, and their review and application:
/// apt works out the full change, the user confirms it, the helper backs up
/// what the change removes or replaces, and then makes it. Every change is
/// recorded so that the last one can be undone.
@MainActor
final class QueueModel: ObservableObject {
    struct Item: Identifiable, Equatable {
        let operation: PackageOperation
        /// The package's name as lists show it.
        let name: String
        /// For a package the user bought: where to download it, which the
        /// review does before asking apt.
        var purchase: PurchaseRequest?

        var id: String { operation.package }
    }

    enum Phase: Equatable {
        case editing
        case preparing(String)
        /// notes: what the user should know before confirming.
        case review(AptPlan, warnings: [AptDiagnosis], notes: [String])
        /// apt could not work out the change.
        case blocked([AptDiagnosis], output: String)
        case applying(String)
        case finished(succeeded: Bool, plan: AptPlan, diagnoses: [AptDiagnosis], output: String, notes: [String])
    }

    @Published private(set) var items: [Item] = [] {
        didSet {
            if items.isEmpty {
                notice = nil
            }
        }
    }
    /// A note about what is queued, shown over it and in its review, such as
    /// the essentials Codling offers on its first launch. It goes when the
    /// queue empties.
    @Published var notice: String?
    /// The settings each package the review removes would leave behind.
    @Published private(set) var leftovers: [String: SettingsLeftovers] = [:]
    /// The packages whose settings the user chose to remove too.
    @Published var clearsSettings: Set<String> = []
    /// The names of the last change's packages, which a removed package
    /// no longer has among the installed ones.
    @Published private(set) var appliedNames: [String: String] = [:]
    /// What went as asked besides apt's change, such as removed settings.
    @Published private(set) var doneNotes: [String] = []
    /// Where install results go, when the user shares them.
    weak var reports: ReportsModel?
    @Published private(set) var phase: Phase = .editing
    @Published private(set) var restarting = false
    @Published private(set) var history: [ChangeRecord] = ChangeHistory.load()
    /// The title of the change the queue undoes, while it does.
    @Published private(set) var undoing: String?
    private var undoNotes: [String] = []
    /// The operations the last review asked apt about, with bought packages
    /// as their checked downloads; what apply makes.
    private var reviewed: [PackageOperation] = []
    /// The packages the last review installs from a file the user opened,
    /// which apt names local-deb, as it does a backup.
    @Published private(set) var fromFiles: Set<String> = []
    /// Whether the last change has a tweak, theme or library that SpringBoard
    /// loads, so that it takes effect once SpringBoard restarts.
    @Published private(set) var needsRespring = false
    /// Downloads bought packages; set when the app starts.
    weak var accounts: PaymentAccounts?
    /// The sources and their index, for downloading a package apt refused
    /// (downloadRefused); set when the app starts.
    weak var sources: SourcesModel?

    // apt's lists, brought up to date in the background (AptListsFreshness).
    private var lists = AptListsFreshness()
    /// The sources apt reads, as Codling last saw them.
    private var sourceAddresses: [String] = []
    /// apt-get update under way in the background; a review waits for it.
    private var listsUpdate: Task<Void, Never>?
    /// Another update is due once the current one, or the change apt is
    /// making, is over.
    private var listsUpdateDue = false
    /// What the last apt-get update said about sources it could not read.
    private var listsWarnings: [AptDiagnosis] = []
    /// What the last apt-get update reported, even when it exited 0: apt
    /// only warns when it cannot reach a source, and exits 0.
    private var listsProblems: [AptDiagnosis] = []
    /// What that apt-get update printed, when it reported a problem.
    private var listsOutput = ""
    /// Whether the last apt-get update read nothing, because another apt-get
    /// held apt's lock.
    private var listsLocked: Bool { listsWarnings.contains { $0.id == "lock-held" } }
    /// Whether apt's lists were read again after a download for this review
    /// failed. They are read again once: a second failure stands.
    private var listsReadAgain = false
    /// Counts the times apt read its lists, so that a change reviewed with
    /// older lists is worked out again before it is made.
    private var listsGeneration = 0
    /// listsGeneration when the review on screen was worked out.
    private var reviewedGeneration = 0
    private static let listsUpdatedKey = "AptListsUpdatedAt"
    private static let listsSourcesKey = "AptListsSources"

    init() {
        // apt's lists outlive Codling: a review soon after it opens again
        // can use them as they are.
        let defaults = UserDefaults.standard
        if let date = defaults.object(forKey: Self.listsUpdatedKey) as? Date,
           let sources = defaults.stringArray(forKey: Self.listsSourcesKey) {
            lists.recordUpdate(at: date, sources: sources)
        }
    }

    var lastChange: ChangeRecord? { history.last }

    func contains(_ package: String) -> Bool {
        items.contains { $0.id == package }
    }

    func operation(for package: String) -> PackageOperation? {
        items.first { $0.id == package }?.operation
    }

    /// Queues an operation; a package is queued once, so a new operation
    /// replaces an earlier one for the same package.
    func add(_ operation: PackageOperation, name: String, purchase: PurchaseRequest? = nil) {
        guard operation.isValid else { return }
        if undoing != nil {
            items = []
            undoing = nil
        }
        reviewed = []
        items.removeAll { $0.id == operation.package }
        items.append(Item(operation: operation, name: name, purchase: purchase))
        if case .finished = phase {
            phase = .editing
        }
    }

    /// Queues an operation from a screen outside the queue, which then opens
    /// to review it. A review on screen is of the queue before it, so the
    /// queue goes back to editing first.
    func addForReview(_ operation: PackageOperation, name: String) {
        switch phase {
        case .review, .blocked: backToEditing()
        default: break
        }
        add(operation, name: name)
    }

    /// apt is at work, so nothing more can be queued for now.
    var isBusy: Bool {
        switch phase {
        case .preparing, .applying: return true
        default: return restarting
        }
    }

    func remove(_ package: String) {
        reviewed = []
        items.removeAll { $0.id == package }
        if items.isEmpty {
            undoing = nil
        }
    }

    func remove(atOffsets offsets: IndexSet) {
        reviewed = []
        items.remove(atOffsets: offsets)
        if items.isEmpty {
            undoing = nil
        }
    }

    func backToEditing() {
        reviewed = []
        listsReadAgain = false
        defer { updateListsInBackground() }
        if undoing != nil, case .review = phase {
            items = []
            undoing = nil
        }
        if case .blocked = phase, undoing != nil {
            items = []
            undoing = nil
        }
        phase = .editing
    }

    /// Queues what takes the device back to before the last change, and
    /// reviews it.
    func undoLastChange(names known: [String: String]) async {
        guard let record = lastChange else { return }
        // What the lists know now, then what they showed at the change.
        let names = known.merging(record.names ?? [:]) { current, _ in current }
        let plan = UndoPlanner.plan(before: record.before, after: record.after, backups: record.backups)
        undoNotes = plan.missing.isEmpty ? [] : [
            "These packages cannot be put back as they were, because no backup of them was made: "
                + plan.missing.map { names[$0] ?? $0 }.joined(separator: ", ") + ".",
        ]
        items = plan.operations.filter(\.isValid).map { Item(operation: $0, name: names[$0.package] ?? $0.package) }
        undoing = record.title
        if items.isEmpty {
            phase = .review(AptPlan(), warnings: [], notes: undoNotes)
            return
        }
        await review()
    }

    // MARK: apt's lists

    /// The sources apt reads, as Codling found them at launch.
    func sourcesKnown(_ addresses: [String]) {
        sourceAddresses = addresses.sorted()
    }

    /// Codling refreshed, added or removed sources: apt's lists are brought
    /// up to date in the background, so that a review need not wait.
    func sourcesChanged(_ addresses: [String]) {
        sourceAddresses = addresses.sorted()
        listsUpdateDue = true
        updateListsInBackground()
    }

    /// Starts the update that is due, unless one is under way or the queue is
    /// being reviewed or applied: apt's lists stay as the review read them,
    /// and apt-get holds apt's lock. It starts after them.
    private func updateListsInBackground() {
        guard listsUpdateDue, listsUpdate == nil else { return }
        switch phase {
        case .preparing, .review, .applying:
            return
        case .editing, .blocked, .finished:
            break
        }
        listsUpdate = Task {
            while listsUpdateDue {
                listsUpdateDue = false
                _ = await updateListsNow()
            }
            listsUpdate = nil
        }
    }

    /// Runs apt-get update. Sources that could not be read keep their last
    /// lists, and their warnings show in the review. Returns the helper's
    /// failure when apt could not run at all. While another apt-get holds
    /// apt's lock, apt reads nothing: the lists stay as old as they were.
    private func updateListsNow() async -> RootHelper.Failure? {
        let sources = sourceAddresses
        switch await Task.detached(priority: .userInitiated, operation: { RootHelper.updateLists() }).value {
        case .failure(let failure):
            return failure
        case .success(let result):
            listsWarnings = result.status == 0 ? [] : AptDiagnostics.diagnose(result.output)
            listsProblems = AptDiagnostics.diagnose(result.output)
            listsOutput = listsProblems.isEmpty ? "" : result.output
            if listsLocked {
                return nil
            }
            listsGeneration += 1
            let date = Date()
            lists.recordUpdate(at: date, sources: sources)
            UserDefaults.standard.set(date, forKey: Self.listsUpdatedKey)
            UserDefaults.standard.set(lists.sources, forKey: Self.listsSourcesKey)
            return nil
        }
    }

    // MARK: Review and apply

    /// Downloads the packages the user bought, then asks apt what the queue
    /// would do, with apt's lists as they are. They are read again first
    /// only when they are older than AptListsFreshness.window, and after
    /// apt's answer only when it shows them out of date (listsLookOutOfDate).
    /// The review does not wait for an update under way in the background:
    /// if apt reads its lists before the change is made, apply works the
    /// change out again.
    func review() async {
        let queued = items
        guard !queued.isEmpty else { return }
        reviewed = []
        listsReadAgain = false
        defer { updateListsInBackground() }
        // The review uses apt's lists as they are, and reads them again only
        // when apt's answer shows that they are out of date
        // (listsLookOutOfDate), or when they are older than the window. A
        // removal or a file the user opened needs no lists at all.
        let fromSources = queued.contains { Self.comesFromSources($0.operation) }
        var updated = false
        if fromSources && !lists.isFresh(now: Date(), sources: sourceAddresses) {
            if let failure = await bringListsUpToDate() {
                phase = .blocked([], output: failure.message)
                return
            }
            updated = true
        }
        // When a refresh in this review could not reach the servers, apt's
        // answer is explained by that (AptDiagnostics.afterRefresh).
        var refreshed: [AptDiagnosis] = updated ? listsProblems : []
        var refreshOutput = updated ? listsOutput : ""
        // Bought packages come from their provider's single-use address,
        // after apt's lists are fresh, as the helper checks each download
        // against the hash they list.
        var operations: [PackageOperation] = []
        for item in queued {
            guard let purchase = item.purchase, case .install(let package) = item.operation else {
                operations.append(item.operation)
                continue
            }
            phase = .preparing("Downloading \(item.name) from \(purchase.providerName)")
            do {
                guard let accounts else {
                    throw PaymentProvider.Failure(message: "Codling cannot download bought packages right now.")
                }
                do {
                    try await accounts.fetch(package: package, name: item.name, request: purchase)
                } catch where !updated {
                    // The helper checks the download against apt's lists,
                    // which may not have this version yet.
                    if let failure = await bringListsUpToDate() {
                        throw PaymentProvider.Failure(message: failure.message)
                    }
                    updated = true
                    refreshed = listsProblems
                    refreshOutput = listsOutput
                    phase = .preparing("Downloading \(item.name) from \(purchase.providerName)")
                    try await accounts.fetch(package: package, name: item.name, request: purchase)
                }
                operations.append(.purchased(package, version: purchase.version))
            } catch {
                let message = (error as? PaymentProvider.Failure)?.message ?? "\(error)"
                phase = .blocked([], output: "\(item.name) could not be downloaded: \(message)")
                return
            }
        }

        phase = .preparing("Working out the changes")
        let planned = operations
        var simulation = await Task.detached(priority: .userInitiated) { RootHelper.simulate(planned) }.value
        if !updated, case .success(let result) = simulation,
           await listsLookOutOfDate(result, operations: planned) {
            if let failure = await bringListsUpToDate() {
                phase = .blocked([], output: failure.message)
                return
            }
            refreshed = listsProblems
            refreshOutput = listsOutput
            phase = .preparing("Working out the changes")
            simulation = await Task.detached(priority: .userInitiated) { RootHelper.simulate(planned) }.value
        }
        show(simulation, operations: planned, notes: undoing == nil ? [] : undoNotes, refresh: refreshed,
             refreshOutput: refreshOutput)
    }

    /// Whether apt needs its lists of what sources offer for the operation.
    /// A removal works from what is installed, and a file the user opened
    /// brings its own package; only its dependencies may come from sources.
    private static func comesFromSources(_ operation: PackageOperation) -> Bool {
        switch operation {
        case .remove, .file: return false
        case .install, .reinstall, .restore, .purchased: return true
        }
    }

    /// Whether apt's answer shows that its lists are older than the sources,
    /// as when a source published something after apt read them:
    /// - apt does not know a package, or a version that one needs;
    /// - apt would change nothing for a package the queue installs from its
    ///   sources, or install an older version than Codling's index offers.
    private func listsLookOutOfDate(_ result: RootHelper.CommandResult, operations: [PackageOperation]) async -> Bool {
        guard operations.contains(where: { !$0.isRemoval }) else { return false }
        if result.status != 0 {
            return AptListsFreshness.mentionsMissingPackage(result.output)
                || AptListsFreshness.mentionsUnknownDependency(result.output)
        }
        let installs = operations.compactMap { operation -> String? in
            if case .install(let package) = operation { return package }
            return nil
        }
        guard !installs.isEmpty else { return false }
        let plan = AptPlan.parse(result.output)
        if plan.isEmpty {
            return true
        }
        guard let store = sources?.store else { return false }
        var offered: [String: String] = [:]
        for package in installs {
            let versions = ((try? await store.offers(of: package)) ?? []).map(\.version)
            if let newest = versions.max(by: { DebianVersion($0) < DebianVersion($1) }) {
                offered[package] = newest
            }
        }
        return AptListsFreshness.installsOlder(plan, than: offered)
    }

    /// Runs apt-get update for the review, or waits for the one under way in
    /// the background. Returns the helper's failure when apt could not run.
    private func bringListsUpToDate() async -> RootHelper.Failure? {
        phase = .preparing("Updating apt's package lists")
        if let running = listsUpdate {
            await running.value
            return nil
        }
        listsUpdateDue = false
        return await updateListsNow()
    }

    /// The review, or why apt cannot make the change.
    private func show(_ simulation: Result<RootHelper.CommandResult, RootHelper.Failure>, operations: [PackageOperation],
                      notes: [String], refresh: [AptDiagnosis] = [], refreshOutput: String = "") {
        switch simulation {
        case .failure(let failure):
            phase = .blocked([], output: failure.message)
        case .success(let result) where result.status != 0:
            let found = AptDiagnostics.diagnose(result.output)
            let diagnoses = AptDiagnostics.afterRefresh(found, refresh: refresh)
            // When the refresh explains it, what apt said shows the refresh too.
            let output = diagnoses == found ? result.output : refreshOutput + "\n" + result.output
            phase = .blocked(diagnoses, output: output)
        case .success(let result):
            reviewed = operations
            reviewedGeneration = listsGeneration
            fromFiles = Set(operations.compactMap { operation in
                if case .file(let package, _) = operation { return package }
                return nil
            })
            phase = .review(AptPlan.parse(result.output), warnings: listsWarnings, notes: notes)
        }
    }

    /// Reads, before anything is removed, the settings the plan's removals
    /// would leave behind. A choice for a package the plan no longer
    /// removes is dropped.
    func findSettings(for plan: AptPlan, statusPath: String?, installed: Set<String>) async {
        let removed = plan.changes(.remove).map(\.package)
        let found = await Task.detached(priority: .userInitiated) {
            SettingsCleanup.find(packages: removed, statusPath: statusPath, installed: installed)
        }.value
        leftovers = found
        clearsSettings = clearsSettings.filter { found[$0]?.removable.isEmpty == false }
    }

    /// Removes the settings the user chose, for packages the change did
    /// remove: what was removed, and what could not be.
    private func removeChosenSettings(stillInstalled: Set<String>,
                                      names: [String: String]) async -> (done: [String], problems: [String]) {
        var done: [String] = []
        var problems: [String] = []
        for package in clearsSettings.sorted() where !stillInstalled.contains(package) {
            guard let settings = leftovers[package] else { continue }
            let name = names[package] ?? package
            var failures: [String] = []
            for item in settings.removable {
                if let problem = await SettingsCleanup.remove(item) {
                    failures.append("\(item.shortName): \(problem)")
                }
            }
            if failures.isEmpty {
                done.append("Removed what \(name) left behind.")
            } else {
                problems.append("Some of what \(name) left behind could not be removed: \(failures.joined(separator: "; ")).")
            }
        }
        clearsSettings = []
        leftovers = [:]
        return (done, problems)
    }

    /// Backs up what the change removes or replaces, makes the reviewed
    /// change, and records it.
    func apply(_ plan: AptPlan, installed: InstalledPackagesModel, statusPath: String?, names: [String: String]) async {
        var operations = reviewed.isEmpty ? items.map(\.operation) : reviewed
        appliedNames = names
        doneNotes = []
        UIApplication.shared.isIdleTimerDisabled = true
        // Asks iOS for time to finish if the user leaves Codling meanwhile.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Apply package changes")
        defer {
            UIApplication.shared.endBackgroundTask(background)
            UIApplication.shared.isIdleTimerDisabled = false
        }

        // An update under way could change what apt installs from sources.
        if operations.contains(where: Self.comesFromSources), let running = listsUpdate {
            phase = .applying("Waiting for apt's package lists")
            await running.value
        }
        // apt read its lists again after the review, as the review no longer
        // waits for an update under way: the change is made only if apt
        // still works out the same one.
        if listsGeneration != reviewedGeneration {
            phase = .applying("Working out the changes")
            let current = operations
            let simulation = await Task.detached(priority: .userInitiated) { RootHelper.simulate(current) }.value
            let same: Bool
            if case .success(let result) = simulation, result.status == 0 {
                same = AptPlan.parse(result.output).changes == plan.changes
            } else {
                same = false
            }
            if !same {
                show(simulation, operations: current,
                     notes: ["apt read its package lists again while you reviewed, and the change is not the same any more. Nothing was installed yet; check it and confirm again."])
                return
            }
            reviewedGeneration = listsGeneration
        }

        // apt checks signatures only when it really installs, not in the
        // review's simulation. Downloading first runs that check before
        // anything changes, and leaves the archives in apt's cache for the
        // change itself.
        // The user saw these packages flagged and confirmed them anyway.
        let consented = !plan.unauthenticated.isEmpty
        // What Codling downloaded itself, when apt refused a server.
        var downloaded: RefusedDownloads?
        download: while true {
            phase = .applying("Downloading the packages")
            let current = operations
            let download = await Task.detached(priority: .userInitiated) {
                RootHelper.download(current, trustUnsigned: consented, allowRemovals: plan.removesPackages)
            }.value
            switch download {
            case .failure(let failure):
                phase = .finished(succeeded: false, plan: plan, diagnoses: [], output: failure.message, notes: [])
                updateListsInBackground()
                return
            case .success(let result) where result.status != 0:
                let unsigned = AptPlan.parse(result.output).unauthenticated
                if !unsigned.isEmpty && !consented {
                    // Nothing was downloaded or changed: the user decides.
                    var flagged = plan
                    flagged.unauthenticated = unsigned
                    phase = .review(flagged, warnings: listsWarnings,
                                    notes: ["apt cannot verify some of these packages, because their sources are not signed. Confirm again to install them anyway."])
                    return
                }
                if downloaded == nil {
                    let refused = await downloadRefused(result.output, plan: plan, operations: operations, names: names)
                    downloaded = refused
                    if !refused.taken.isEmpty {
                        // apt takes them from its cache, after checking them
                        // as any other download.
                        operations = refused.operations
                        continue download
                    }
                }
                if await reviewAgain(afterFailedDownload: result.output, operations: operations) {
                    updateListsInBackground()
                    return
                }
                phase = .finished(succeeded: false, plan: plan, diagnoses: downloadDiagnoses(result.output),
                                  output: result.output, notes: downloaded?.problems ?? [])
                updateListsInBackground()
                return
            default:
                break download
            }
        }

        phase = .applying("Reading the installed packages")
        await installed.load(statusPath: statusPath)
        let before = installed.versions

        var notes: [String] = downloaded?.note.map { [$0] } ?? []
        var backups: [String: String] = [:]
        let replaced = plan.changes.filter { $0.kind != .install }.map(\.package).filter { before[$0] != nil }
        if !replaced.isEmpty {
            phase = .applying("Backing up what the change removes or replaces, for undo")
            let report = await Task.detached(priority: .userInitiated) { RootHelper.backup(replaced) }.value
            switch report {
            case .failure(let failure):
                notes.append("No backups could be made, so undo cannot put back what this change removed or replaced: \(failure.message)")
            case .success(let report):
                for entry in report.backups {
                    if entry.file != nil {
                        backups[entry.package] = entry.version
                    } else {
                        notes.append("Undo cannot put back \(names[entry.package] ?? entry.package): \(entry.error ?? "its backup failed").")
                    }
                }
            }
        }

        // The files of what the change replaces or removes: dpkg forgets
        // them once it is done.
        let changed = plan.changes.map(\.package)
        let filesBefore = Self.files(of: changed.filter { before[$0] != nil }, statusPath: statusPath)

        phase = .applying("Applying the changes. This can take a few minutes; keep Codling open.")
        let result = await Task.detached(priority: .userInitiated) {
            RootHelper.apply(operations, trustUnsigned: !plan.unauthenticated.isEmpty, allowRemovals: plan.removesPackages)
        }.value
        await installed.load(statusPath: statusPath)
        let after = installed.versions
        needsRespring = RespringNeed.needed(files: filesBefore
            + Self.files(of: changed.filter { after[$0] != nil }, statusPath: statusPath))

        // Even a change that failed half way is recorded, so that undo can
        // take back what it did.
        if after != before {
            let title = undoing.map(Self.undoTitle) ?? Self.title(plan, names: names)
            let touched = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
            let touchedNames = names.filter { touched.contains($0.key) && $0.value != $0.key }
            history.append(ChangeRecord(id: UUID(), date: Date(), title: title, before: before, after: after,
                                        backups: backups, names: touchedNames.isEmpty ? nil : touchedNames))
            history = Array(history.suffix(ChangeHistory.limit))
            ChangeHistory.save(history)
        }

        // apt downloads before it changes anything, so a failed download
        // changed nothing.
        if case .success(let command) = result, command.status != 0, after == before,
           await reviewAgain(afterFailedDownload: command.output, operations: operations) {
            updateListsInBackground()
            return
        }

        switch result {
        case .failure(let failure):
            phase = .finished(succeeded: false, plan: plan, diagnoses: [], output: failure.message, notes: notes)
        case .success(let command):
            let succeeded = command.status == 0
            let diagnoses = succeeded ? [] : downloadDiagnoses(command.output)
            if succeeded {
                let cleaned = await removeChosenSettings(stillInstalled: Set(after.keys), names: names)
                doneNotes = cleaned.done
                notes += cleaned.problems
            }
            phase = .finished(succeeded: succeeded, plan: plan, diagnoses: diagnoses, output: command.output, notes: notes)
            reports?.sendInstallResults(plan: plan, succeeded: succeeded, diagnoses: diagnoses)
            if succeeded {
                items = []
                undoing = nil
                reviewed = []
            }
        }
        updateListsInBackground()
    }

    /// apt could not download a package the review showed, as when a source
    /// replaced the file that apt's lists name. Reads the lists again and
    /// reviews the change again, once per review, and returns true. Returns
    /// false when the failure stands: the server could not be reached or
    /// trusted, apt could not read the lists, or the lists were read again
    /// already.
    private func reviewAgain(afterFailedDownload output: String, operations: [PackageOperation]) async -> Bool {
        guard !listsReadAgain, AptListsFreshness.mentionsFailedDownload(output),
              !AptListsFreshness.mentionsConnectionFailure(output) else {
            return false
        }
        listsReadAgain = true
        lists.invalidate()
        UserDefaults.standard.removeObject(forKey: Self.listsUpdatedKey)
        phase = .preparing("A download failed. Updating apt's package lists")
        guard await updateListsNow() == nil, !listsLocked else {
            return false
        }
        phase = .preparing("Working out the changes")
        let simulation = await Task.detached(priority: .userInitiated) { RootHelper.simulate(operations) }.value
        show(simulation, operations: operations,
             notes: ["A package could not be downloaded, so Codling read the sources again in case one changed its files. Nothing was installed yet; confirm again."])
        return true
    }

    /// What downloadRefused did: the operations with each package it
    /// downloaded as a checked download, their names, and what went wrong.
    private struct RefusedDownloads {
        var operations: [PackageOperation]
        var taken: [String] = []
        var hosts: Set<String> = []
        var problems: [String] = []

        /// What the finished change tells the user.
        var note: String? {
            guard !taken.isEmpty else { return nil }
            let servers = hosts.sorted().joined(separator: ", ")
            let certificates = hosts.count == 1 ? "the certificate of \(servers)" : "the certificates of \(servers)"
            let trusted = hosts.count == 1 ? "it" : "them"
            let packages = taken.count == 1 ? "it" : "them"
            return "apt does not trust \(certificates), so Codling downloaded \(taken.joined(separator: ", ")) "
                + "itself, as iOS trusts \(trusted), and checked \(packages) against the SHA256 hash apt lists."
        }
    }

    /// apt would not download some packages because it could not verify the
    /// HTTPS certificates of their servers (UntrustedServers). For each
    /// package the queue installs, Codling downloads the version apt chose
    /// from the address its index lists, with iOS, which may trust the
    /// server. The helper keeps the file only when it matches the SHA256 hash
    /// apt lists for that version, as with a purchase (take-purchase); apt
    /// then takes it from its cache. Packages apt adds itself, such as
    /// dependencies, are left to apt.
    private func downloadRefused(_ output: String, plan: AptPlan, operations: [PackageOperation],
                                 names: [String: String]) async -> RefusedDownloads {
        var result = RefusedDownloads(operations: operations)
        let refused = UntrustedServers.refusedAddresses(in: output)
        guard !refused.isEmpty, let sources, let store = sources.store else {
            return result
        }
        for (index, operation) in operations.enumerated() {
            guard case .install(let package) = operation,
                  let version = plan.changes.first(where: {
                      $0.package == package && ($0.kind == .install || $0.kind == .upgrade)
                  })?.version,
                  let destination = PurchaseInbox.file(package: package, version: version) else {
                continue
            }
            // The address of that version in a source apt refused.
            var address: URL?
            for offer in (try? await store.offers(of: package)) ?? [] {
                guard let info = sources.info(for: offer.source),
                      let records = try? await store.versions(of: package, source: offer.source),
                      let record = records.first(where: { $0.version == version }),
                      let url = info.url(record.filename),
                      refused.contains(UntrustedServers.address(url.absoluteString)) else {
                    continue
                }
                address = url
                break
            }
            guard let address else { continue }
            let name = names[package] ?? items.first(where: { $0.operation.package == package })?.name ?? package
            phase = .applying("Downloading \(name)")
            do {
                try await sources.downloadFile(address, to: destination)
            } catch {
                let message = (error as? RefreshError)?.message ?? RefreshError.describe(error)
                result.problems.append("Codling could not download \(name) itself either: \(message)")
                continue
            }
            let taken = await Task.detached(priority: .userInitiated) {
                RootHelper.takePurchase(package, version: version)
            }.value
            if case .failure(let failure) = taken {
                result.problems.append("\(name): \(failure.message)")
                continue
            }
            result.operations[index] = .purchased(package, version: version)
            result.taken.append(name)
            if let host = address.host {
                result.hosts.insert(host)
            }
        }
        return result
    }

    /// What went wrong in a failed download or change, with the lock that
    /// kept apt from reading its lists again, when another apt-get held it.
    private func downloadDiagnoses(_ output: String) -> [AptDiagnosis] {
        let found = AptDiagnostics.diagnose(output)
        let lock = listsLocked && AptListsFreshness.mentionsFailedDownload(output) && !found.contains { $0.id == "lock-held" }
            ? listsWarnings.filter { $0.id == "lock-held" } : []
        return found + lock
    }

    /// The files dpkg lists for these packages.
    private static func files(of packages: [String], statusPath: String?) -> [String] {
        guard let statusPath else { return [] }
        return packages.flatMap { PackageFiles.listed($0, statusPath: statusPath) }
    }

    /// Undoing a change titles the undo after it; undoing an undo makes
    /// the first change again, so it takes that change's title back.
    static func undoTitle(_ undone: String) -> String {
        let prefix = "Undo of: "
        return undone.hasPrefix(prefix) ? String(undone.dropFirst(prefix.count)) : prefix + undone
    }

    /// "Installed jq and 2 more", from what the plan changed.
    static func title(_ plan: AptPlan, names: [String: String]) -> String {
        guard let first = plan.changes.first else { return "No change" }
        let verb: String
        switch first.kind {
        case .install: verb = "Installed"
        case .upgrade: verb = "Upgraded"
        case .reinstall: verb = "Reinstalled"
        case .downgrade: verb = "Downgraded"
        case .remove: verb = "Removed"
        }
        let name = names[first.package] ?? first.package
        let others = plan.changes.count - 1
        return others == 0 ? "\(verb) \(name)" : "\(verb) \(name) and \(others) more"
    }

    func restartSpringBoard() async {
        restarting = true
        await Respring.now()
        restarting = false
    }
}

/// The Queue tab: what is queued, then the review, then the result. The
/// queue bar opens the same in a sheet, with close, and starts the review.
struct QueueView: View {
    let environment: RuntimeEnvironment
    @ObservedObject var queue: QueueModel
    /// Closes the sheet; nil in the Queue tab.
    var close: (() -> Void)?
    @EnvironmentObject private var installed: InstalledPackagesModel

    var body: some View {
        NavigationView {
            if let close {
                content
                    .navigationTitle("Queue")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close", action: close)
                                .disabled(busy)
                        }
                    }
            } else {
                content
                    .navigationTitle("Queue")
                    .systemButton()
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(busy)
        .task {
            if close != nil, queue.phase == .editing, !queue.items.isEmpty {
                await queue.review()
            }
        }
    }

    /// apt is at work: the sheet stays until it is done.
    private var busy: Bool {
        switch queue.phase {
        case .preparing, .applying: return true
        default: return queue.restarting
        }
    }

    @ViewBuilder
    private var content: some View {
        switch queue.phase {
        case .editing:
            editing
        case .preparing(let message):
            progress(message)
        case .review(let plan, let warnings, let notes):
            ReviewView(plan: plan, warnings: warnings, notes: notes, notice: queue.notice, undoing: queue.undoing, names: names,
                       fromFiles: queue.fromFiles, leftovers: queue.leftovers, clearsSettings: $queue.clearsSettings,
                       onCancel: { queue.backToEditing() }) {
                Task { await queue.apply(plan, installed: installed, statusPath: environment.dpkgStatusPath, names: names) }
            }
            .task(id: plan) {
                await queue.findSettings(for: plan, statusPath: environment.dpkgStatusPath,
                                         installed: Set(installed.versions.keys))
            }
        case .blocked(let diagnoses, let output):
            ScrollView {
                VStack(spacing: 12) {
                    Card(padding: 14) {
                        ToolHeader(symbol: "xmark.octagon", color: .red, title: "apt cannot make this change") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(diagnoses, id: \.line) { diagnosis in
                                    DiagnosisView(diagnosis: diagnosis, showsFix: false) { _ in }
                                }
                                OutputText(title: "What apt said", output: output)
                            }
                        }
                        Button("Back to the Queue") { queue.backToEditing() }
                            .buttonStyle(TintedButtonStyle())
                            .padding(.top, 12)
                    }
                }
                .toolColumn()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(WallBackground())
        case .applying(let message):
            progress(message)
        case .finished(let succeeded, let plan, let diagnoses, let output, let notes):
            finished(succeeded: succeeded, plan: plan, diagnoses: diagnoses, output: output, notes: notes)
        }
    }

    private var editing: some View {
        ScrollView {
            VStack(spacing: 12) {
                queueCard
                if let last = queue.lastChange {
                    lastChangeCard(last)
                }
            }
            .toolColumn()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(WallBackground())
    }

    /// What is queued, a button to take each off, and the review.
    private var queueCard: some View {
        Card(padding: 14) {
            ToolHeader(symbol: "tray.and.arrow.down", color: .blue, title: "Queue") {
                if queue.items.isEmpty {
                    Text("Nothing is queued")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                    ToolNote(text: "Install, upgrade or remove packages from their pages, and they wait here until you review them.")
                        .padding(.top, 2)
                } else {
                    StatusLine(symbol: "clock.fill",
                               text: queue.items.count == 1 ? "1 change waiting" : "\(queue.items.count) changes waiting",
                               color: .blue)
                    ToolNote(text: "The review shows everything apt would change, including the packages these need, before anything happens.")
                        .padding(.top, 2)
                    if let notice = queue.notice {
                        ToolNote(text: notice)
                            .padding(.top, 4)
                    }
                }
            }
            if !queue.items.isEmpty {
                VStack(spacing: 0) {
                    ForEach(queue.items) { item in
                        if item.id != queue.items.first?.id {
                            Divider()
                        }
                        HStack(spacing: 10) {
                            Image(systemName: symbol(item.operation))
                                .foregroundColor(.accentColor)
                                .frame(width: 22)
                                .accessibilityHidden(true)
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(growing: 1)
                            Spacer(minLength: 6)
                            Text(verb(item.operation))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Button {
                                withAnimation { queue.remove(item.id) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(Color(.tertiaryLabel))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Take \(item.name) off the queue")
                        }
                        .padding(.vertical, 9)
                        .accessibilityElement(children: .contain)
                    }
                }
                .padding(.horizontal, 12)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .glassSurface(cornerRadius: 12, inset: true)
                .padding(.top, 12)

                Button("Review Changes") {
                    Task { await queue.review() }
                }
                .buttonStyle(TintedButtonStyle())
                .padding(.top, 12)
            }
        }
    }

    private func lastChangeCard(_ last: ChangeRecord) -> some View {
        Card(padding: 14) {
            ToolHeader(symbol: "arrow.uturn.backward", color: .orange, title: "Last Change") {
                Text(last.title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(last.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.footnote)
                    .foregroundColor(.secondary)
                ToolNote(text: "Undo removes what the change added and puts back what it removed or replaced, from the backups made before it. You review it first.")
                    .padding(.top, 2)
            }
            Button("Undo Last Change") {
                Task { await queue.undoLastChange(names: names) }
            }
            .buttonStyle(TintedButtonStyle(color: .orange))
            .padding(.top, 12)
        }
    }

    private func finished(succeeded: Bool, plan: AptPlan, diagnoses: [AptDiagnosis], output: String, notes: [String]) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                Card(padding: 14) {
                    if succeeded {
                        ToolHeader(symbol: "checkmark.circle", color: .green, title: "The changes were applied") {
                            notesAndOutput(notes: notes, output: output)
                        }
                    } else {
                        ToolHeader(symbol: "xmark.octagon", color: .red, title: "The changes could not be applied") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(diagnoses, id: \.line) { diagnosis in
                                    DiagnosisView(diagnosis: diagnosis, showsFix: false) { _ in }
                                }
                                ToolNote(text: "The System screen checks the package system and offers the fixes it needs.")
                                notesAndOutput(notes: notes, output: output)
                            }
                        }
                    }
                    Button("Done") {
                        queue.backToEditing()
                        close?()
                    }
                    .buttonStyle(TintedButtonStyle())
                    .padding(.top, 12)
                }
                if succeeded {
                    if SelfUpdate.installedWhileOpen {
                        Card(padding: 14) {
                            ToolHeader(symbol: "arrow.clockwise.circle", color: .blue, title: "Codling Was Installed Again") {
                                ToolNote(text: "This copy of Codling is still the one that was open, and it may not be able to make the next change. \(SelfUpdate.advice)")
                            }
                        }
                    }
                    if queue.needsRespring {
                        Card(padding: 14) {
                            ToolHeader(symbol: "arrow.triangle.2.circlepath", color: .orange, title: "Restart SpringBoard") {
                                ToolNote(text: "Tweaks that were installed, upgraded or removed take effect after SpringBoard restarts.")
                                if environment.tweakInjectionOff {
                                    TweakInjectionOffNote()
                                }
                            }
                            Button(queue.restarting ? "Restarting SpringBoard" : "Restart SpringBoard") {
                                Task { await queue.restartSpringBoard() }
                            }
                            .buttonStyle(TintedButtonStyle(color: .orange))
                            .disabled(queue.restarting)
                            .padding(.top, 12)
                        }
                    }
                    PlanSummary(plan: plan, names: names, fromFiles: queue.fromFiles)
                }
            }
            .toolColumn()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(WallBackground())
    }

    @ViewBuilder
    private func notesAndOutput(notes: [String], output: String) -> some View {
        ForEach(queue.doneNotes, id: \.self) { note in
            Label(note, systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundColor(.green)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(notes, id: \.self) { note in
            Label(note, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        OutputText(title: "What apt said", output: output)
    }

    private func progress(_ message: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
        }
        .padding()
    }

    /// Names for the packages a plan touches: what the queue and the
    /// installed list know.
    private var names: [String: String] {
        var names = queue.appliedNames
        if case .loaded(let packages) = installed.state {
            for package in packages {
                names[package.identifier] = package.name
            }
        }
        for item in queue.items {
            names[item.id] = item.name
        }
        return names
    }

    private func symbol(_ operation: PackageOperation) -> String {
        switch operation {
        case .install: return "arrow.down.circle"
        case .remove: return "trash"
        case .restore: return "arrow.uturn.backward.circle"
        case .reinstall: return "arrow.clockwise.circle"
        case .purchased: return "arrow.down.circle"
        case .file: return "arrow.down.doc"
        }
    }

    private func verb(_ operation: PackageOperation) -> String {
        switch operation {
        case .install(let package): return installed.version(of: package) == nil ? "Install" : "Upgrade"
        case .remove: return "Remove"
        case .reinstall: return "Reinstall"
        case .restore(_, let version): return "Restore \(version)"
        case .purchased(let package, _): return installed.version(of: package) == nil ? "Install" : "Upgrade"
        case .file(let package, _): return installed.version(of: package) == nil ? "Install from file" : "Replace from file"
        }
    }
}

/// What apt would do, for the user to confirm.
private struct ReviewView: View {
    let plan: AptPlan

    private var confirmTitle: String {
        if plan.removesPackages { return "Confirm, Including Removals" }
        return plan.unauthenticated.isEmpty ? "Confirm" : "Install Without Verification"
    }

    let warnings: [AptDiagnosis]
    let notes: [String]
    /// QueueModel's notice about what is queued.
    let notice: String?
    /// The title of the change being undone, when this reviews an undo.
    let undoing: String?
    let names: [String: String]
    /// The packages installed from a file the user opened.
    let fromFiles: Set<String>
    /// The settings the removals would leave behind, by package.
    let leftovers: [String: SettingsLeftovers]
    @Binding var clearsSettings: Set<String>
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Card(padding: 14) {
                    ToolHeader(symbol: undoing == nil ? "checklist" : "arrow.uturn.backward",
                               color: undoing == nil ? .blue : .orange,
                               title: undoing.map { "Undo: \($0)" } ?? "Review Changes") {
                        if plan.isEmpty {
                            ToolNote(text: undoing == nil ? "Nothing needs to change: everything queued is already as asked."
                                     : "Nothing can be undone automatically.")
                        } else {
                            ToolNote(text: "Everything apt would change, including the packages these need. Nothing happens until you confirm.")
                        }
                        if let notice, undoing == nil {
                            ToolNote(text: notice)
                                .padding(.top, 4)
                        }
                        ForEach(notes, id: \.self) { note in
                            Label(note, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundColor(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    if plan.changes.contains(where: { $0.kind == .remove && $0.package == "com.nexusjb.codling" }) {
                        StatusLine(symbol: "exclamationmark.triangle.fill", text: "This removes Codling itself.", color: .red)
                            .padding(.top, 10)
                    } else if plan.changes.contains(where: { $0.package == "com.nexusjb.codling" }) {
                        // Its package registers the app again at the end,
                        // which closes the running copy on rootless.
                        StatusLine(symbol: "arrow.clockwise.circle", text: "This installs Codling itself. iOS may close Codling as it finishes; the change is still made. Open Codling again then.", color: .blue, font: .footnote)
                            .padding(.top, 10)
                    }
                    VStack(spacing: 8) {
                        if !plan.isEmpty {
                            Button(confirmTitle, action: onConfirm)
                                .buttonStyle(TintedButtonStyle(color: plan.removesPackages ? .red
                                                               : plan.unauthenticated.isEmpty ? .accentColor : .orange))
                        }
                        Button("Cancel", action: onCancel)
                            .buttonStyle(TintedButtonStyle(color: .secondary))
                    }
                    .padding(.top, 12)
                }

                if !plan.unauthenticated.isEmpty {
                    Card(padding: 14) {
                        ToolHeader(symbol: "exclamationmark.shield", color: .orange, title: "Not verified") {
                            ToolNote(text: "These packages come from sources that are not signed, so Codling cannot tell whether they were changed on the way: \(plan.unauthenticated.map { names[$0] ?? $0 }.joined(separator: ", ")). Confirm only if you trust their sources.")
                        }
                    }
                }

                if !warnings.isEmpty {
                    Card(padding: 14) {
                        ToolHeader(symbol: "arrow.clockwise", color: .orange, title: "While updating the lists") {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(warnings, id: \.line) { warning in
                                    DiagnosisView(diagnosis: warning, showsFix: false) { _ in }
                                }
                                ToolNote(text: "Sources that could not be refreshed keep the lists apt had before.")
                            }
                        }
                    }
                }

                if !leftovers.isEmpty {
                    settingsCard
                }

                if !plan.isEmpty {
                    PlanSummary(plan: plan, names: names, fromFiles: fromFiles)
                }
            }
            .toolColumn()
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(WallBackground())
    }
}

extension ReviewView {
    /// A switch for each removed package that leaves settings behind; off
    /// unless the user turns it on.
    fileprivate var settingsCard: some View {
        Card(padding: 14) {
            ToolHeader(symbol: "sparkles", color: .orange, title: "Settings and Files") {
                ToolNote(text: "Removing a package keeps its settings and the files it made, so they are there if you install it again. Codling can remove them too: everything named after the package or its files. Undo does not bring them back, and anything that may hold an activation stays.")
            }
            ForEach(leftovers.keys.sorted(by: { (names[$0] ?? $0) < (names[$1] ?? $1) }), id: \.self) { package in
                if let settings = leftovers[package] {
                    settingsRow(package, settings)
                        .padding(.top, 12)
                }
            }
        }
    }

    /// The leftovers' names, one a line, up to eight, then how many more.
    private func listed(_ items: [SettingsLeftovers.Item]) -> String {
        let names = items.map(\.shortName)
        let shown = names.prefix(8).joined(separator: "\n")
        return names.count > 8 ? shown + "\nand \(names.count - 8) more" : shown
    }

    @ViewBuilder
    private func settingsRow(_ package: String, _ settings: SettingsLeftovers) -> some View {
        let name = names[package] ?? package
        VStack(alignment: .leading, spacing: 6) {
            if !settings.removable.isEmpty {
                Toggle(isOn: Binding(get: { clearsSettings.contains(package) },
                                     set: { on in
                                         if on { clearsSettings.insert(package) } else { clearsSettings.remove(package) }
                                     })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remove what \(name) leaves behind")
                            .font(.subheadline.weight(.semibold))
                        Text(listed(settings.removable))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(.red)
            }
            ForEach(settings.kept, id: \.path) { item in
                Label("Keeps \(item.shortName): it may hold an activation.", systemImage: "key.fill")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A plan's changes, by kind.
private struct PlanSummary: View {
    let plan: AptPlan
    let names: [String: String]
    /// The packages installed from a file the user opened.
    let fromFiles: Set<String>

    var body: some View {
        group("Install", .install, symbol: "arrow.down", color: .accentColor)
        group("Upgrade", .upgrade, symbol: "arrow.up", color: .green)
        group("Reinstall", .reinstall, symbol: "arrow.clockwise", color: .gray)
        group("Downgrade", .downgrade, symbol: "arrow.down.right", color: .orange)
        group("Remove", .remove, symbol: "trash", color: .red)
    }

    private struct Row: Identifiable {
        let change: AptPlan.Change

        var id: String { change.package }
    }

    @ViewBuilder
    private func group(_ title: String, _ kind: AptPlan.Kind, symbol: String, color: Color) -> some View {
        let changes = plan.changes(kind)
        if !changes.isEmpty {
            CardHeading(title: "\(title) · \(changes.count)", symbol: symbol)
                .padding(.top, 8)
            CardRows(items: changes.map(Row.init), dividerInset: 62) { row in
                HStack(spacing: 12) {
                    IconTile(symbol: symbol, color: color, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(names[row.change.package] ?? row.change.package)
                            .font(.body.weight(.semibold))
                        Text(detail(row.change))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func detail(_ change: AptPlan.Change) -> String {
        var parts: [String] = []
        if let previous = change.previousVersion, previous != change.version {
            parts.append("\(previous) to \(change.version)")
        } else if !change.version.isEmpty {
            parts.append(change.version)
        }
        if let origin = change.origin {
            // apt's name for a .deb file: one the user opened, or a backup of
            // Codling's.
            if origin == "local-deb" {
                parts.append(fromFiles.contains(change.package) ? "from file" : "from backup")
            } else {
                parts.append(origin)
            }
        }
        // The identifier, when the name shown is a different one.
        if let name = names[change.package], name != change.package {
            parts.append(change.package)
        }
        return parts.joined(separator: " · ")
    }
}

/// Program output, folded away.
struct OutputText: View {
    let title: String
    let output: String

    var body: some View {
        if !output.isEmpty {
            DisclosureGroup(title) {
                Text(output)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
        }
    }
}
