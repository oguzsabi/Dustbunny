import XCTest
@testable import DustbunnyCore

/// Which copy stays: the suggested one, the oldest or the newest.
final class CopyGroupTests: XCTestCase {
    private func u(_ p: String) -> URL { URL(fileURLWithPath: "/Users/me/" + p) }
    private func at(_ day: Double, added: Double? = nil, id: Int64? = nil) -> CopyInfo {
        CopyInfo(size: 10, created: Date(timeIntervalSince1970: day * 86_400),
                 added: added.map { Date(timeIntervalSince1970: $0 * 86_400) }, contentID: id)
    }

    func testOldestAndNewestGoByCreationThenByWhenItWasAdded() {
        let files = [u("a"), u("b"), u("c")]
        let byCreation = CopyGroup.duplicates(files, info: [at(5, added: 1), at(3, added: 9), at(4, added: 5)])
        XCTAssertEqual(byCreation.kept(by: .oldest), files[1])
        XCTAssertEqual(byCreation.kept(by: .newest), files[0])
        let copied = CopyGroup.duplicates(files, info: [at(1, added: 7), at(1, added: 2), at(1, added: 8)])
        XCTAssertTrue(copied.sameCreationDate)
        XCTAssertEqual(copied.kept(by: .oldest), files[1])
        XCTAssertEqual(copied.kept(by: .newest), files[2])
    }

    func testNoOldestWhenTheDatesDontTell() {
        let same = CopyGroup.duplicates([u("bb"), u("a")], info: [at(1, added: 1), at(1, added: 1)])
        XCTAssertNil(same.kept(by: .oldest))
        XCTAssertNil(same.kept(by: .newest))
        XCTAssertEqual(same.kept(by: .suggested), u("a"), "the shortest path")
        let unknown = CopyGroup.duplicates([u("a"), u("b")], info: [at(1), CopyInfo(size: 10)])
        XCTAssertNil(unknown.kept(by: .newest))
    }

    func testSuggestedDuplicateIsTheOneYouFiled() {
        func suggested(_ list: [(String, Double)]) -> URL {
            CopyGroup.duplicates(list.map { u($0.0) }, info: list.map { at($0.1) }).suggested
        }
        XCTAssertEqual(suggested([("Downloads/tax.pdf", 1), ("Documents/2025/tax.pdf", 5)]), u("Documents/2025/tax.pdf"))
        XCTAssertEqual(suggested([("Documents/a copy.pdf", 1), ("Documents/a.pdf", 5)]), u("Documents/a.pdf"))
        XCTAssertEqual(suggested([("Downloads/a (1).pdf", 1), ("Downloads/a.pdf", 5)]), u("Downloads/a.pdf"))
        XCTAssertEqual(suggested([("Desktop/a.pdf", 1), ("Documents/a copy 2.pdf", 5)]), u("Documents/a copy 2.pdf"))
        XCTAssertEqual(suggested([("Documents/new/a.pdf", 5), ("Documents/older/a.pdf", 1)]), u("Documents/older/a.pdf"))
        for name in ["Report (2024).pdf", "photocopy.pdf", "Copyright.txt"] { XCTAssertFalse(CopyGroup.hasCopyName(u(name)), name) }
        for name in ["x copy.pdf", "x copy 12.pdf", "x(1).pdf", "Copy of x.pdf"] { XCTAssertTrue(CopyGroup.hasCopyName(u(name)), name) }
    }

    func testSuggestedPhotoHasTheMostPixels() {
        func photo(_ size: Int64, _ w: Int, _ h: Int) -> CopyInfo { CopyInfo(size: size, width: w, height: h) }
        let files = [u("a.jpg"), u("b.jpg"), u("c.jpg")]
        XCTAssertEqual(CopyGroup.lookAlikes(files, info: [photo(900, 100, 100), photo(500, 400, 300), photo(100, 300, 200)]).suggested, files[1])
        XCTAssertEqual(CopyGroup.lookAlikes(files, info: [photo(5, 40, 30), photo(6, 40, 30), photo(9, 30, 40)]).suggested, files[2])
    }

    /// A clone of the copy that stays frees nothing, so what the others free depends on which one stays.
    func testWhatIsFreedFollowsTheCopyThatStays() {
        let files = [u("a"), u("b"), u("c")]
        let g = CopyGroup.duplicates(files, info: [at(1, id: 7), at(2, id: 7), at(3, id: 8)])
        XCTAssertEqual(g.bytes, [10, 0, 10])
        let other = g.keeping(files[2])
        XCTAssertEqual(other.bytes, [10, 0, 10])
        XCTAssertEqual(other.extraBytes, 10)
        XCTAssertEqual(g.keeping(files[1]).bytes, [0, 10, 10])
        XCTAssertEqual(other.suggested, files[0], "the mark stays where it was")
        let left = other.without({ $0 == files[0] }, identical: true)
        XCTAssertEqual(left?.suggested, files[1])
        XCTAssertEqual(left?.bytes, [10, 10])
        XCTAssertNil(left?.without({ $0 == files[1] }, identical: true))
    }

    /// On disk: a copy keeps its original's creation date, and a photo's size in pixels is read.
    func testRealFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("copies-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("s"), withIntermediateDirectories: true)
        let original = dir.appendingPathComponent("long name.bin"), copy = dir.appendingPathComponent("s/x.bin")
        try Data(repeating: 3, count: 2_000_000).write(to: original)
        Thread.sleep(forTimeInterval: 1.1)
        try fm.copyItem(at: original, to: copy)
        let g = try XCTUnwrap(DuplicateFinder.find(in: [dir]).first)
        XCTAssertEqual(g.kept(by: .newest)?.lastPathComponent, "x.bin")
        XCTAssertEqual(g.suggested.lastPathComponent, "long name.bin", "older, though its path isn't always the shorter one")

        let png = dir.appendingPathComponent("p.png")
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 12, height: 7, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let out = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(out))
        let info = CopyInfo.read(png, size: 1, photo: true)
        XCTAssertEqual([info.width, info.height], [12, 7])
    }

    /// "a copy.bin" comes first and, as a clone, frees nothing. The check before cleaning compared that many bytes,
    /// none, so an edited copy that stays looked unchanged.
    func testAnEditedKeptCopyIsNoticedWhenTheFirstCopyIsAClone() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("copies-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent("a.bin"), clone = dir.appendingPathComponent("a copy.bin")
        try Data(repeating: 3, count: 2_000_000).write(to: a)
        try fm.copyItem(at: a, to: clone)
        let g = try XCTUnwrap(DuplicateFinder.find(in: [dir]).first)
        try XCTSkipIf(g.bytes.first != 0, "the disk doesn't make clones")
        let picked = g.files.filter { $0 != g.suggested }
        XCTAssertFalse(DuplicateFinder.keptCopyChanged([g], picked: picked, identical: true))
        try Data(repeating: 4, count: 2_000_000).write(to: a)
        XCTAssertTrue(DuplicateFinder.keptCopyChanged([g], picked: picked, identical: true))
    }
}
