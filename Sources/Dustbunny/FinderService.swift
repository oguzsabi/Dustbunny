import AppKit
import DustbunnyCore

/// "Uninstall with Dustbunny" on an app's right-click menu in Finder: a macOS service, named in the Info.plist that
/// `scripts/build-app.sh` writes. Any program can send such a request, so a location in it is only a question: it is
/// compared with the apps the Uninstaller found itself, and can show and pick those, nothing more.
@MainActor
final class FinderService: NSObject {
    /// The most locations read from one request.
    nonisolated static let limit = 100

    private let raise: () -> Void
    private let ask: ([URL]) -> Void

    /// `raise` brings the main window forward, `ask` gets the locations; tests give their own.
    init(raise: @escaping () -> Void, ask: @escaping ([URL]) -> Void) {
        self.raise = raise
        self.ask = ask
    }

    /// The one macOS calls. Finder waits for this to return, so the work is left to a task.
    static let shared = FinderService(raise: { Task { await MonitorWindows.raiseMain() } },
                                      ask: { asked in Task { await AppModel.shared?.uninstallFromFinder(asked) } })

    /// The service itself: `NSMessage` in Info.plist names this method.
    @objc func uninstallApp(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let asked = FinderService.files(on: pasteboard)
        raise()
        if !asked.isEmpty { ask(asked) }
    }

    /// The file locations on `pasteboard`, no other kind of address, at most `limit`.
    nonisolated static func files(on pasteboard: NSPasteboard) -> [URL] {
        let found = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return Array(found.prefix(limit))
    }

    // MARK: Matching

    /// Which file a path is, and whether it's a link. Never follows one.
    struct Look: Hashable, Sendable {
        let device: Int32
        let file: UInt64
        let isLink: Bool

        static func at(_ path: String) -> Look? {
            var s = stat()
            guard lstat(path, &s) == 0 else { return nil }
            return Look(device: s.st_dev, file: UInt64(s.st_ino), isLink: s.st_mode & S_IFMT == S_IFLNK)
        }
    }

    /// Why an app that was asked for can't be shown.
    enum Refusal: Equatable, Sendable {
        case busy, gone, dustbunny, macOS, elsewhere, someOfThem

        var sentence: String {
            switch self {
            case .busy: "Finish what Dustbunny is doing first, then choose the app in Finder again."
            case .gone: "That app isn't there any more."
            case .dustbunny: "Dustbunny can't uninstall itself. Quit it and drag it to the Trash in Finder."
            case .macOS: "That app is part of macOS, so it stays."
            case .elsewhere: "Dustbunny only uninstalls apps in your Applications folders."
            case .someOfThem: "Some of those apps can't be uninstalled here."
            }
        }
    }

    struct Match: Equatable, Sendable {
        /// The apps asked for that the Uninstaller lists, once each.
        var apps: [InstalledApp] = []
        /// Which file each of them was, by its ID, to check again once it's measured.
        var files: [String: Look] = [:]
        /// Said when something asked for isn't among them.
        var refusal: Refusal?
    }

    /// The apps among `installed` (all that were found in `folders`) that `asked` points at, by file and not by
    /// spelling. Off the main thread: a folder can be on a slow drive. `look` is `lstat`; tests record it.
    nonisolated static func match(_ asked: [URL], installed: [InstalledApp], folders: [URL],
                                  look: (String) -> Look? = { Look.at($0) }) -> Match {
        let known = Dictionary(installed.compactMap { app in look(app.url.path).map { ($0, app) } },
                               uniquingKeysWith: { a, _ in a })
        var out = Match(), refusals: [Refusal] = []
        let places = folders.map { parts($0.path) }
        for url in asked {
            switch one(url.path, known: known, folders: places, look: look) {
            case .success(let (app, file)):
                if !UninstallerModel.listed(app.bundleID) {
                    refusals.append(AppTraces.isApple(app.bundleID.lowercased()) ? .macOS : .dustbunny)
                } else if out.files.updateValue(file, forKey: app.id) == nil {
                    out.apps.append(app)
                }
            case .failure(let why): refusals.append(why.refusal)
            }
        }
        out.refusal = out.apps.isEmpty ? refusals.first : refusals.isEmpty ? nil : .someOfThem
        return out
    }

    private struct NoMatch: Error { let refusal: Refusal }

    /// The installed app at `path`. Only a place where the Uninstaller lists apps, an Applications folder and one
    /// folder below, is looked at: for anything else the path alone decides. Otherwise any program could make macOS
    /// ask for Documents in Dustbunny's name.
    private nonisolated static func one(_ path: String, known: [Look: InstalledApp], folders: [[String]],
                                        look: (String) -> Look?) -> Result<(InstalledApp, Look), NoMatch> {
        func refuse(_ r: Refusal) -> Result<(InstalledApp, Look), NoMatch> { .failure(NoMatch(refusal: r)) }
        var place = parts(path)
        if isSystem(place) { return refuse(.macOS) }
        guard isInside(place, folders, depths: 1...2) else { return refuse(.elsewhere) }
        // The folder in between can be a link: followed once, and only to another place in the Applications folders.
        if isInside(place, folders, depths: 2...2) {
            let parent = Array(place.dropLast())
            if look(joined(parent))?.isLink == true {
                guard let end = destination(parent), isInside(end, folders, depths: 0...1),
                      isInside(end, folders, depths: 0...0) || look(joined(end))?.isLink == false else { return refuse(.elsewhere) }
                place = end + place.suffix(1)
            }
        }
        guard let found = look(joined(place)) else { return refuse(.gone) }
        if let app = known[found] { return .success((app, found)) }
        // Safari is a link into /System. Where a link leads is read for the sentence only.
        return refuse(found.isLink && destination(place).map(isSystem) == true ? .macOS : .elsewhere)
    }

    /// The names in a path, without empty ones and ".". Like all of this but `destination`, it works on the text alone.
    private nonisolated static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0 != "." }
    }

    private nonisolated static func joined(_ parts: [String]) -> String { "/" + parts.joined(separator: "/") }

    private nonisolated static func isSystem(_ place: [String]) -> Bool {
        place.count > 1 && place[0].lowercased() == "system" && !place.contains("..")
    }

    /// Whether `place` is in one of `folders`, that many names below it, in any letter case.
    private nonisolated static func isInside(_ place: [String], _ folders: [[String]], depths: ClosedRange<Int>) -> Bool {
        !place.contains("..") && folders.contains { folder in
            depths.contains(place.count - folder.count)
                && zip(folder, place).allSatisfy { $0.lowercased() == $1.lowercased() }
        }
    }

    /// Where the link at `place` leads, as written in it and with its ".." worked out. Reads only the link.
    private nonisolated static func destination(_ place: [String]) -> [String]? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: joined(place)) else { return nil }
        var out = target.hasPrefix("/") ? [] : Array(place.dropLast())
        for name in parts(target) {
            if name != ".." { out.append(name) } else if !out.isEmpty { out.removeLast() }
        }
        return out
    }

    // MARK: After an update

    /// The build that last had macOS read its services again.
    nonisolated static let refreshedBuildKey = "servicesRefreshedBuild"

    /// macOS builds its list of services at login, so after an install or an update it's asked once to look again.
    static func refreshOnce(build: String, defaults: UserDefaults, refresh: () -> Void) {
        guard defaults.string(forKey: refreshedBuildKey) != build else { return }
        refresh()
        defaults.set(build, forKey: refreshedBuildKey)
    }

    /// Ready for requests, one of which may have started Dustbunny. Only as a real app: tests and the command line
    /// never reach macOS here.
    static func start() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSApp.servicesProvider = shared
        refreshOnce(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "", defaults: .standard) {
            NSUpdateDynamicServices()
        }
    }
}
