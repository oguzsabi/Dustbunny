import AppKit
import UserNotifications
import DustbunnyCore

/// Says once when the Trash has grown big or the disk is nearly full (phase 19), the way deleted apps' leftovers are
/// told: a note under the menu bar icon, or a notification when the icon is hidden and notifications are already
/// allowed. Looks once an hour while Dustbunny runs. Only measures; nothing is emptied or cleaned.
@MainActor
final class StorageAlerts {
    static let shared = StorageAlerts()

    enum Kind: String, CaseIterable, Sendable {
        case trash, space

        /// Settings: whether to tell (on by default).
        var settingKey: String { self == .trash ? "alertTrashSize" : "alertFreeSpace" }
        /// Told already, and it hasn't cleared since.
        var toldKey: String { settingKey + "Told" }
        var notificationID: String { "storage-" + rawValue }
    }

    nonisolated static let trashLimit: Int64 = 2_000_000_000
    /// 50 GB, or a tenth of a smaller disk in whole gigabytes: 50 GB free is plenty on a 256 GB one.
    nonisolated static func spaceLimit(total: Int64) -> Int64 { min(50, total / 10_000_000_000) * 1_000_000_000 }

    /// Whether to tell now, and what to remember. Told once; again only after it had clearly cleared, so a figure
    /// that hovers around the limit doesn't nag.
    nonisolated static func decide(over: Bool, clear: Bool, told: Bool) -> (tell: Bool, told: Bool) {
        if over { return (!told, true) }
        return (false, clear ? false : told)
    }

    nonisolated static func decide(trash bytes: Int64, told: Bool) -> (tell: Bool, told: Bool) {
        decide(over: bytes > trashLimit, clear: bytes < trashLimit * 3 / 4, told: told)
    }

    nonisolated static func decide(free: Int64, total: Int64, told: Bool) -> (tell: Bool, told: Bool) {
        let limit = spaceLimit(total: total)
        return decide(over: free < limit, clear: free > limit + limit / 5, told: told)
    }

    nonisolated static func text(_ kind: Kind, bytes: Int64) -> (title: String, body: String) {
        switch kind {
        case .trash: return ("\(Bytes.format(bytes)) in the Trash", "Your Mac gets that space back when you empty it. Have a look first: emptying can't be undone.")
        case .space: return ("Only \(Bytes.format(bytes)) free", "Your disk is getting full. A scan shows what can go. Nothing moves until you pick and confirm.")
        }
    }

    private var timer: Task<Void, Never>?

    func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            // Not at the busiest moment, right after login.
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled {
                await self?.look()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func look() async {
        guard let model = AppModel.shared, !model.cleaning else { return }
        let d = UserDefaults.standard, home = model.home
        func on(_ k: Kind) -> Bool { d.object(forKey: k.settingKey) as? Bool ?? true }
        if on(.space), let disk = DiskSize.volume(for: home) {
            await tell(.space, bytes: disk.free, Self.decide(free: disk.free, total: disk.total, told: d.bool(forKey: Kind.space.toldKey)), d)
        }
        // The Trash can only be read with Full Disk Access.
        if on(.trash), model.hasFullDiskAccess {
            let bytes = await Task.detached(priority: .utility) { DiskSize.allocated(home.appendingPathComponent(".Trash")) }.value
            await tell(.trash, bytes: bytes, Self.decide(trash: bytes, told: d.bool(forKey: Kind.trash.toldKey)), d)
        }
    }

    /// Remembered as told only once it was shown: with another note up, the next look tries again.
    private func tell(_ kind: Kind, bytes: Int64, _ now: (tell: Bool, told: Bool), _ d: UserDefaults) async {
        if now.tell {
            guard await LeftoverAlert.note(Self.text(kind, bytes: bytes), id: kind.notificationID,
                                           button: kind == .trash ? "Look…" : "Open Dustbunny",
                                           replaced: { Self.replaced(kind) }, action: { Self.open(kind) }) else { return }
        }
        d.set(now.told, forKey: kind.toldKey)
    }

    /// The note was replaced before anyone answered it: say it again at the next look.
    static func replaced(_ kind: Kind, _ d: UserDefaults = .standard) { d.removeObject(forKey: kind.toldKey) }

    /// The screen that helps: History empties the Trash, Home scans.
    static func open(_ kind: Kind) { LeftoverAlert.openMain { $0.open(kind == .trash ? .history : .home) } }
}
