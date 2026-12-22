import Foundation
import AppKit
import Observation
import ServiceManagement
import DustbunnyHelperKit

/// Dustbunny's root helper, seen from the app (phase 35): turning it on and off, its state, and talking to it.
/// After one approval by an administrator in Login Items, it moves items macOS protects to the Trash and runs the
/// Maintenance tasks without a password. Whenever it's off or can't be used, the password paths work as before.
@Observable
@MainActor
final class HelperModel {
    static let shared = HelperModel()

    enum State: Equatable {
        /// This copy can't use it: the reason.
        case unavailable(String)
        case off
        case waitingForApproval
        case checking
        case on
        /// macOS stopped it: allowed but silent, or no longer allowed after it was seen silent. Most likely its program
        /// was changed; only a fresh copy of Dustbunny brings it back (phase 35, Q10).
        case stoppedByMacOS
        /// It answers, but refuses everything (an older helper after a newer one ran, or an unsafe record).
        case refusing(HelperRefusal)
        /// It answers with another protocol version, even after registering again.
        case otherVersion
    }

    /// What the helper said when asked.
    enum Answer: Equatable, Sendable {
        case answered(version: Int, refusal: HelperRefusal)
        case noAnswer
    }

    private(set) var state: State
    private(set) var busy = false
    /// macOS's reason when turning it on or off failed.
    private(set) var problem: String?
    /// Turned off after macOS stopped a changed helper, and it hasn't answered since: only moving Dustbunny to the
    /// Trash and installing a fresh copy gets a working helper again (phase 35, Q10).
    private(set) var reinstallAdvised = false
    /// When the helper last answered and was on: rows that show the state reuse that answer for a minute.
    private var answeredAt: Date?

    private let service = SMAppService.daemon(plistName: HelperNames.plistName)
    /// macOS's status for the helper, read anywhere.
    nonisolated static func registeredStatus() -> SMAppService.Status {
        SMAppService.daemon(plistName: HelperNames.plistName).status
    }
    /// macOS's status when the state was last worked out.
    @ObservationIgnored private var seenStatus: SMAppService.Status?
    private let defaults = UserDefaults.standard
    /// The build that last registered the helper. Another build here means an update: register again.
    static let registeredBuildKey = "helperRegisteredBuild"

    /// Set when a changed helper was turned off; cleared only when the helper answers again. Not tied to the copy
    /// of Dustbunny: a copy replaced in place (as updates do) keeps macOS's broken record (step 3 hand check).
    static let reinstallKey = "helperReinstallFrom"
    /// The copy of Dustbunny that found its helper allowed but silent. macOS then takes the approval back within
    /// seconds, which looks like "not allowed yet"; this keeps the card on what really happened.
    static let stoppedKey = "helperStoppedFrom"

    /// Starts from what macOS says, without asking the helper: "checking" only while it's allowed.
    private init() {
        state = .off
        seenStatus = service.status
        state = HelperModel.decide(unavailable: unavailable, status: service.status, answer: nil,
                                   stoppedBefore: stoppedBefore)
    }

    private var thisCopy: String? { HelperModel.copyID(of: Bundle.main.bundlePath) }
    private var stoppedBefore: Bool {
        guard let seen = defaults.string(forKey: HelperModel.stoppedKey) else { return false }
        return seen == thisCopy
    }

    /// Whether the fresh-copy advice still applies: until the helper answers, whatever copy is installed now.
    nonisolated static func reinstallStillAdvised(flagged: Bool, answer: Answer?) -> Bool {
        guard flagged else { return false }
        if case .answered = answer { return false }
        return true
    }

    private var currentBuild: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    // MARK: State

    /// The state from what's known. Pure, for tests.
    /// `stoppedBefore`: this copy already found the helper allowed but silent.
    nonisolated static func decide(unavailable: String?, status: SMAppService.Status, answer: Answer?,
                                   stoppedBefore: Bool = false) -> State {
        if let unavailable { return .unavailable(unavailable) }
        switch status {
        case .notRegistered, .notFound: return .off
        case .requiresApproval: return stoppedBefore ? .stoppedByMacOS : .waitingForApproval
        case .enabled:
            switch answer {
            case nil: return .checking
            case .noAnswer: return .stoppedByMacOS
            case .answered(let version, let refusal):
                if refusal != .none { return .refusing(refusal) }
                return version == helperProtocolVersion ? .on : .otherVersion
            }
        @unknown default: return .off
        }
    }

    /// Why this copy can't use the helper, or nil. macOS only runs it from an app in `/Applications`, and the helper
    /// only serves a Dustbunny signed with a Developer ID by its own team.
    nonisolated static func unavailableReason(appPath: String, signedForHelper: Bool) -> String? {
        if appPath != "/Applications/Dustbunny.app" {
            return "Dustbunny has to be in the Applications folder, named Dustbunny, for this."
        }
        if !signedForHelper {
            return "This copy of Dustbunny wasn't signed by its developer (it was built on this Mac), so it can't use the helper."
        }
        return nil
    }

    /// The copy of Dustbunny on disk, by device and file number: a fresh install is a new one, even of the same build.
    nonisolated static func copyID(of path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    /// Registered by another build of Dustbunny (an update, or a build installed by hand): register again, so macOS
    /// uses this build's helper and plist. Only from an administrator's account: the helper is the whole Mac's, and
    /// the build is remembered per account, so another account would otherwise register it again after every update
    /// (Q11 A, 2026-12-18).
    nonisolated static func needsRegisteringAgain(status: SMAppService.Status, registeredBuild: String?,
                                                  currentBuild: String, isAdmin: Bool) -> Bool {
        isAdmin && (status == .enabled || status == .requiresApproval) && registeredBuild != currentBuild
    }

    /// Whether this account is an administrator, read when asked (group membership can change).
    private var isAdmin: Bool { Person.lookup(uid: getuid())?.isAdmin ?? false }

    /// Whether this copy carries a Developer ID the helper accepts. The running app's signature can't change, so
    /// it's checked once.
    private static let signedForHelper: Bool =
        OwnSignature.teamID().flatMap(SigningRequirement.client(teamID:)).map(OwnSignature.satisfies) ?? false

    private var unavailable: String? {
        let path = Person.realPath(Bundle.main.bundlePath) ?? Bundle.main.bundlePath
        return HelperModel.unavailableReason(appPath: path, signedForHelper: HelperModel.signedForHelper)
    }

    /// At launch: only registers again after an update. Starts nothing (the helper starts on the first request).
    func launched() {
        guard !busy, unavailable == nil,
              HelperModel.needsRegisteringAgain(status: service.status, registeredBuild: defaults.string(forKey: HelperModel.registeredBuildKey),
                                                currentBuild: currentBuild, isAdmin: isAdmin) else { return }
        busy = true
        Task {
            await registerAgain()
            busy = false
        }
    }

    /// Reads the state again, asking the helper when it's allowed (which starts it for a moment). If a check, or
    /// turning it on or off, is under way, it waits for that first, so callers never act on a state about to change.
    func refresh() async {
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        busy = true
        defer { busy = false }
        await refreshNow()
    }

    /// Told macOS's status about once a second while Settings is open. Works the state out again, asking the helper,
    /// only when the status changed: asking starts the helper, so it isn't done every second.
    func follow(_ status: SMAppService.Status) async {
        guard !busy, HelperModel.changedOutside(seen: seenStatus, now: status) else { return }
        await refresh()
    }

    nonisolated static func changedOutside(seen: SMAppService.Status?, now: SMAppService.Status) -> Bool {
        seen != now
    }

    private func refreshNow() async {
        defer { seenStatus = service.status }
        let flagged = defaults.string(forKey: HelperModel.reinstallKey) != nil
        reinstallAdvised = flagged
        if defaults.string(forKey: HelperModel.stoppedKey) != nil, !stoppedBefore {
            defaults.removeObject(forKey: HelperModel.stoppedKey)
        }
        let why = unavailable
        if why == nil, HelperModel.needsRegisteringAgain(status: service.status,
                                                         registeredBuild: defaults.string(forKey: HelperModel.registeredBuildKey),
                                                         currentBuild: currentBuild, isAdmin: isAdmin) {
            await registerAgain()
        }
        let interim = HelperModel.decide(unavailable: why, status: service.status, answer: nil, stoppedBefore: stoppedBefore)
        state = HelperModel.shownWhileAsking(previous: state, interim: interim)
        guard interim == .checking else { return }
        var answer = await HelperModel.askAllowingAColdStart { await HelperModel.ask() }
        if case .answered(let version, _) = answer, version != helperProtocolVersion, isAdmin {
            await registerAgain()
            answer = await HelperModel.askAllowingAColdStart { await HelperModel.ask() }
        }
        switch answer {
        case .noAnswer: defaults.set(thisCopy, forKey: HelperModel.stoppedKey)
        case .answered: defaults.removeObject(forKey: HelperModel.stoppedKey)
        }
        reinstallAdvised = HelperModel.reinstallStillAdvised(flagged: flagged, answer: answer)
        if !reinstallAdvised { defaults.removeObject(forKey: HelperModel.reinstallKey) }
        state = HelperModel.decide(unavailable: why, status: service.status, answer: answer, stoppedBefore: stoppedBefore)
        answeredAt = state == .on ? Date() : nil
    }

    /// For rows that show whether the helper would move an item: asks only when there's no answer from the last
    /// minute, so a list of protected items asks once, not once per row. Moving still asks right before.
    func refreshIfStale(maxAge: TimeInterval = 60) async {
        while busy { try? await Task.sleep(for: .milliseconds(100)) }
        if HelperModel.isFresh(state: state, answeredAt: answeredAt, now: Date(), maxAge: maxAge) { return }
        await refresh()
    }

    /// What views show while the helper is asked again: "on" stays on until the answer says otherwise, so asking
    /// right before a move doesn't flash "checking" in the row (hand check, 2026-12-21). Anything else shows as
    /// checking.
    nonisolated static func shownWhileAsking(previous: State, interim: State) -> State {
        previous == .on && interim == .checking ? .on : interim
    }

    nonisolated static func isFresh(state: State, answeredAt: Date?, now: Date, maxAge: TimeInterval) -> Bool {
        guard state == .on, let answeredAt else { return false }
        return now.timeIntervalSince(answeredAt) < maxAge
    }

    // MARK: On and off

    /// Registers the helper. macOS then lists it in Login Items, waiting for an administrator to allow it.
    func turnOn() async {
        guard !busy, unavailable == nil else { return }
        busy = true
        defer { busy = false }
        problem = nil
        // Right after turning it off macOS may refuse for a moment (phase 35, step 0): wait, and try once more.
        var failure: Error?
        for wait in [0.0, 1.5] {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            do {
                try service.register()
                failure = nil
            } catch {
                failure = error
            }
            // Registering a daemon that still needs approval can report an error while it worked; the status says.
            if service.status == .requiresApproval || service.status == .enabled { failure = nil; break }
        }
        if let failure {
            problem = "macOS didn't allow it: \(failure.localizedDescription)"
        } else {
            defaults.set(currentBuild, forKey: HelperModel.registeredBuildKey)
        }
        await refreshNow()
        if state == .waitingForApproval { openLoginItems() }
    }

    /// Unregisters the helper: macOS stops it and removes it from Login Items.
    func turnOff() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        problem = nil
        do {
            try await service.unregister()
            defaults.removeObject(forKey: HelperModel.registeredBuildKey)
            defaults.removeObject(forKey: HelperModel.stoppedKey)
        } catch {
            problem = "macOS didn't turn it off: \(error.localizedDescription)"
        }
        await refreshNow()
    }

    /// Q10 A: macOS stopped a changed helper. Turns it off and remembers this copy, so the card can ask for a fresh
    /// one: allowing again or registering again doesn't bring such a helper back.
    func turnOffChangedHelper() async {
        defaults.set(thisCopy, forKey: HelperModel.reinstallKey)
        await turnOff()
    }

    /// After an update: unregister, then register (right after unregistering it can fail, so wait, and try once
    /// more). The approval stays. Step 0 of phase 35 showed it.
    private func registerAgain() async {
        _ = try? await service.unregister()
        for wait in [1.0, 3.0] {
            try? await Task.sleep(for: .seconds(wait))
            if (try? service.register()) != nil || service.status == .enabled || service.status == .requiresApproval {
                defaults.set(currentBuild, forKey: HelperModel.registeredBuildKey)
                return
            }
        }
        defaults.removeObject(forKey: HelperModel.registeredBuildKey)
    }

    func openLoginItems() { SettingsGuidePanel.show(.helper) }

    // MARK: Talking to it

    /// Asks again once when there's no answer: a helper starting for the first time after an update or a restart
    /// can take longer than one wait while macOS checks it. Only a second silence counts as stopped.
    nonisolated static func askAllowingAColdStart(_ ask: () async -> Answer) async -> Answer {
        let first = await ask()
        if case .noAnswer = first { return await ask() }
        return first
    }

    /// Asks the helper for its version, holding it to Dustbunny's own team and Developer ID. No answer within
    /// `timeout` seconds counts as none.
    nonisolated static func ask(timeout: TimeInterval = 5) async -> Answer {
        let reply: (Int, Int32)? = await HelperClient.call(timeout: timeout) { helper, done in
            helper.version { version, refusal in done((version, refusal)) }
        }
        guard let (version, refusal) = reply else { return .noAnswer }
        return .answered(version: version, refusal: HelperRefusal(code: refusal))
    }
}
