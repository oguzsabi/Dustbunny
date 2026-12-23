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
    private let ask: ([Asked]) -> Void
    private let late: () -> Void
    private let read: @Sendable (NSPasteboard) -> [Asked]
    private let wait: TimeInterval, pause: TimeInterval
    /// Nothing is read before this, nor while an earlier read still waits for its data.
    private var readAgain = Date.distantPast
    /// Counts the reads, so a finished one never ends the wait for a later one.
    private var reads = 0
    private var reading: Int?

    /// `raise` brings the main window forward, `ask` gets the locations, `late` says that they couldn't be read; tests
    /// give their own, and their own `read`, how long it may take (`wait`) and how long nothing is read after one that
    /// took longer (`pause`).
    init(raise: @escaping () -> Void, ask: @escaping ([Asked]) -> Void, late: @escaping () -> Void = {},
         read: @escaping @Sendable (NSPasteboard) -> [Asked] = { FinderService.files(on: $0) },
         wait: TimeInterval = 1, pause: TimeInterval = 30) {
        self.raise = raise
        self.ask = ask
        self.late = late
        self.read = read
        self.wait = wait
        self.pause = pause
    }

    /// The one macOS calls. Finder waits for this to return, so the work is left to a task.
    static let shared = FinderService(raise: { Task { await MonitorWindows.raiseMain() } },
                                      ask: { asked in Task { await AppModel.shared?.uninstallFromFinder(asked) } },
                                      late: { Task { @MainActor in AppModel.shared?.requestCameLate() } })

    /// The service itself: `NSMessage` in Info.plist names this method.
    @objc func uninstallApp(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let asked = readInTime(pasteboard)
        raise()
        guard let asked else { return late() }
        if !asked.isEmpty { ask(asked) }
    }

    private final class Answer: @unchecked Sendable { var asked: [Asked] = [] }

    /// What's asked for, or nil if that takes too long. A program can promise the data and never hand it over, and
    /// reading waits for it: here that would stop Dustbunny, so it's read on a thread of its own.
    private func readInTime(_ pasteboard: NSPasteboard) -> [Asked]? {
        guard reading == nil, Date() >= readAgain else { return nil }
        reads += 1
        reading = reads
        let this = reads
        let answer = Answer(), done = DispatchSemaphore(value: 0), read = read
        nonisolated(unsafe) let pasteboard = pasteboard
        let thread = Thread {
            answer.asked = read(pasteboard)
            done.signal()
            Task { @MainActor in if self.reading == this { self.reading = nil } }
        }
        // As the main thread, which waits for it.
        thread.qualityOfService = .userInteractive
        thread.start()
        guard done.wait(timeout: .now() + wait) == .success else {
            readAgain = Date().addingTimeInterval(pause)
            return nil
        }
        reading = nil
        return answer.asked
    }

    /// Where a request says a file is. Finder can name it by its number instead of its path
    /// (`file:///.file/id=<drive>.<file>`), and turning that into a path makes macOS look the file up, wherever it is.
    enum Asked: Hashable, Sendable {
        case path(String), number(String)

        /// Stays an `NSURL`: as a `URL`, a file number is looked up at once.
        init(_ url: NSURL) {
            self = url.isFileReferenceURL() ? .number(Asked.number(url)) : .path(url.path ?? "")
        }

        /// The number of the file at `path`, itself if it's a link.
        static func number(at path: String) -> String? {
            CFURLCreateFileReferenceURL(nil, URL(fileURLWithPath: path) as CFURL, nil).map { number($0.takeRetainedValue()) }
        }

        private static func number(_ url: NSURL) -> String {
            (CFURLGetString(url) as String).replacingOccurrences(of: "file:///.file/id=", with: "", options: .anchored)
                .trimmingCharacters(in: ["/"])
        }
    }

    /// The file locations on `pasteboard`, no other kind of address, at most `limit`.
    nonisolated static func files(on pasteboard: NSPasteboard) -> [Asked] {
        let found = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? []
        return found.prefix(limit).map(Asked.init)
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
        case busy, late, gone, changed, dustbunny, macOS, apple, elsewhere, someOfThem, noneOfThem

        var sentence: String {
            switch self {
            // Over a confirm this mustn't read as a reason to go on with it.
            case .busy: "Dustbunny is busy, so nothing was added. Choose the app in Finder again after this."
            case .late: "That request couldn't be read. Wait half a minute, then choose the app in Finder again."
            case .gone: "That app isn't there any more."
            case .changed: "That app has just changed. Choose it in Finder again."
            case .dustbunny: "Dustbunny can't uninstall itself. Quit it and drag it to the Trash in Finder."
            case .macOS: "That app is part of macOS, so it stays."
            case .apple: "That app is from Apple, and Dustbunny doesn't uninstall it."
            case .elsewhere: "Dustbunny only uninstalls apps in your Applications folders."
            case .someOfThem: "Some of those apps can't be uninstalled here."
            case .noneOfThem: "None of those apps can be uninstalled here."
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
    nonisolated static func match(_ asked: [Asked], installed: [InstalledApp], folders: [URL],
                                  look: (String) -> Look? = { Look.at($0) }) -> Match {
        // `~/Applications` can be a link, to Documents or a drive that no longer answers. The Uninstaller lists nothing there.
        let folders = folders.filter { Look.at($0.path)?.isLink != true }
        let known = Dictionary(installed.compactMap { app in look(app.url.path).map { ($0, app) } },
                               uniquingKeysWith: { a, _ in a })
        var out = Match(), refusals: [Refusal] = []
        let places = folders.map { parts($0.path) }
        var numbers: [String: String]?
        for location in asked {
            let path: String
            switch location {
            case .path(let written): path = written
            case .number(let number):
                if numbers == nil { numbers = pathsByNumber(installed: installed, folders: folders) }
                guard let known = numbers?[number] else { refusals.append(.elsewhere); continue }
                path = known
            }
            switch one(path, known: known, folders: places, look: look) {
            case .success(let (app, file)):
                if !UninstallerModel.listed(app.bundleID) {
                    refusals.append(AppTraces.isApple(app.bundleID.lowercased()) ? .apple : .dustbunny)
                } else if out.files.updateValue(file, forKey: app.id) == nil {
                    out.apps.append(app)
                }
            case .failure(let why): refusals.append(why.refusal)
            }
        }
        if !out.apps.isEmpty {
            out.refusal = refusals.isEmpty ? nil : .someOfThem
        } else {
            // The other sentences are about one app.
            out.refusal = refusals.count > 1 && Set(refusals) != [.elsewhere] ? .noneOfThem : refusals.first
        }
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
        // The same folders by their longer name: "/System/Volumes/Data/Applications" is "/Applications".
        if place.prefix(3).map({ $0.lowercased() }) == ["system", "volumes", "data"] { place.removeFirst(3) }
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

    /// The paths a file number may stand for: the apps found, what else is right in their folders, and macOS's own apps,
    /// for the sentence. Any other number stays one, so nothing elsewhere is looked up.
    private nonisolated static func pathsByNumber(installed: [InstalledApp], folders: [URL]) -> [String: String] {
        let macOS = ["/System/Applications", "/System/Applications/Utilities", "/System/Cryptexes/App/System/Applications"]
        let inside = (folders.map(\.path) + macOS).flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
        }
        return Dictionary((installed.map(\.url.path) + inside).compactMap { path in Asked.number(at: path).map { ($0, path) } },
                          uniquingKeysWith: { a, _ in a })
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

    /// The build that last had macOS read its services again, and where it was: opened from its disk image first, the copy
    /// in Applications has to ask too.
    nonisolated static let refreshedBuildKey = "servicesRefreshedBuild"

    /// macOS builds its list of services at login, so after an install or an update it's asked once to look again.
    static func refreshOnce(build: String, at path: String, defaults: UserDefaults, refresh: () -> Void) {
        let build = "\(build) \(path)"
        guard defaults.string(forKey: refreshedBuildKey) != build else { return }
        refresh()
        defaults.set(build, forKey: refreshedBuildKey)
    }

    /// Ready for requests, one of which may have started Dustbunny. Only as a real app: tests and the command line
    /// never reach macOS here.
    static func start() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSApp.servicesProvider = shared
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        refreshOnce(build: build, at: Bundle.main.bundlePath, defaults: .standard) {
            NSUpdateDynamicServices()
        }
    }
}
