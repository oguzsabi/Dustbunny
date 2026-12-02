import XCTest
import SQLite3
@testable import DustbunnyCore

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
