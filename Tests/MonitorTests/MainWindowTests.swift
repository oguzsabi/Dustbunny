import XCTest
import SwiftUI
@testable import DustbunnyCore
@testable import Dustbunny

/// The main window itself, drawn while its screens change. `NavigationTests` checks where Back leads; a view that
/// can't be drawn on the way there only shows here. In a window that is never shown.
@MainActor
final class MainWindowTests: XCTestCase {
    private var root: URL!
    private var model: AppModel!
    private var window: NSWindow!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MainWindowTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let access = SystemAccess(system: .init(read: { .init(fullDiskAccess: false) }, fullDiskAccess: { false }, setLogin: { _ in },
                                                askNotifications: {}, askFinder: {}, guide: { _ in }, onPermissionChange: { _ in }))
        model = AppModel(store: HistoryStore(directory: root.appendingPathComponent("history")), access: access)
        model.showWelcome = false
        // As after a scan, with nothing left to read from the disk.
        model.phase = .scanned
        model.uninstaller.loaded = true
        model.uninstaller.measured = true
    }

    override func tearDown() async throws {
        window?.contentView = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func show(_ view: some View) {
        let host = NSHostingView(rootView: view.environment(model).frame(width: 1080, height: 780))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 780), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        draw()
    }

    /// Lets SwiftUI make the views again. Without a picture of them, which takes a second each.
    private func draw() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    /// 2.7.2 and before crashed on Back to the first screen: SwiftUI can draw the bar once more before taking it away,
    /// and with one screen left there is none before it.
    func testTheBackBarCanBeDrawnWithNothingToGoBackTo() {
        model.go(.area(.junk))
        show(BackBar())
        model.back()
        draw()
        XCTAssertEqual(model.trail.screens, [.home])
    }

    /// Maintenance, Login Items and Tips read the Mac's own state when they open, and tests stay away from the real one:
    /// they're only opened when the home folder is made up (`CFFIXED_USER_HOME=<empty folder>`).
    private var screens: [Screen] {
        let real = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) }
        return Screen.all.filter { $0 != .home && (AppModel.home.path != real || ![.maintenance, .loginItems, .tips].contains($0)) }
    }

    private func fill() throws {
        let files = try (0..<4).map { i -> URL in
            let file = root.appendingPathComponent("folder \(i % 2)/file \(i)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 20_000).write(to: file)
            return file
        }
        let finds = Area.allCases.flatMap { area in
            files.map { Finding(ruleID: "made-up", area: area, url: root.appendingPathComponent("\(area.rawValue)/\($0.lastPathComponent)"),
                                title: $0.lastPathComponent, detail: "made up", bytes: 20_000, safety: .safe) }
        }
        model.findings = finds.filter { $0.area.inSmartScan }
        model.extra = finds.filter { !$0.area.inSmartScan }
        model.selected = Set(finds.map(\.id))
        for copies in [model.duplicates, model.similar] {
            copies.groups = [CopyGroup(files: Array(files[..<2]), bytes: [20_000, 20_000], keeper: files[0]),
                             CopyGroup(files: Array(files[2...]), bytes: [20_000, 20_000], keeper: files[2])]
            copies.scanned = true
        }
        model.uninstaller.apps = (0..<3).map {
            InstalledApp(url: root.appendingPathComponent("App \($0).app"), name: "App \($0)", bundleID: "com.example.\($0)", version: nil)
        }
        for a in model.uninstaller.apps { model.uninstaller.sizes[a.id] = 1; model.uninstaller.traces[a.id] = [] }
        model.history = [CleanupSession(id: UUID(), date: Date(), records: files.map {
            TrashRecord(title: $0.lastPathComponent, originalPath: $0.path, trashedPath: nil, bytes: 20_000)
        }, failures: [], restored: false)]
        let map = SpaceMapScanner.scan(root) { _ in }
        model.spaceMap.root = map
        model.spaceMap.current = map.folders.first
    }

    private func empty() {
        model.findings = []; model.extra = []; model.selected = []
        model.duplicates.groups = []; model.similar.groups = []
        model.uninstaller.apps = []
        model.history = []
        model.spaceMap.root = nil; model.spaceMap.current = nil
    }

    /// Asked by the maintainer after the crash on Back: every screen, with things on it and with nothing.
    func testEveryScreenOpensAndLeadsBack() throws {
        show(RootView())
        for filled in [true, false] {
            if filled { try fill() } else { empty() }
            for screen in screens {
                model.open(.home); draw()
                model.go(screen); draw()
                model.back(); draw()
                XCTAssertEqual(model.trail.screens, [.home], screen.id)
            }
        }
    }

    /// Through Tools, with the breadcrumb, to its first and middle step, and from the sidebar in between.
    func testBreadcrumbsLeadBackFromEveryScreen() throws {
        try fill()
        show(RootView())
        for screen in screens where screen != .tools {
            for step in 0...1 {
                model.open(.history); draw()
                model.go(.tools); draw()
                model.go(screen); draw()
                model.back(to: step); draw()
                XCTAssertEqual(model.trail.screens, screen == .history ? [.history] : Array([Screen.history, .tools][...step]), screen.id)
            }
            model.go(screen); draw()
            model.open(.home); draw()
        }
    }

    /// What's on a screen can go while it's on show, as after a clean-up or a new scan.
    func testEveryScreenCanLoseWhatItShows() throws {
        show(RootView())
        for screen in screens {
            try fill()
            model.open(screen); draw()
            empty(); draw()
            XCTAssertEqual(model.screen, screen)
        }
    }
}
