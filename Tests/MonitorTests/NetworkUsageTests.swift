import XCTest
@testable import Dustbunny

/// Each app's network traffic, read from `nettop`.
final class NetworkUsageTests: XCTestCase {
    private let names: [Int32: String] = [382: "apsd", 1127: "Google Chrome Helper", 900: "my,odd.name", 1: "launchd", 77: "node"]

    func testParsesRows() throws {
        let text = """
        ,bytes_in,bytes_out,
        apsd.382,5404,12961,
        Google Chrome H.1127,4214012,812507,
        my,odd.name.900,10,20,
        """
        let c = try XCTUnwrap(MonitorMath.parseNettop(text, name: { self.names[$0] }))
        XCTAssertEqual(c[382], NetCounters(bytesIn: 5404, bytesOut: 12961))
        XCTAssertEqual(c[1127], NetCounters(bytesIn: 4214012, bytesOut: 812507), "nettop shortens names")
        XCTAssertEqual(c[900], NetCounters(bytesIn: 10, bytesOut: 20), "commas and dots in a name")
    }

    func testAnotherOutputIsntRead() {
        XCTAssertNil(MonitorMath.parseNettop("nettop [-n][-m <route | tcp | udp>]\napsd.382,1,2,", name: { self.names[$0] }))
        XCTAssertNil(MonitorMath.parseNettop(",bytes_in,bytes_out,time,\napsd.382,1,2,3,", name: { self.names[$0] }))
        XCTAssertNil(MonitorMath.parseNettop("", name: { self.names[$0] }))
    }

    /// A process can name itself anything, line breaks included, so its name could print a line that looks like
    /// another process's row. Rows whose name isn't the kernel's for that process ID, and IDs listed twice,
    /// are dropped.
    func testANameCantFakeAnotherRow() throws {
        let text = """
        ,bytes_in,bytes_out,
        apsd.382,1,2,
        apsd.382,999999,999999,
        Safari.77,500,500,
        node.77x,1,1,
        nopid,1,1,
        node.0,1,1,
        node.-5,1,1,
        launchd.1,abc,1,
        launchd.1,5,6
        """
        let c = try XCTUnwrap(MonitorMath.parseNettop(text, name: { self.names[$0] }))
        XCTAssertNil(c[382], "listed twice")
        XCTAssertNil(c[77], "77 is node, not Safari")
        XCTAssertNil(c[1], "a broken or unfinished row")
        XCTAssertTrue(c.isEmpty)
    }

    func testRates() {
        XCTAssertEqual(MonitorMath.netRate(previous: 1000, current: 5000, seconds: 2), 2000)
        XCTAssertEqual(MonitorMath.netRate(previous: 5000, current: 1000, seconds: 2), 0, "connections closed since")
        XCTAssertEqual(MonitorMath.netRate(previous: 1, current: 5, seconds: 0), 0)
        let t = TopProcessList.traffic(down: 2_500_000, up: 512)
        XCTAssertTrue(t.hasPrefix("↓ 2") && t.contains("MB/s") && t.hasSuffix("↑ 512 B/s"), t)
    }

    func testTheCommandStaysFixed() {
        XCTAssertEqual(NetworkUsageReader.arguments,
                       ["-P", "-L", "1", "-n", "-x", "-t", "external", "-J", "bytes_in,bytes_out"])
    }

    /// The real `nettop` on this Mac still prints what the parser reads (read only, about 12 ms).
    func testRealNettopIsRead() {
        let reader = NetworkUsageReader()
        _ = reader.read()
        Thread.sleep(forTimeInterval: 1)
        let rates = reader.read()
        XCTAssertFalse(rates.isEmpty, "nettop's output wasn't understood")
    }
}
