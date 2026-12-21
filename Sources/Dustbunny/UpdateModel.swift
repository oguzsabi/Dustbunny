import Foundation
import Observation
import DustbunnyCore

/// New versions: asks once whether to check on its own, checks once a day when allowed, and installs on request.
@Observable
@MainActor
final class UpdateModel {
    static let shared = UpdateModel()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateOffer)
        case installing
        case failed(String)
    }

    private(set) var state: State = .idle
    /// Shows the update sheet in the main window.
    var showSheet = false
    var consent: UpdateConsent {
        didSet { defaults.set(consent.rawValue, forKey: UpdateConsent.key) }
    }
    private(set) var lastCheck: Date? {
        didSet { defaults.set(lastCheck, forKey: UpdateConsent.lastCheckKey) }
    }
    /// When GitHub was last asked, answered or not, so a failed look isn't repeated every time Settings opens.
    private var lastAttempt: Date?
    /// GitHub asked not to be asked again before this time.
    private(set) var waitUntil: Date?
    /// The version found by the last check, kept after a failed install so it can be tried again.
    private(set) var offer: UpdateOffer?
    /// True while the app is moving files; an update waits until it's done.
    var isBusy: () -> Bool = { false }
    nonisolated static let busyMessage = "Dustbunny is moving files to the Trash. Update once that's done."

    /// Puts the new version in place; tests pass their own.
    typealias Installer = (UpdateOffer, UpdateTransport, @escaping @MainActor () -> Bool) async throws -> Void
    var installer: Installer = { offer, transport, mayReplace in
        try await UpdateInstaller.install(offer, using: transport, mayReplace: mayReplace)
    }
    var relaunch: @MainActor () -> Void = { UpdateInstaller.relaunch() }

    let current: AppVersion?
    private let transport: UpdateTransport
    private let defaults: UserDefaults
    private var started = false

    init(transport: UpdateTransport = GitHubTransport(), defaults: UserDefaults = .standard,
         current: AppVersion? = AppVersion(Bundle.main.shortVersion)) {
        self.transport = transport
        self.defaults = defaults
        self.current = current
        consent = UpdateConsent.read(defaults)
        lastCheck = defaults.object(forKey: UpdateConsent.lastCheckKey) as? Date
    }

    /// At launch: checks when one is due, then looks again every few hours. Sends nothing without consent.
    func start() {
        guard !started else { return }
        started = true
        Task {
            while !Task.isCancelled {
                await checkIfDue()
                try? await Task.sleep(for: .seconds(6 * 60 * 60))
            }
        }
    }

    /// The person's answer to "Check for new versions on its own?".
    func answer(automatic: Bool) {
        consent = automatic ? .automatic : .manual
        if automatic { Task { await checkIfDue() } }
    }

    func checkIfDue(now: Date = Date()) async {
        guard UpdateConsent.isDue(consent, lastCheck: lastCheck, now: now), !mustWait(now) else { return }
        await check(quietly: true, now: now)
    }

    /// Opening Settings, with checks on their own allowed: looks again if the last look is over an hour old, so a
    /// version published since doesn't wait for the next daily check behind a stale "latest version" (2.4.0, found
    /// 2026-12-21). Without that consent nothing is sent; Check now is still there.
    func checkOnOpen(now: Date = Date()) async {
        guard consent == .automatic, offer == nil, !mustWait(now) else { return }
        // A failed look counts too: asking again on every visit adds up against GitHub's hourly limit.
        if let last = [lastCheck, lastAttempt].compactMap({ $0 }).max(), last <= now,
           now.timeIntervalSince(last) < Self.freshFor { return }
        await check(quietly: true, now: now)
    }

    static let freshFor: TimeInterval = 60 * 60

    private func mustWait(_ now: Date) -> Bool { waitUntil.map { now < $0 } ?? false }

    nonisolated static func limitMessage(_ until: Date) -> String {
        "GitHub asked Dustbunny to wait before asking again. Try again after \(until.formatted(date: .omitted, time: .shortened))."
    }

    /// Asks GitHub for the latest release. `quietly`: a failed automatic check isn't shown as an error.
    func check(quietly: Bool = false, now: Date = Date()) async {
        guard state != .checking, state != .installing else { return }
        guard let current else {
            state = .failed("This copy has no version number, so it can't compare.")
            return
        }
        if let waitUntil, mustWait(now) {
            // Asking now would only be refused again and count against the limit.
            if !quietly { state = .failed(Self.limitMessage(waitUntil)) }
            return
        }
        state = .checking
        lastAttempt = now
        do {
            let data = try await transport.latestRelease()
            lastCheck = Date()
            offer = try UpdateOffer.from(json: data, current: current)
            state = offer.map { .available($0) } ?? .upToDate
        } catch let limited as UpdateLimited {
            waitUntil = limited.until
            state = quietly ? (offer.map { .available($0) } ?? .idle) : .failed(Self.limitMessage(limited.until))
        } catch {
            state = quietly ? (offer.map { .available($0) } ?? .idle)
                : .failed("Couldn't reach GitHub. Check your connection and try again.")
        }
    }

    /// Downloads, checks and installs the offered version, then restarts Dustbunny.
    func install() async {
        guard let offer, state != .installing else { return }
        guard !isBusy() else {
            state = .failed(Self.busyMessage)
            return
        }
        state = .installing
        do {
            try await installer(offer, transport) { [weak self] in !(self?.isBusy() ?? true) }
            showSheet = false
            relaunch()
        } catch {
            state = .failed((error as? LocalizedError)?.errorDescription ?? "The update failed: \(error.localizedDescription)")
        }
    }
}
