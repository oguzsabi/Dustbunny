import XCTest

/// The README promises Dustbunny has no internet code. This keeps that true.
final class PrivacyTests: XCTestCase {
    func testNoNetworkingCodeInSources() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let banned = ["URLSession", "import Network", "NWConnection", "NWPathMonitor", "CFNetwork", "WKWebView",
                      "NSURLConnection", "CFSocket", "socket(", "curl", "wget", "URLRequest", "import WebKit",
                      "CFStream", "NSStream", "InputStream(url", "connect(", "getaddrinfo", "gethostbyname",
                      "open location", "\"http", "contentsOf: URL(string", "NSURLDownload", "SCNetworkReachability"]
        var hits: [String] = []
        let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        while let url = e.nextObject() as? URL {
            guard ["swift", "m", "mm", "h", "c", "cpp"].contains(url.pathExtension) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for word in banned where text.contains(word) {
                hits.append("\(url.lastPathComponent): \(word)")
            }
        }
        XCTAssertTrue(hits.isEmpty, "Networking code found: \(hits)")
    }
}
