import Foundation
import DustbunnyCore

/// The helper's two moves, done so that what was checked is what moves. As root, "check the path, then move the
/// path" lets another program swap a folder in between; so the folder holding the item is opened once, with no link
/// allowed anywhere in its path, and the item is read and renamed through that handle. The person's Trash can't be
/// opened by the helper (macOS guards it), so that side is named by path, with no link allowed and nothing
/// overwritten, and the one item is read back afterwards. Proven on this Mac in phase 35's step 0.
public struct SafeMove: Sendable {
    public let policy: HelperPolicy
    /// When the name in the Trash is taken. Tests fix it.
    public var now: @Sendable () -> Date = { Date() }
    /// Runs between the checks and the rename. Only tests set it, to swap the item in that moment.
    var beforeRename: (@Sendable () -> Void)? = nil

    public init(policy: HelperPolicy) { self.policy = policy }

    /// Moves the item at `path` (which must be `device`/`fileNumber`) into the person's Trash as `trashName`, or
    /// with the time added if that is taken. Returns where it landed.
    public func toTrash(_ path: String, device: Int64, fileNumber: UInt64, trashName: String,
                        bundleID: String? = nil) -> Result<URL, HelperRefusal> {
        guard HelperPolicy.isPlainName(trashName) else { return .failure(.badName) }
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

        var parent = stat(), item = stat()
        guard fstat(parentFD, &parent) == 0 else { return .failure(.failed) }
        guard fstatat(parentFD, name, &item, AT_SYMLINK_NOFOLLOW) == 0 else {
            return .failure(SafeMove.refusal(errno, missing: .gone))
        }
        guard Int64(item.st_dev) == device, UInt64(item.st_ino) == fileNumber else { return .failure(.changed) }
        if let refusal = policy.checkMove(url, item: item, parent: parent, bundleID: bundleID) {
            return .failure(refusal)
        }

        // The Trash: a real folder of the person's, on the same volume.
        var trash = stat()
        guard lstat(policy.person.trash.path, &trash) == 0, trash.st_mode & S_IFMT == S_IFDIR,
              trash.st_uid == policy.trashOwner else { return .failure(.trashUnusable) }
        guard trash.st_dev == item.st_dev else { return .failure(.otherVolume) }
        beforeRename?()

        for candidate in [trashName, HelperPolicy.timedName(trashName, at: now())] {
            let destination = policy.person.trash.appendingPathComponent(candidate)
            if renameatx_np(parentFD, name, AT_FDCWD, destination.path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) != 0 {
                if errno == EEXIST { continue }
                return .failure(SafeMove.refusal(errno, missing: .gone))
            }
            // Read the one item back: it must be what was checked. If not, something raced the move; put back
            // whatever arrived and report it.
            var landed = stat()
            guard lstat(destination.path, &landed) == 0, landed.st_dev == item.st_dev, landed.st_ino == item.st_ino else {
                _ = renameatx_np(AT_FDCWD, destination.path, parentFD, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
                return .failure(.changed)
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
        if let refusal = policy.checkPutBack(trashed: trashed, item: item, fileNumber: fileNumber,
                                             destination: destination) { return refusal }

        if renameatx_np(AT_FDCWD, trashedPath, folderFD, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) != 0 {
            if errno == EEXIST { return .destinationTaken }
            if errno == EXDEV { return .otherVolume }
            return SafeMove.refusal(errno, missing: .gone)
        }
        var back = stat()
        guard fstatat(folderFD, name, &back, AT_SYMLINK_NOFOLLOW) == 0, back.st_dev == item.st_dev,
              back.st_ino == item.st_ino else {
            _ = renameatx_np(folderFD, name, AT_FDCWD, trashedPath, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY))
            return .changed
        }
        return nil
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
