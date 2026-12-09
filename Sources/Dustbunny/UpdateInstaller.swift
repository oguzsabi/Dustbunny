import Foundation
import AppKit
import Security
import DustbunnyCore

/// Puts a downloaded release in place of this app and opens it again.
///
/// The disk image is mounted read-only, out of sight, in a private folder; the app is copied out and the image
/// is detached again, whatever happens. The copy must be signed by the same developer as the app that is
/// running (its designated requirement, so no team ID is written here), with the same bundle ID and the
/// advertised, newer version. Only then does it replace this app, in one step on the same disk.
enum UpdateInstaller {
    /// Passed to the new copy so it waits for this one to quit. It only ever waits, for at most 15 seconds;
    /// every later version must keep accepting it.
    static let waitFlag = "--wait-for-exit"

    enum Failure: LocalizedError, Equatable {
        case place(String)
        case unsigned
        case mount
        case noAppInImage
        case signature
        case wrongApp
        case replace(String)
        case busy

        var errorDescription: String? {
            switch self {
            case .place(let why): return why
            case .unsigned: return "This copy of Dustbunny was built on this Mac, so it can't check who signed the new version. Download it from GitHub instead."
            case .mount: return "The download couldn't be opened."
            case .noAppInImage: return "The download didn't hold Dustbunny."
            case .signature: return "The download isn't signed by Dustbunny's developer, so it wasn't installed."
            case .wrongApp: return "The download wasn't the version GitHub listed, so it wasn't installed."
            case .replace(let why): return "Dustbunny couldn't replace itself: \(why)"
            case .busy: return UpdateModel.busyMessage
            }
        }
    }

    /// Downloads, checks and installs `offer`. Returns once the new copy is in place; call `relaunch` next.
    /// `mayReplace` is asked right before the swap, so a clean started during the download stops it.
    static func install(_ offer: UpdateOffer, using transport: UpdateTransport, bundle: URL = Bundle.main.bundleURL,
                        mayReplace: @MainActor () -> Bool) async throws {
        if let why = UpdatePlace.check(bundle).explanation { throw Failure.place(why) }
        let requirement = try requirementOfThisApp()
        let bundleID = Bundle(url: bundle)?.bundleIdentifier ?? ""

        let fm = FileManager.default
        // On the app's own disk, so the final swap is a single rename.
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        // A folder an image is still mounted on is never removed.
        var leftMounted = false
        defer { if !leftMounted { try? fm.removeItem(at: work) } }

        let image = work.appendingPathComponent("Dustbunny.dmg")
        try await transport.download(offer.download, size: offer.size, to: image)

        let staged = work.appendingPathComponent("Dustbunny.app")
        let mountPoint = work.appendingPathComponent("image", isDirectory: true)
        let copied = await Task.detached { () -> (leftMounted: Bool, error: Error?) in
            do { try fm.createDirectory(at: mountPoint, withIntermediateDirectories: false) } catch { return (false, error) }
            guard hdiutil(["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mountPoint.path]) == 0 else {
                return (false, Failure.mount)
            }
            var failure: Error?
            let inImage = mountPoint.appendingPathComponent("Dustbunny.app")
            let kind = try? fm.attributesOfItem(atPath: inImage.path)[.type] as? FileAttributeType
            if kind != .typeDirectory {
                failure = Failure.noAppInImage
            } else {
                do { try fm.copyItem(at: inImage, to: staged) } catch { failure = error }
            }
            return (hdiutil(["detach", mountPoint.path, "-force"]) != 0, failure)
        }.value
        leftMounted = copied.leftMounted
        if let error = copied.error { throw error }

        try verify(staged, requirement: requirement, bundleID: bundleID, version: offer.version)
        guard await mayReplace() else { throw Failure.busy }
        do {
            _ = try fm.replaceItemAt(bundle, withItemAt: staged, backupItemName: nil, options: [])
        } catch {
            throw Failure.replace(error.localizedDescription)
        }
    }

    /// Asks macOS to open the new copy, which waits for this one to quit, then quits.
    ///
    /// The launch isn't awaited: the new copy waits before it checks in with macOS, so waiting for it here
    /// would wait for ever. If AppKit doesn't quit (a sheet or dialog can hold it), this copy saves the
    /// usage history and exits after a few seconds, so the new one never runs next to it.
    @MainActor
    static func relaunch(_ bundle: URL = Bundle.main.bundleURL) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.arguments = [waitFlag, String(getpid())]
        NSWorkspace.shared.openApplication(at: bundle, configuration: config) { _, _ in }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                UsageHistoryModel.shared.saveOnQuit()
                exit(0)
            }
        }
    }

    /// Called at launch with the old copy's process ID: waits until it has quit, for at most 15 seconds.
    static func waitForExit(_ argument: String) {
        guard let pid = Int32(argument), pid > 1, pid != getpid() else { return }
        let deadline = Date().addingTimeInterval(15)
        while kill(pid, 0) == 0, Date() < deadline { usleep(100_000) }
    }

    // MARK: Signature

    /// The running app's designated requirement: its bundle ID, signed through Apple by its developer.
    /// A copy without a developer (built locally, ad-hoc) can't vouch for anything, so it can't update.
    static func requirementOfThisApp() throws -> SecRequirement {
        var me: SecCode?
        var mine: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              teamID(of: mine) != nil else { throw Failure.unsigned }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.unsigned
        }
        return requirement
    }

    /// Checks every architecture and everything nested in `app` against `requirement`, then its bundle ID and version.
    static func verify(_ app: URL, requirement: SecRequirement, bundleID: String, version: AppVersion) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { throw Failure.signature }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess else {
            throw Failure.signature
        }
        guard let info = Bundle(url: app)?.infoDictionary, info["CFBundleIdentifier"] as? String == bundleID,
              let shown = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), shown == version else {
            throw Failure.wrongApp
        }
    }

    private static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else {
            return nil
        }
        return team
    }

    /// macOS's disk image tool, from its fixed path with an argument list; no shell.
    private static func hdiutil(_ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
