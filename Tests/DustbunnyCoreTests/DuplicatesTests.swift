import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import DustbunnyCore

final class DuplicatesTests: XCTestCase {
    var root: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("dustbunny-dupes-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    func write(_ rel: String, _ data: Data) throws -> URL {
        let u = root.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
        return u
    }

    func random(_ n: Int, seed: UInt8) -> Data {
        var d = Data(count: n)
        for i in stride(from: 0, to: n, by: 4096) { d[i] = UInt8(truncatingIfNeeded: i / 4096) &+ seed }
        return d
    }

    func testFindsExactCopiesOnly() throws {
        let a = random(2_000_000, seed: 1)
        let x = try write("a/one.bin", a)
        let y = try write("b/copy.bin", a)
        var differentTail = a
        differentTail[1_999_999] = 7                         // same size, same head, different end
        _ = try write("c/almost.bin", differentTail)
        _ = try write("d/small.bin", Data(count: 100))        // under the size limit
        _ = try write("d/small2.bin", Data(count: 100))
        let groups = DuplicateFinder.find(in: [root])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups[0].files.map(\.lastPathComponent)), [x.lastPathComponent, y.lastPathComponent])
        XCTAssertEqual(groups[0].extraBytes, 2_000_000)
    }

    func testHardLinksAreNotDuplicates() throws {
        let x = try write("a/one.bin", random(2_000_000, seed: 3))
        try fm.linkItem(at: x, to: root.appendingPathComponent("a/link.bin"))
        XCTAssertTrue(DuplicateFinder.find(in: [root]).isEmpty)
    }

    func testSkipsInsidePackages() throws {
        let d = random(2_000_000, seed: 4)
        _ = try write("Thing.app/Contents/blob", d)
        _ = try write("blob", d)
        XCTAssertTrue(DuplicateFinder.find(in: [root]).isEmpty)
    }

    func testNeverAllCopies() throws {
        let g = DuplicateGroup(files: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")], bytes: 1)
        XCTAssertFalse(DuplicateFinder.wouldRemoveEveryCopy([g], picked: ["/a"]))
        XCTAssertTrue(DuplicateFinder.wouldRemoveEveryCopy([g], picked: ["/a", "/b"]))
    }

    // MARK: similar images

    func image(_ draw: (CGContext) -> Void, to rel: String, type: UTType) throws -> URL {
        let ctx = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(ctx)
        let u = root.appendingPathComponent(rel)
        try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dest = CGImageDestinationCreateWithURL(u as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return u
    }

    func scene(_ ctx: CGContext, shift: CGFloat) {
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        ctx.setFillColor(CGColor(red: 0.95, green: 0.8, blue: 0.1, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 60 + shift, y: 120, width: 120, height: 120))
        ctx.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 80))
        for i in 0..<40 { ctx.fill(CGRect(x: CGFloat(i * 10) + shift, y: 80, width: 4, height: CGFloat(10 + i % 7 * 4))) }
    }

    func testSimilarImagesGroupsLookAlikes() throws {
        let a = try image({ self.scene($0, shift: 0) }, to: "p/a.png", type: .png)
        let b = try image({ self.scene($0, shift: 4) }, to: "p/b.jpg", type: .jpeg)
        _ = try image({ ctx in
            for x in 0..<20 { for y in 0..<15 where (x + y) % 2 == 0 {
                ctx.setFillColor(CGColor(red: CGFloat(x) / 20, green: 0, blue: CGFloat(y) / 15, alpha: 1))
                ctx.fill(CGRect(x: x * 20, y: y * 20, width: 20, height: 20))
            } }
        }, to: "p/other.png", type: .png)
        // Pad tiny test images over the size floor without changing how they look.
        for u in try fm.contentsOfDirectory(at: root.appendingPathComponent("p"), includingPropertiesForKeys: nil) {
            if (try u.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 20_000 {
                let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data(count: 20_000)); try h.close()
            }
        }
        let groups = SimilarImageFinder.find(in: [root])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(Set(groups.first?.files.map(\.lastPathComponent) ?? []), [a.lastPathComponent, b.lastPathComponent])
    }
}

import SQLite3

final class PermissionsTests: XCTestCase {
    func testReadsAccessTableReadOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dustbunny-tcc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("TCC.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE access (service TEXT, client TEXT, client_type INTEGER, auth_value INTEGER, last_modified INTEGER);
        INSERT INTO access VALUES ('kTCCServiceCamera', 'us.zoom.xos', 0, 2, 1700000000);
        INSERT INTO access VALUES ('kTCCServiceMicrophone', '/usr/local/bin/tool', 1, 0, 0);
        INSERT INTO access VALUES ('kTCCServiceSomethingNew', 'x', 0, 2, 0);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let before = try Data(contentsOf: url)
        let grants = PermissionsReader.read([url, dir.appendingPathComponent("missing.db")])
        XCTAssertEqual(grants.count, 2)
        XCTAssertEqual(grants.first { $0.service == "kTCCServiceCamera" }?.allowed, true)
        XCTAssertEqual(grants.first { $0.service == "kTCCServiceMicrophone" }?.clientIsPath, true)
        XCTAssertEqual(grants.first { $0.service == "kTCCServiceMicrophone" }?.allowed, false)
        XCTAssertEqual(try Data(contentsOf: url), before, "read-only")
    }
}
