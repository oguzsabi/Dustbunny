import XCTest
@testable import DustbunnyCore

/// The Space Map and folder sizes read folders with `getattrlistbulk` on several threads. These tests hold them
/// to the results of the walkers they replaced (one `FileManager` enumerator on one thread), kept below as the
/// reference, on a folder with every kind of entry that has ever mattered.
final class FastWalkTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = SpaceMapScanner.realURL(fm.temporaryDirectory).appendingPathComponent("fastwalk-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for locked in ["locked", "a/b/locked-deep", "1/2/3/4/5/6/7/locked-deeper"] {
            _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(locked).path)
        }
        try? fm.removeItem(at: root)
    }

    @discardableResult
    func write(_ rel: String, _ bytes: Int, byte: UInt8 = 1) throws -> URL {
        let u = root.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: bytes).write(to: u)
        return u
    }

    func run(_ path: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "\(path) \(args)")
    }

    /// Every case the walkers must agree on.
    func plant() throws {
        try write("a/big.bin", 3_000_000)
        try write("a/small.txt", 1000)
        try write("a/.hidden", 5000)
        try write("a/b/c/d.bin", 2_000_000)
        try write("1/2/3/4/5/6/7/8/deep.bin", 2_500_000)
        try write("1/2/3/4/5/6/at-six.bin", 1_500_000)
        try write("1/2/3/4/5/6/7/at-seven.bin", 1_200_000)
        try write("1/2/3/4/5/6/7/small", 100)
        try write("Some.app/Contents/MacOS/bin", 1_100_000)
        try write("Some.app/Contents/Info.plist", 200)
        try write("unicodé/naïve file.txt", 4000)
        try fm.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        // Links: never followed, never counted.
        try fm.createSymbolicLink(at: root.appendingPathComponent("a/link-to-big"), withDestinationURL: root.appendingPathComponent("a/big.bin"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        // Hard links: Space Map counts each name, folder sizes count the file once.
        let shared = try write("hard/one.bin", 1_300_000)
        try fm.linkItem(at: shared, to: root.appendingPathComponent("hard/two.bin"))
        try fm.createDirectory(at: root.appendingPathComponent("hard/sub"), withIntermediateDirectories: true)
        try fm.linkItem(at: shared, to: root.appendingPathComponent("hard/sub/three.bin"))
        // A clone shares its data but is its own file.
        try run("/bin/cp", ["-c", shared.path, root.appendingPathComponent("hard/clone.bin").path])
        // Sparse: a big length, little on disk.
        let sparse = root.appendingPathComponent("sparse.bin")
        fm.createFile(atPath: sparse.path, contents: nil)
        let h = try FileHandle(forWritingTo: sparse)
        try h.seek(toOffset: 500_000_000)
        try h.write(contentsOf: Data([1]))
        try h.close()
        // Compressed by the file system, and a resource fork: the sizes must count every fork.
        // `ditto` keeps a file compressed, so copy two of macOS's own, a small and a big one. Neither keeps its data
        // in an extended attribute, the case where the sizes differed: `testEveryFileSizeMatchesFoundationOnInstalledApps`
        // covers that, on Macs with App Store apps.
        try fm.createDirectory(at: root.appendingPathComponent("compressed"), withIntermediateDirectories: true)
        for (name, source) in Self.compressedSamples {
            try run("/usr/bin/ditto", [source, root.appendingPathComponent("compressed/\(name)").path])
        }
        let forked = try write("forked.txt", 10)
        try run("/usr/bin/xattr", ["-w", "com.apple.ResourceFork", String(repeating: "r", count: 20_000), forked.path])
        // Folders that can't be read, at three depths.
        try write("locked/secret.bin", 10)
        try write("a/b/locked-deep/secret.bin", 10)
        try write("1/2/3/4/5/6/7/locked-deeper/secret.bin", 10)
        for locked in ["locked", "a/b/locked-deep", "1/2/3/4/5/6/7/locked-deeper"] {
            try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent(locked).path)
        }
        // Avoided, as Desktop and cloud folders are.
        try write("ask/private.bin", 2_000_000)
        try write("a/b/c/cloud/x.bin", 2_000_000)
        // Many entries, more than one getattrlistbulk buffer holds.
        for i in 0..<3000 { try write("many/f-\(i)-\(String(repeating: "n", count: 40))", 10) }
    }

    /// Files compressed by the file system on every Mac: macOS's manual pages.
    static let compressedSamples: [(String, String)] = {
        var small: String?, big: String?
        let dir = "/usr/share/man/man1"
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() {
            var st = stat()
            guard lstat(dir + "/" + name, &st) == 0, st.st_flags & UInt32(UF_COMPRESSED) != 0, st.st_mode & S_IFMT == S_IFREG else { continue }
            if small == nil && st.st_size < 3000 { small = dir + "/" + name }
            if big == nil && st.st_size > 200_000 { big = dir + "/" + name }
        }
        return [("small.1", small), ("big.1", big)].compactMap { n, p in p.map { (n, $0) } }
    }()

    var avoid: [String: SpaceMapScanner.SkipReason] {
        [root.path + "/ask": .asksFirst, root.path + "/a/b/c/cloud": .cloud]
    }

    func testTheSpaceMapMatchesTheReferenceWalkerNodeForNode() throws {
        try plant()
        for depth in [1, 2, 6] {
            let expected = ReferenceWalkers.spaceMap(root, maxDepth: depth, avoid: avoid)
            let tree = SpaceMapScanner.scan(root, maxDepth: depth, avoid: avoid)
            XCTAssertEqual(Snapshot(tree), expected, "maxDepth \(depth)")
            XCTAssertTrue(tree.incomplete)
        }
    }

    func testFolderSizesMatchTheReferenceWalker() throws {
        try plant()
        for rel in ["", "a", "hard", "compressed", "1", "Some.app", "many", "empty", "sparse.bin", "forked.txt"] {
            let url = rel.isEmpty ? root! : root.appendingPathComponent(rel)
            XCTAssertEqual(DiskSize.allocated(url), ReferenceWalkers.allocated(url), rel)
        }
        // A link is never followed.
        XCTAssertEqual(DiskSize.allocated(root.appendingPathComponent("loop")), 0)
    }

    func testSizesCountEveryForkAndCompressedFilesAsStored() throws {
        try plant()
        XCTAssertEqual(Self.compressedSamples.count, 2, "macOS's compressed manual pages")
        let compressed = Self.compressedSamples.map { root.appendingPathComponent("compressed/\($0.0)") }
        for url in compressed {
            var st = stat()
            XCTAssertEqual(lstat(url.path, &st), 0)
            XCTAssertNotEqual(st.st_flags & UInt32(UF_COMPRESSED), 0, "\(url.lastPathComponent) stays compressed")
        }
        let forked = root.appendingPathComponent("forked.txt")
        for url in compressed + [forked, root.appendingPathComponent("sparse.bin")] {
            let v = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
            XCTAssertEqual(DiskSize.allocated(url), Int64(v.totalFileAllocatedSize!), url.lastPathComponent)
            var seen: Int64?
            _ = DirReader.read(url.deletingLastPathComponent().path) { e in
                if e.nameString == url.lastPathComponent { seen = e.allocated }
            }
            XCTAssertEqual(seen, Int64(v.totalFileAllocatedSize!), "bulk read of \(url.lastPathComponent)")
        }
    }

    /// File by file, on installed apps (read-only): App Store apps hold small compressed files whose data sits in an
    /// extended attribute, where `ATTR_FILE_ALLOCSIZE` says 4 KB and `totalFileAllocatedSize` says 0.
    func testEveryFileSizeMatchesFoundationOnInstalledApps() throws {
        let apps = ((try? fm.contentsOfDirectory(atPath: "/Applications")) ?? []).sorted()
            .map { "/Applications/" + $0 }
            .filter { fm.fileExists(atPath: $0 + "/Contents/_MASReceipt") }
        try XCTSkipIf(apps.isEmpty, "no App Store apps on this Mac")
        var checked = 0, mismatches: [String] = []
        for app in apps {
            var inApp = 0  // a few thousand files of each app is plenty
            WorkPool<String>.run([app], width: 1) { dir, more in
                guard inApp < 3000 else { return }
                _ = DirReader.read(dir) { e in
                    let path = DirReader.join(dir, e.name)
                    switch e.kind {
                    case .directory: if !e.isMountPoint { more.append(path) }
                    case .file:
                        checked += 1
                        inApp += 1
                        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
                        let expected = Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
                        if v != nil && expected != e.allocated { mismatches.append("\(path): \(e.allocated) vs \(expected)") }
                    default: break
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 0)
        XCTAssertEqual(mismatches.prefix(5), [], "\(mismatches.count) of \(checked) files")
    }

    func testHardLinksCountOnceInFolderSizesAndPerNameInTheSpaceMap() throws {
        let one = try write("h/one.bin", 1_300_000)
        try fm.createDirectory(at: root.appendingPathComponent("h/x"), withIntermediateDirectories: true)
        try fm.linkItem(at: one, to: root.appendingPathComponent("h/x/two.bin"))
        let size = DiskSize.allocated(one)
        XCTAssertEqual(DiskSize.allocated(root.appendingPathComponent("h")), size)
        XCTAssertEqual(SpaceMapScanner.scan(root).bytes, 2 * size)
    }

    func testDuplicateCandidatesMatchTheReferenceListing() throws {
        try plant()
        // What the Duplicates listing decides on its own: hidden items, packages, media libraries, extensions.
        try write("d/.hidden-big.bin", 1_500_000)
        let flagged = try write("d/flagged-hidden.bin", 1_500_000)
        try run("/usr/bin/chflags", ["hidden", flagged.path])
        try write("d/.dotdir/inside.bin", 1_500_000)
        try write("d/Notes.rtfd/TXT.rtf", 1_500_000)
        try write("d/Thing.bundle/Contents/big.bin", 1_500_000)
        try write("d/Library.photoslibrary/originals/a.bin", 1_500_000)
        try write("d/Movie.fcpbundle/a.bin", 1_500_000)
        try write("d/lodash.merge/index.bin", 1_500_000)
        try write("d/some.folder.v2/data.bin", 1_500_000)
        try write("d/clip.mov", 1_500_000)
        let bundled = try write("d/BundleBit/inner.bin", 1_500_000)
        var info = [UInt8](repeating: 0, count: 32)
        info[8] = 0x20  // kHasBundle, big-endian frFlags
        let set = info.withUnsafeBytes { setxattr(bundled.deletingLastPathComponent().path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
        XCTAssertEqual(set, 0)
        // Hard links far apart: the one listed first is the one kept.
        let first = try write("d/z/first.bin", 1_700_000)
        try fm.createDirectory(at: root.appendingPathComponent("d/a/b"), withIntermediateDirectories: true)
        try fm.linkItem(at: first, to: root.appendingPathComponent("d/a/b/second.bin"))
        try fm.linkItem(at: first, to: root.appendingPathComponent("d/m.bin"))
        // A folder reached through a link, picked as a root.
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-root"), withDestinationURL: root.appendingPathComponent("a"))

        for roots in [[root!], [root.appendingPathComponent("d"), root.appendingPathComponent("hard")],
                      [root.appendingPathComponent("link-root")], [root.appendingPathComponent("Some.app")],
                      [root.appendingPathComponent("nothing-here")]] {
            for minBytes: Int64 in [1, 1_000_000] {
                let expected = ReferenceWalkers.duplicateCandidates(in: roots, minBytes: minBytes)
                let found = try XCTUnwrap(DuplicateFinder.candidates(in: roots, minBytes: minBytes, progress: { _ in }))
                XCTAssertEqual(found.mapValues { $0.map(\.path) }, expected, "\(roots.map(\.lastPathComponent)) min \(minBytes)")
            }
        }
    }

    /// Xcode mounts a phone's files in ~/Library/Developer/CoreDevice: neither walker counts another volume.
    func testAVolumeMountedInsideIsNotCounted() throws {
        try write("disk/outside.bin", 1_000_000)
        let image = root.appendingPathComponent("v.dmg").path
        let mount = root.appendingPathComponent("disk/mounted")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "8m", "-fs", "APFS", "-volname", "DustbunnyTest", image])
        try run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image])
        defer { try? run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path]) }
        try Data(repeating: 1, count: 3_000_000).write(to: mount.appendingPathComponent("inside.bin"))
        let disk = root.appendingPathComponent("disk")
        XCTAssertEqual(DiskSize.allocated(disk), ReferenceWalkers.allocated(disk))
        XCTAssertLessThan(DiskSize.allocated(disk), 2_000_000)
        XCTAssertEqual(Snapshot(SpaceMapScanner.scan(disk)), ReferenceWalkers.spaceMap(disk, maxDepth: 6, avoid: [:]))
    }

    func testAnAvoidedFolderIsNeverOpened() throws {
        try write("ask/private.bin", 2_000_000)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent("ask").path)
        defer { _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("ask").path) }
        let tree = SpaceMapScanner.scan(root, avoid: [root.path + "/ask": .asksFirst])
        let ask = tree.folders.first { $0.name == "ask" }
        XCTAssertEqual(ask?.skipped, .asksFirst)
        XCTAssertEqual(ask?.bytes, 0)
        XCTAssertTrue(tree.incomplete)
    }

    func testAnUnreadableRootIsIncompleteAndEmpty() throws {
        let locked = root.appendingPathComponent("locked")
        try write("locked/a.bin", 10)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let tree = SpaceMapScanner.scan(locked)
        XCTAssertTrue(tree.incomplete)
        XCTAssertEqual(tree.bytes, 0)
        XCTAssertEqual(DiskSize.allocated(locked), 0)
    }

    func testACancelledScanStopsEarly() async throws {
        for i in 0..<200 { try write("d\(i)/e/f.bin", 10) }
        let task = Task.detached { [root] () -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            let items = Locked(0)
            _ = SpaceMapScanner.scan(root!) { p in items.mutate { $0 = p.items } }
            return items.value
        }
        let items = await task.value
        XCTAssertLessThan(items, 200 * 3)
    }

    func testProgressIsReportedOnTheCallingThreadAndEndsWithTheTotal() throws {
        for i in 0..<50 { try write("d\(i)/f.bin", 10) }
        let calls = Locked<[SpaceMapProgress]>([])
        let caller = pthread_mach_thread_np(pthread_self())
        let tree = SpaceMapScanner.scan(root) { p in
            XCTAssertEqual(pthread_mach_thread_np(pthread_self()), caller)
            calls.mutate { $0.append(p) }
        }
        let last = try XCTUnwrap(calls.value.last)
        XCTAssertEqual(last.bytes, tree.bytes)
        XCTAssertEqual(last.items, 100)
    }

    /// Smart Scan runs its rules side by side on Swift concurrency's threads, each measuring folders. A walk that
    /// waited for its helper threads to start hung there: Dispatch held them back while those threads were blocked.
    func testManyWalksAtOnceFromSwiftConcurrencyFinish() throws {
        for i in 0..<30 { try write("p/d\(i)/e/f.bin", 4096) }
        let folder = root.appendingPathComponent("p")
        let expected = ReferenceWalkers.allocated(folder)
        let done = expectation(description: "every walk finished")
        let sizes = Locked<[Int64]>([])
        Task.detached {
            await withTaskGroup(of: Int64.self) { group in
                for _ in 0..<64 { group.addTask { DiskSize.allocated(folder) } }
                for await size in group { sizes.mutate { $0.append(size) } }
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        XCTAssertEqual(sizes.value, Array(repeating: expected, count: 64))
    }

    func testHelpersStayWithinTheCoresAndLeaveWhenIdle() throws {
        let helpers = Helpers(limit: 3, linger: 0.2)
        helpers.enter()  // a walk's own thread
        let release = DispatchSemaphore(value: 0)
        let ran = Locked(0)
        let given = helpers.help(5, qos: .utility) { ran.mutate { $0 += 1 }; release.wait() }
        XCTAssertEqual(given, 2, "three cores, one taken by the walk itself")
        XCTAssertEqual(helpers.help(1, qos: .utility) {}, 0, "none left while those run")
        release.signal(); release.signal()
        helpers.leave()
        let deadline = Date().addingTimeInterval(5)
        while helpers.threadCount > 0 && Date() < deadline { usleep(20_000) }
        XCTAssertEqual(ran.value, 2)
        XCTAssertEqual(helpers.threadCount, 0, "idle helpers exit")
    }

    func testWalksInsideSmartScanUseOneThreadEach() {
        XCTAssertGreaterThan(WorkPool<String>.defaultWidth, 1)
        Walks.$sideBySide.withValue(true) { XCTAssertEqual(WorkPool<String>.defaultWidth, 1) }
    }

    /// Review: a folder is opened by its path after its parent was listed. If a folder above is swapped for a link
    /// in between, the path leads somewhere else (perhaps a folder the walk avoids): the walk reads nothing there.
    /// A root reached through a link still walks, and firmlinks (`/Users` on the system volume) still lead on.
    func testAFolderSwappedForALinkAfterListingIsNotRead() throws {
        let p = root.appendingPathComponent("p"), elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: p.appendingPathComponent("x"), withIntermediateDirectories: true)
        try fm.createDirectory(at: elsewhere.appendingPathComponent("x"), withIntermediateDirectories: true)
        try Data(count: 10_000).write(to: elsewhere.appendingPathComponent("x/secret"))
        XCTAssertTrue(DirReader.pathHasNoLinks(root.path))
        XCTAssertTrue(DirReader.read(p.appendingPathComponent("x").path, noLinks: true) { _ in })
        try fm.moveItem(at: p, to: root.appendingPathComponent("moved"))
        try fm.createSymbolicLink(at: p, withDestinationURL: elsewhere)
        var seen: [String] = []
        XCTAssertFalse(DirReader.read(p.appendingPathComponent("x").path, noLinks: true) { seen.append($0.nameString) })
        XCTAssertEqual(seen, [])

        // Picked through a link: walked as before.
        let viaLink = p.appendingPathComponent("x")
        XCTAssertFalse(DirReader.pathHasNoLinks(viaLink.path))
        XCTAssertEqual(DiskSize.allocated(viaLink), DiskSize.allocated(elsewhere.appendingPathComponent("x")))
        XCTAssertGreaterThan(DiskSize.allocated(viaLink), 0)
        // Firmlinks aren't links.
        for firm in ["/Users", "/Applications"] where fm.fileExists(atPath: firm) {
            XCTAssertTrue(DirReader.pathHasNoLinks(firm), firm)
        }
        XCTAssertFalse(DirReader.pathHasNoLinks("/tmp"))
    }

    /// Review: two walks asking for helpers at the same moment each get their own threads. Before, a helper woken
    /// for the first walk still counted as idle for the second, whose jobs then waited for a thread to come free:
    /// four jobs that need each other at once never met.
    func testTwoWalksAskingAtOnceEachGetTheirHelpers() {
        let helpers = Helpers(limit: 8, linger: 30)
        let warm = DispatchGroup()
        for _ in 0..<2 { warm.enter() }
        XCTAssertEqual(helpers.help(2, qos: .userInitiated) { warm.leave() }, 2)
        XCTAssertEqual(warm.wait(timeout: .now() + 5), .success)
        Thread.sleep(forTimeInterval: 0.2)  // both helpers idle again
        let met = DispatchGroup(), arrived = DispatchSemaphore(value: 0), go = DispatchSemaphore(value: 0)
        for _ in 0..<4 { met.enter() }
        let job = {
            arrived.signal()
            _ = go.wait(timeout: .now() + 3)
            met.leave()
        }
        XCTAssertEqual(helpers.help(2, qos: .userInitiated, job), 2)
        XCTAssertEqual(helpers.help(2, qos: .userInitiated, job), 2)
        var together = 0
        for _ in 0..<4 where arrived.wait(timeout: .now() + 3) == .success { together += 1 }
        for _ in 0..<4 { go.signal() }
        XCTAssertEqual(together, 4, "all four jobs running at once")
        XCTAssertEqual(met.wait(timeout: .now() + 10), .success)
    }

    /// Listing through `URL` leaves Foundation objects in the thread's autorelease pool until it drains. Smart Scan
    /// held about 40 MB of them until the end (69 MB peak, 31 MB with these pools): each rule, and each folder of
    /// the walks that list many, drains its own. A source check: memory use can't be measured reliably in a test.
    func testScanWalksDrainWhatTheyList() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/DustbunnyCore")
        let scanner = try String(contentsOf: sources.appendingPathComponent("Scanner.swift"), encoding: .utf8)
        XCTAssertTrue(scanner.contains("autoreleasepool { self.run(rule) }"), "each rule")
        XCTAssertTrue(scanner.contains("let subfolders: [URL] = autoreleasepool {"), "project folders")
        XCTAssertEqual(scanner.components(separatedBy: "while let url = e.nextObject() as? URL { autoreleasepool {").count - 1, 2,
                       "large files and mail attachments")
        let disk = try String(contentsOf: sources.appendingPathComponent("DiskSize.swift"), encoding: .utf8)
        XCTAssertTrue(disk.contains("func visit(_ u: URL, _ level: Int) { autoreleasepool {"), "last change in a project")
        let walk = try String(contentsOf: sources.appendingPathComponent("FastWalk.swift"), encoding: .utf8)
        XCTAssertTrue(walk.contains("autoreleasepool { work(job, &more) }"), "helper threads outlive a walk")
    }

    /// The pool never holds more folders open than it has threads, so a GUI app's 256 descriptors are plenty.
    func testTheWalkHoldsFewFoldersOpen() throws {
        for i in 0..<40 { try write("w\(i)/x/y/z.bin", 10) }
        let most = Locked(0)
        let open = Locked(0)
        WorkPool<String>.run([root.path], width: 4) { dir, more in
            open.mutate { $0 += 1 }
            most.mutate { $0 = max($0, open.value) }
            _ = DirReader.read(dir) { e in if e.kind == .directory { more.append(DirReader.join(dir, e.name)) } }
            open.mutate { $0 -= 1 }
        }
        XCTAssertLessThanOrEqual(most.value, 4)
    }
}

/// `DirReader.parse` on entries built by hand, laid out as getattrlistbulk(2) lays them out.
final class DirEntryParseTests: XCTestCase {
    typealias R = DirReader

    /// A file entry: returned set, [error], name reference, device, type, Finder info, flags, file ID, link count,
    /// data length, data and resource allocation, then the name.
    func entry(name: String = "a.bin", nameBytes: [UInt8]? = nil, error: UInt32? = nil, withFileID: Bool = true,
               nameOffsetShift: Int32 = 0, cut: Int = 0) -> [UInt8] {
        let nameBytes = nameBytes ?? Array(name.utf8)
        var b: [UInt8] = []
        func put<T>(_ v: T) { withUnsafeBytes(of: v) { b += $0 } }
        var common = R.cmnReturnedAttrs | R.cmnName | R.cmnDevID | R.cmnObjType | R.cmnFinderInfo | R.cmnFlags
        if withFileID { common |= R.cmnFileID }
        if error != nil { common |= R.cmnError }
        put(UInt32(0))  // length, set below
        put(common); put(UInt32(0)); put(UInt32(0))
        put(R.fileLinkCount | R.fileDataLength | R.fileDataAllocSize | R.fileRsrcAllocSize); put(UInt32(0))
        if let error { put(error) }
        let reference = b.count
        put(Int32(0)); put(UInt32(nameBytes.count + 1))
        put(Int32(7))                           // device
        put(UInt32(1))                          // VREG
        b += [UInt8](repeating: 0, count: 32)   // Finder info
        put(UInt32(UF_HIDDEN))                  // flags
        if withFileID { put(UInt64(42)) }       // file ID
        put(UInt32(2))                          // link count
        put(Int64(5000))                        // data length
        put(Int64(8192)); put(Int64(4096))      // data and resource allocation
        let nameAt = b.count
        b += nameBytes + [0]
        let offset = Int32(nameAt - reference) + nameOffsetShift
        withUnsafeBytes(of: offset) { b.replaceSubrange(reference..<reference + 4, with: $0) }
        b = Array(b.dropLast(cut))
        withUnsafeBytes(of: UInt32(b.count)) { b.replaceSubrange(0..<4, with: $0) }
        return b
    }

    func parse(_ bytes: [UInt8]) -> (name: String, e: DirEntry)? {
        bytes.withUnsafeBytes { raw in
            R.parse(raw.baseAddress!, length: raw.count).map { ($0.nameString, $0) }
        }
    }

    func testAWellFormedEntry() throws {
        let (name, e) = try XCTUnwrap(parse(entry()))
        XCTAssertEqual(name, "a.bin")
        XCTAssertEqual(e.kind, .file)
        XCTAssertEqual(e.allocated, 8192 + 4096)
        XCTAssertEqual(e.length, 5000)
        XCTAssertEqual(e.linkCount, 2)
        XCTAssertEqual(e.fileID, 42)
        XCTAssertEqual(e.device, 7)
        XCTAssertTrue(e.isHidden)
    }

    /// The error word sits right after the returned set; read anywhere else, its bytes become the name's offset.
    func testAnEntryWithAnErrorIsSkipped() throws {
        XCTAssertNil(parse(entry(error: UInt32(EACCES))))
        let (name, e) = try XCTUnwrap(parse(entry(error: 0)))
        XCTAssertEqual(name, "a.bin")
        XCTAssertEqual(e.fileID, 42)
    }

    func testANameOutsideTheEntryIsRefused() {
        XCTAssertNil(parse(entry(nameOffsetShift: 4096)))
        XCTAssertNil(parse(entry(nameOffsetShift: -200)))
    }

    /// Review: a name is only joined onto a path if a path can hold it. A network or third-party volume could send
    /// "..", a "/", or bytes that aren't UTF-8 (two such names would read as one path, a pick then naming the other).
    func testNamesNoPathCanHoldAreRefused() {
        for bad: [UInt8] in [Array("..".utf8), Array(".".utf8), Array("a/b".utf8), [0x61, 0x00, 0x62], [0x61, 0xFF],
                             [0xC3], [0xED, 0xA0, 0x80]] {
            XCTAssertNil(parse(entry(nameBytes: bad)), "\(bad)")
        }
        for good in ["...", ".a", "..a", "é", "日本", "a b", "🐰"] {
            XCTAssertEqual(parse(entry(name: good))?.name, good)
        }
    }

    /// A volume that doesn't give file numbers in bulk leaves the file ID out; it reads as 0, which Duplicates
    /// then asks `lstat` for instead of taking every such file for the same one.
    func testAMissingFileIDReadsAsZero() throws {
        let (name, e) = try XCTUnwrap(parse(entry(withFileID: false)))
        XCTAssertEqual(name, "a.bin")
        XCTAssertEqual(e.fileID, 0)
        XCTAssertEqual(e.linkCount, 2)
        XCTAssertEqual(e.allocated, 8192 + 4096)
    }

    /// Review: an entry left out makes the folder read in part (the Space Map then marks it incomplete), and the
    /// entries around it still count. A buffer that doesn't hold together stops the read.
    func testAnEntryLeftOutMakesTheFolderPartial() {
        func run(_ parts: [[UInt8]], count: Int? = nil) -> (Bool?, [String]) {
            let bytes = parts.flatMap { $0 }
            var names: [String] = []
            let r = bytes.withUnsafeBytes { raw in
                R.entries(raw.baseAddress!, size: raw.count, count: count ?? parts.count) { names.append($0.nameString) }
            }
            return (r, names)
        }
        XCTAssertEqual(run([entry(name: "a"), entry(name: "b")]).0, true)
        let (partial, names) = run([entry(name: "a"), entry(name: "x", error: UInt32(EACCES)), entry(name: "b")])
        XCTAssertEqual(partial, false)
        XCTAssertEqual(names, ["a", "b"])
        XCTAssertEqual(run([entry(name: "a"), entry(nameBytes: Array("..".utf8))]).0, false)
        XCTAssertNil(run([entry(name: "a")], count: 2).0)  // says two, holds one
    }

    func testACutShortEntryIsRefused() {
        XCTAssertNil(parse(entry(cut: 3)))  // the name runs past the end
        let whole = entry()
        for cut in stride(from: 8, to: whole.count - 4, by: 8) {
            XCTAssertNil(parse(Array(whole.prefix(cut))), "cut at \(cut)")
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&v); lock.unlock() }
}

/// A Space Map tree as plain values, children in the order they were added.
struct Snapshot: Equatable, CustomStringConvertible {
    var path: String
    var bytes: Int64
    var looseBytes: Int64
    var looseCount: Int
    var incomplete: Bool
    var notExpanded: Bool
    var skipped: SpaceMapScanner.SkipReason?
    var folders: [Snapshot]
    var files: [String: Int64]

    init(path: String, bytes: Int64 = 0, looseBytes: Int64 = 0, looseCount: Int = 0, incomplete: Bool = false,
         notExpanded: Bool = false, skipped: SpaceMapScanner.SkipReason? = nil, folders: [Snapshot] = [], files: [String: Int64] = [:]) {
        self.path = path; self.bytes = bytes; self.looseBytes = looseBytes; self.looseCount = looseCount
        self.incomplete = incomplete; self.notExpanded = notExpanded; self.skipped = skipped
        self.folders = folders; self.files = files
    }

    init(_ n: SpaceNode) {
        self.init(path: n.url.path, bytes: n.bytes, looseBytes: n.looseBytes, looseCount: n.looseCount,
                  incomplete: n.incomplete, notExpanded: n.notExpanded, skipped: n.skipped,
                  folders: n.folders.map(Snapshot.init), files: Dictionary(uniqueKeysWithValues: n.files.map { ($0.url.path, $0.bytes) }))
        for f in n.folders { XCTAssertTrue(f.parent === n, "parent of \(f.url.path)") }
        for f in n.files { XCTAssertTrue(f.parent === n, "parent of \(f.url.path)") }
    }

    var description: String { lines(0).joined(separator: "\n") }
    private func lines(_ indent: Int) -> [String] {
        let pad = String(repeating: "  ", count: indent)
        return ["\(pad)\(path) \(bytes) loose \(looseBytes)/\(looseCount)\(incomplete ? " incomplete" : "")\(notExpanded ? " notExpanded" : "") \(skipped.map { "\($0)" } ?? "") files \(files)"]
            + folders.flatMap { $0.lines(indent + 1) }
    }
}

/// The walkers `DirReader` replaced, as they were, building plain values.
enum ReferenceWalkers {
    static func duplicateCandidates(in roots: [URL], minBytes: Int64) -> [Int64: [String]] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey,
                                      .ubiquitousItemDownloadingStatusKey, .isUbiquitousItemKey]
        var bySize: [Int64: [String]] = [:]
        var seenInodes = Set<String>()
        for root in roots {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                         errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                if DuplicateFinder.skipExtensions.contains(url.pathExtension.lowercased()) { e.skipDescendants(); continue }
                guard let v = try? url.resourceValues(forKeys: Set(keys)),
                      v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                if v.isUbiquitousItem == true && v.ubiquitousItemDownloadingStatus != .current { continue }
                let size = Int64(v.fileSize ?? 0)
                guard size >= minBytes else { continue }
                var st = stat()
                guard lstat(url.path, &st) == 0 else { continue }
                guard seenInodes.insert("\(st.st_dev):\(st.st_ino)").inserted else { continue }
                bySize[size, default: []].append(url.path)
            }
        }
        return bySize
    }

    static func allocated(_ url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                         .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .linkCountKey, .fileResourceIdentifierKey]
        guard let rv = try? url.resourceValues(forKeys: keys) else { return 0 }
        if rv.isSymbolicLink == true { return 0 }
        if rv.isDirectory != true { return Int64(rv.totalFileAllocatedSize ?? rv.fileAllocatedSize ?? 0) }
        var total: Int64 = 0
        var linked = Set<String>()
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [],
                                                     errorHandler: { _, _ in true }) else { return 0 }
        while let f = e.nextObject() as? URL {
            guard let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
            if (v.linkCount ?? 1) > 1, let id = v.fileResourceIdentifier {
                guard linked.insert(String(describing: id)).inserted else { continue }
            }
            total += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        return total
    }

    final class Node {
        var s: Snapshot
        var folders: [Node] = []
        init(_ path: String) { s = Snapshot(path: path) }
        func total() -> Int64 {
            s.bytes = s.looseBytes + s.files.values.reduce(0, +) + folders.reduce(0) { $0 + $1.total() }
            if folders.contains(where: \.s.incomplete) { s.incomplete = true }
            return s.bytes
        }
        func snapshot() -> Snapshot { var x = s; x.folders = folders.map { $0.snapshot() }; return x }
    }

    static func spaceMap(_ root: URL, maxDepth: Int, avoid: [String: SpaceMapScanner.SkipReason]) -> Snapshot {
        let root = SpaceMapScanner.realURL(root)
        let rootNode = Node(root.path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isVolumeKey, .isPackageKey,
                                      .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var failed: [URL] = []
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                               errorHandler: { url, _ in failed.append(url); return true })!
        var stack: [Node] = [rootNode]
        while let url = e.nextObject() as? URL {
            let level = e.level
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isSymbolicLink == true { continue }
            if v.isDirectory == true {
                let path = url.path
                if SpaceMapScanner.skipped.contains(path) || v.isVolume == true { e.skipDescendants(); continue }
                if let reason = avoid[path] {
                    e.skipDescendants()
                    failed.append(url)
                    if level <= maxDepth {
                        let node = Node(path)
                        node.s.skipped = reason
                        node.s.notExpanded = true
                        stack[level - 1].folders.append(node)
                    }
                    continue
                }
                let readable: Bool = { guard let d = opendir(path) else { return false }; closedir(d); return true }()
                if !readable { failed.append(url) }
                if level <= maxDepth {
                    let node = Node(path)
                    stack[level - 1].folders.append(node)
                    if stack.count > level { stack.removeSubrange(level...) }
                    stack.append(node)
                    if level == maxDepth { node.s.notExpanded = true }
                }
                continue
            }
            let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            let parent = stack[min(level - 1, maxDepth, stack.count - 1)]
            if level - 1 <= maxDepth && size >= SpaceMapScanner.listFileBytes {
                parent.s.files[url.path] = size
            } else {
                parent.s.looseBytes += size
                parent.s.looseCount += 1
            }
        }
        for url in failed {
            let path = url.path
            var node = rootNode
            node.s.incomplete = true
            while let next = node.folders.first(where: { path == $0.s.path || path.hasPrefix($0.s.path + "/") }) {
                next.s.incomplete = true
                node = next
            }
        }
        _ = rootNode.total()
        return rootNode.snapshot()
    }
}
