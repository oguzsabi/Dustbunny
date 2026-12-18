import Foundation
import Security

/// Names shared by Dustbunny and its root helper. The helper carries the app's name, so people recognise it in
/// Login Items, in macOS's notifications and in Activity Monitor.
public enum HelperNames {
    public static let appBundleID = "com.oguzsabitay.dustbunny"
    /// The launchd label, the XPC service name and the helper's signing identifier.
    public static let label = "com.oguzsabitay.dustbunny.helper"
    public static let plistName = label + ".plist"
    /// Where the program sits in the app, as the daemon plist's `BundleProgram` says.
    public static let bundleProgram = "Contents/Helpers/Dustbunny"
}

/// What the app and the helper say to each other. Bumped when a request changes, so an old app and a new helper
/// (or the other way round) notice instead of guessing.
public let helperProtocolVersion = 1

/// The helper's requests: a fixed list. Paths are only ever data; nothing in a request becomes a command.
/// Replies carry a `HelperRefusal` raw value (0 when it worked).
@objc public protocol DustbunnyHelperProtocol {
    /// The helper's `helperProtocolVersion`, and the `HelperRefusal` it gives every request (0 when it serves), so
    /// the app can tell an older helper after a newer one ran from a working one before asking anything.
    func version(withReply reply: @escaping (Int, Int32) -> Void)

    /// Moves the protected item at `path` to the person's Trash as `trashName`, if it is still the item with
    /// `device` and `fileNumber`. Replies with a refusal code and, when it moved, where it landed.
    func moveToTrash(_ path: String, device: Int64, fileNumber: UInt64, trashName: String,
                     withReply reply: @escaping (Int32, String?) -> Void)

    /// Puts the item at `trashedPath` (directly in the person's Trash, file number `fileNumber`) back at
    /// `originalPath`.
    func putBack(_ trashedPath: String, to originalPath: String, fileNumber: UInt64,
                 withReply reply: @escaping (Int32) -> Void)

    /// Runs one of the fixed `AdminTask`s, by its raw value. Replies with a refusal code and the tools' output.
    func runTask(_ task: Int32, withReply reply: @escaping (Int32, String) -> Void)
}

/// Why the helper didn't do something. Codes, not text: the app explains them.
public enum HelperRefusal: Int32, Error, Sendable, CaseIterable {
    /// From a reply's code; a code this app doesn't know is a failure, never success.
    public init(code: Int32) { self = HelperRefusal(rawValue: code) ?? .failed }

    case none = 0
    /// The person isn't an administrator of this Mac.
    case notAdmin = 1
    /// `PathGuard` refuses it for this person.
    case outsideGuard = 2
    /// The person could move it alone: Clean up does that, no helper needed.
    case notProtected = 3
    /// Not owned by the system account.
    case notRootOwned = 4
    /// In an Applications folder, only a whole app directly inside may go.
    case notWholeApp = 5
    /// Dustbunny never removes itself.
    case isDustbunny = 6
    /// Locked by the system (`schg`, `sappnd`).
    case systemLocked = 7
    /// Protected by System Integrity Protection.
    case systemProtected = 8
    /// It's gone.
    case gone = 9
    /// Something else is there now (another file number or device).
    case changed = 10
    /// A link somewhere in the path.
    case linkInPath = 11
    /// The person's Trash is missing, a link, not a folder or not theirs.
    case trashUnusable = 12
    /// The item and the Trash are on different volumes (that would be a copy, then a delete).
    case otherVolume = 13
    /// The name is taken in the Trash, even with the time added.
    case nameTaken = 14
    /// Something is already at the place to put it back.
    case destinationTaken = 15
    /// The folder to put it back into is gone; the helper never makes folders.
    case destinationFolderMissing = 16
    /// Put back takes only what sits directly in the person's Trash.
    case notInTrash = 17
    /// Not one of the fixed tasks.
    case unknownTask = 18
    /// A newer Dustbunny's helper ran on this Mac; this older one refuses everything.
    case newerHelperSeen = 19
    /// The file that remembers the newest helper can't be trusted (not root's, a link, unreadable).
    case versionFileUnsafe = 20
    /// The name for the Trash isn't one plain file name.
    case badName = 21
    /// The move itself failed (an error from macOS).
    case failed = 22
    /// The path isn't spelled exactly as the folder that was opened (`..`, `.`, a doubled slash, other letter case).
    case oddPath = 23
    /// Something else took the item's place during the move, and it couldn't be moved back.
    case swappedAndStuck = 24
    /// The helper couldn't tell who asked: a user ID macOS doesn't know, or the system account itself.
    case unknownPerson = 25

    /// What the app says, in its own words.
    public var explanation: String {
        switch self {
        case .none: return "Done."
        case .notAdmin: return "Only an administrator of this Mac can remove this without a password."
        case .outsideGuard: return "It's outside the folders Dustbunny is allowed to touch."
        case .notProtected: return "It isn't protected by macOS; Clean up can move it."
        case .notRootOwned: return "It doesn't belong to macOS's system account."
        case .notWholeApp: return "Only a whole app can be removed from Applications."
        case .isDustbunny: return "Dustbunny doesn't remove itself."
        case .systemLocked: return "macOS has locked it; Dustbunny leaves it alone."
        case .systemProtected: return "It's part of macOS."
        case .gone: return "It's already gone."
        case .changed: return "It changed since Dustbunny looked, so it was left alone."
        case .linkInPath: return "A link is in the way, so it was left alone."
        case .trashUnusable: return "Your Trash can't be used for this. Drag it to the Trash in Finder."
        case .otherVolume: return "It's on another disk than your Trash. Drag it to the Trash in Finder."
        case .nameTaken: return "Something in the Trash has its name. Try again in a moment."
        case .destinationTaken: return "Something new is already there, so it was left in the Trash."
        case .destinationFolderMissing: return "The folder it came from is gone, so it was left in the Trash."
        case .notInTrash: return "It isn't in your Trash, so Dustbunny left it alone."
        case .unknownTask: return "Dustbunny doesn't know that task."
        case .newerHelperSeen: return "A newer Dustbunny was on this Mac. Install the newest Dustbunny to use this again."
        case .versionFileUnsafe: return "Dustbunny's helper can't trust its own records, so it does nothing."
        case .badName: return "Dustbunny couldn't name it in the Trash."
        case .failed: return "macOS didn't allow the move."
        case .oddPath: return "Dustbunny was given an unusual path for it, so it left it alone."
        case .swappedAndStuck: return "Something else took its place while it moved and couldn't be moved back. Check your Trash and where it was."
        case .unknownPerson: return "Dustbunny's helper couldn't tell who asked, so it did nothing."
        }
    }
}

/// The code-signing requirements each side holds the other to. Built from the team in the caller's own signature,
/// so no team ID is written in this repository. Nil for anything that isn't a team ID: then nobody is accepted.
public enum SigningRequirement {
    /// Signed with a Developer ID (not a development certificate), by the same team.
    private static let developerIDTeam = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and "
        + "certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "

    /// Who the helper talks to: Dustbunny itself.
    public static func client(teamID: String) -> String? {
        requirement(identifier: HelperNames.appBundleID, teamID: teamID)
    }

    /// Who the app talks to: its own helper.
    public static func helper(teamID: String) -> String? {
        requirement(identifier: HelperNames.label, teamID: teamID)
    }

    /// A team ID is ten capital letters and digits; nothing else gets into the requirement's text.
    public static func isTeamID(_ s: String) -> Bool {
        s.utf8.count == 10 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) }
    }

    private static func requirement(identifier: String, teamID: String) -> String? {
        guard isTeamID(teamID) else { return nil }
        return "identifier \"\(identifier)\" and " + developerIDTeam + "\"\(teamID)\""
    }
}

/// The running program's own signature, which the helper builds its requirements from.
public enum OwnSignature {
    /// The team in this program's signature, if it has one and it passes macOS's check; else nil.
    public static func teamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess, let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Whether this running program meets `requirement` (the text of a code-signing requirement).
    public static func satisfies(_ requirement: String) -> Bool {
        var code: SecCode?, req: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else {
            return false
        }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
}
