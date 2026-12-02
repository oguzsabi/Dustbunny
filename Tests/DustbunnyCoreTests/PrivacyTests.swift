import XCTest

/// The README promises Dustbunny has no internet code. This keeps that true.
final class PrivacyTests: XCTestCase {
    func testNoNetworkingCodeInSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let banned = ["URLSession", "import Network", "NWConnection", "NWPathMonitor", "CFNetwork", "WKWebView",
                      "NSURLConnection", "CFSocket", "socket(", "curl", "wget", "URLRequest"]
        var hits: [String] = []
        let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        while let url = e.nextObject() as? URL {
            guard ["swift", "m", "h", "c"].contains(url.pathExtension) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for word in banned where text.contains(word) {
                hits.append("\(url.lastPathComponent): \(word)")
            }
        }
        XCTAssertTrue(hits.isEmpty, "Networking code found: \(hits)")
    }
}
