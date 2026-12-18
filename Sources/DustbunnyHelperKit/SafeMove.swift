import Foundation
import DustbunnyCore

/// The helper's two moves, done so that what was checked is what moves. As root, "check the path, then move the
/// path" lets another program swap a folder in between; so the folder holding the item is opened once, with no link
/// allowed anywhere in its path, and the item is read and renamed through that handle. The person's Trash can't be
/// opened by the helper (macOS guards it), so that side is named by path, with no link allowed and nothing
/// overwritten, and the one item is read back afterwards. Proven on this Mac in phase 35's step 0.
///
/// A request is judged by the folder actually opened: the path macOS gives for that handle, plus the name, must be
/// exactly the path asked for. So `..` or `.` in the middle, a doubled slash or other letter case can't make an item
/// look like it is somewhere else. The app sends real paths.
public struct SafeMove: Sendable {
    public let policy: HelperPolicy
    /// When the name in the Trash is taken. Tests fix it.
    public var now: @Sendable () -> Date = { Date() }
    /// Run between the checks and the rename, and right after the rename. Only tests set them, to swap the item or
    /// take its place in that moment.
    var beforeRename: (@Sendable () -> Void)? = nil
    var afterRename: (@Sendable () -> Void)? = nil
    /// Where Put back holds an item while checking it: a folder only the helper can change, on the home's volume,
    /// made when needed inside the helper's own folder. Tests use their own.
    public var holding = "/Library/Application Support/Dustbunny/Put back"

    private static let renameFlags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)

    public init(policy: HelperPolicy) { self.policy = policy }

    /// What the app hands the helper for one item: the path spelled as the helper accepts it, and the item's ID.
    public struct Target: Equatable, Sendable {
        public let path: String
        public let device: Int64
        public let fileNumber: UInt64
        public init(path: String, device: Int64, fileNumber: UInt64) {
            self.path = path
            self.device = device
            self.fileNumber = fileNumber
        }
    }

    /// Whether the helper would move the item at `url`, checked with the same rules and without moving anything:
    /// the app asks this first, as the person, and sends only what the helper takes (anything else goes through
    /// Finder, as before). The path comes back spelled as macOS names the opened folder.
    public func wouldMove(_ url: URL) -> Result<Target, HelperRefusal> {
        checked(url.path, expected: nil) { _, path, item in
            .success(Target(path: path, device: Int64(item.st_dev), fileNumber: UInt64(item.st_ino)))
        }
    }

    /// Moves the item at `path` (which must be `device`/`fileNumber`) into the person's Trash as `trashName`, or
    /// with the time added if that is taken. Returns where it landed.
    public func toTrash(_ path: String, device: Int64, fileNumber: UInt64,
                        trashName: String) -> Result<URL, HelperRefusal> {
        guard HelperPolicy.isPlainName(trashName) else { return .failure(.badName) }
        return checked(path, expected: (device, fileNumber)) { parentFD, _, item in
            moveChecked(parentFD: parentFD, name: URL(fileURLWithPath: path).lastPathComponent, item: item,
                        trashName: trashName)
        }
    }

    /// Every check before a move, then `body` with the opened folder, the path and the item. With `expected` (the
    /// helper's request), the path must be spelled exactly as macOS names the opened folder, and the item must be
    /// that one; without it (the app's question), the path comes back in that spelling.
    private func checked<T>(_ path: String, expected: (device: Int64, fileNumber: UInt64)?,
                            then body: (Int32, String, stat) -> Result<T, HelperRefusal>) -> Result<T, HelperRefusal> {
        let url = URL(fileURLWithPath: path)
        guard url.path == path, path.hasPrefix("/"), HelperPolicy.isPlainName(url.lastPathComponent) else {
            return .failure(.badName)
        }
        // The guard first, with this person's home: the same rules as Clean up, before any handle is opened.
        do { try policy.pathGuard.check(url) } catch GuardError.missing { return .failure(.gone) } catch {
            return .failure(.outsideGuard)
        }

        let parentFD = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parentFD >= 0 else { return .failure(SafeMove.refusal(errno, missing: .gone)) }
        defer { close(parentFD) }
        let name = url.lastPathComponent
        guard let folder = SafeMove.path(of: parentFD) else { return .failure(.oddPath) }
        let spelled = folder + "/" + name
        if expected != nil, spelled != path { return .failure(.oddPath) }

        var parent = stat(), item = stat()
        guard fstat(parentFD, &parent) == 0 else { return .failure(.failed) }
        guard fstatat(parentFD, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            return .failure(SafeMove.refusal(errno, missing: .gone))
        }
        if let expected, Int64(item.st_dev) != expected.device || UInt64(item.st_ino) != expected.fileNumber {
            return .failure(.changed)
        }
        if let refusal = policy.checkMove(URL(fileURLWithPath: spelled), item: item, parent: parent) {
            return .failure(refusal)
        }

        // The Trash: a real folder of the person's, on the same volume.
        var trash = stat()
        guard lstat(policy.person.trash.path, &trash) == 0, trash.st_mode & S_IFMT == S_IFDIR,
              trash.st_uid == policy.trashOwner else { return .failure(.trashUnusable) }
        guard trash.st_dev == item.st_dev else { return .failure(.otherVolume) }
        return body(parentFD, spelled, item)
    }

    /// The rename itself, after `checked`.
    private func moveChecked(parentFD: Int32, name: String, item: stat, trashName: String) -> Result<URL, HelperRefusal> {
        beforeRename?()

        for candidate in [trashName, HelperPolicy.timedName(trashName, at: now())] {
            let destination = policy.person.trash.appendingPathComponent(candidate)
            if renameatx_np(parentFD, name, AT_FDCWD, destination.path, SafeMove.renameFlags) != 0 {
                if errno == EEXIST { continue }
                return .failure(SafeMove.refusal(errno, missing: .gone))
            }
            afterRename?()
            // Read the one item back: it must be what was checked. If not, something raced the move; put back
            // whatever arrived, never over anything, and say so.
            var landed = stat()
            guard lstat(destination.path, &landed) == 0, landed.st_dev == item.st_dev, landed.st_ino == item.st_ino else {
                let undone = renameatx_np(AT_FDCWD, destination.path, parentFD, name, SafeMove.renameFlags) == 0
                return .failure(undone ? .changed : .swappedAndStuck)
            }
            return .success(destination)
        }
        return .failure(.nameTaken)
    }

    /// Puts the item at `trashedPath` (directly in the person's Trash, file number `fileNumber`) back at
    /// `originalPath`. The folder it goes into must exist: the helper never makes folders.
    public func putBack(_ trashedPath: String, to originalPath: String, fileNumber: UInt64) -> HelperRefusal? {
        let trashed = URL(fileURLWithPath: trashedPath), destination = URL(fileURLWithPath: originalPath)
        guard trashed.path == trashedPath, destination.path == originalPath, originalPath.hasPrefix("/"),
              HelperPolicy.isPlainName(trashed.lastPathComponent),
              HelperPolicy.isPlainName(destination.lastPathComponent) else { return .badName }

        var item = stat()
        guard lstat(trashedPath, &item) == 0 else { return SafeMove.refusal(errno, missing: .gone) }
        // The folder first (opening it only reads): a missing one is the clearest reason, and the guard can't judge
        // a path whose folders are gone as it judges one that exists.
        let folderFD = open(destination.deletingLastPathComponent().path,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folderFD >= 0 else { return SafeMove.refusal(errno, missing: .destinationFolderMissing) }
        defer { close(folderFD) }
        let name = destination.lastPathComponent
        guard let folder = SafeMove.path(of: folderFD), folder + "/" + name == originalPath else { return .oddPath }
        if let refusal = policy.checkPutBack(trashed: trashed, item: item, fileNumber: fileNumber,
                                             destination: destination) { return refusal }
        let holdingFD = openHolding()
        guard holdingFD >= 0 else { return .failed }
        defer { close(holdingFD) }
        beforeRename?()

        // The person's Trash is theirs, so whatever sits under that name can change between the check above and a
        // rename by path. The item first goes where only the helper can reach it, is checked again as it is there,
        // and only then goes to its place: something swapped in never reaches the destination (security review,
        // 2026-12-18, Q14 A).
        let held = UUID().uuidString
        if renameatx_np(AT_FDCWD, trashedPath, holdingFD, held, SafeMove.renameFlags) != 0 {
            return SafeMove.refusal(errno, missing: .gone)
        }
        afterRename?()
        var there = stat()
        let refusal: HelperRefusal?
        if fstatat(holdingFD, held, &there, AT_SYMLINK_NOFOLLOW) != 0 {
            refusal = .failed
        } else if there.st_dev != item.st_dev || there.st_ino != item.st_ino {
            refusal = .changed
        } else if let changed = policy.checkPutBack(trashed: trashed, item: there, fileNumber: fileNumber,
                                                    destination: destination) {
            refusal = changed
        } else if renameatx_np(holdingFD, held, folderFD, name, SafeMove.renameFlags) != 0 {
            refusal = errno == EEXIST ? .destinationTaken : SafeMove.refusal(errno, missing: .gone)
        } else {
            return nil
        }
        return sendBack(holdingFD, held, to: trashed) ? refusal : .swappedAndStuck
    }

    /// The holding folder, made if missing: it must be a real folder of the helper's own that nobody else can open.
    private func openHolding() -> Int32 {
        let url = URL(fileURLWithPath: holding)
        let parentFD = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parentFD >= 0 else { return -1 }
        defer { close(parentFD) }
        if mkdirat(parentFD, url.lastPathComponent, 0o700) != 0, errno != EEXIST { return -1 }
        let fd = openat(parentFD, url.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { close(fd); return -1 }
        return fd
    }

    /// Back to the Trash from the holding folder: under its name, or with the time added, or a name nobody can
    /// guess if something took those. False if it can't leave (it then stays where only the helper reaches it).
    private func sendBack(_ holdingFD: Int32, _ held: String, to trashed: URL) -> Bool {
        let folder = trashed.deletingLastPathComponent().path, name = trashed.lastPathComponent
        let ext = (name as NSString).pathExtension, stem = (name as NSString).deletingPathExtension
        let unguessable = "\(stem) \(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : "." + ext)
        for candidate in [name, HelperPolicy.timedName(name, at: now()), unguessable] where HelperPolicy.isPlainName(candidate) {
            if renameatx_np(holdingFD, held, AT_FDCWD, folder + "/" + candidate, SafeMove.renameFlags) == 0 { return true }
            guard errno == EEXIST else { return false }
        }
        return false
    }

    /// The path macOS has for an open folder, or nil.
    static func path(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return String(cString: buffer)
    }

    /// What an error from `open`, `fstatat` or `renameatx_np` means here.
    static func refusal(_ code: Int32, missing: HelperRefusal) -> HelperRefusal {
        switch code {
        case ENOENT, ENOTDIR: return missing
        case ELOOP: return .linkInPath
        case EXDEV: return .otherVolume
        case EEXIST: return .nameTaken
        default: return .failed
        }
    }
}
