import XCTest

/// The README promises Dustbunny has no internet code except its updater. This keeps that true.
final class PrivacyTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    /// The one file that may talk to the internet: the updater, which only asks GitHub for the latest release
    /// and downloads it, with the person's consent.
    static let updater = "Dustbunny/Updater.swift"

    func testNoNetworkingCodeInSources() throws {
        let banned = ["URLSession", "import Network", "NWConnection", "NWPathMonitor", "CFNetwork", "WKWebView",
                      "NSURLConnection", "CFSocket", "socket(", "curl", "wget", "URLRequest", "import WebKit",
                      "CFStream", "NSStream", "InputStream(url", "connect(", "getaddrinfo", "gethostbyname",
                      "open location", "\"http", "contentsOf: URL(string", "NSURLDownload", "SCNetworkReachability"]
        var hits: [String] = []
        var sawUpdater = false
        let e = FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil)!
        while let url = e.nextObject() as? URL {
            guard ["swift", "m", "mm", "h", "c", "cpp"].contains(url.pathExtension) else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(Self.sources.standardizedFileURL.path.count + 1))
            if relative == Self.updater { sawUpdater = true; continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for word in banned where text.contains(word) {
                hits.append("\(relative): \(word)")
            }
        }
        XCTAssertTrue(sawUpdater, "the updater moved; update this test, don't widen it")
        XCTAssertTrue(hits.isEmpty, "Networking code found: \(hits)")
    }

    /// The updater names only GitHub: its API for the latest release, and github.com for the download.
    func testTheUpdaterTalksOnlyToGitHub() throws {
        let text = try String(contentsOf: Self.sources.appendingPathComponent(Self.updater), encoding: .utf8)
        let quoted = try NSRegularExpression(pattern: "\"(https?://[^\"]*)\"")
        let addresses = quoted.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .map { String(text[Range($0.range(at: 1), in: text)!]) }
        XCTAssertEqual(addresses, ["https://api.github.com/repos/oguzsabi/Dustbunny/releases/latest"])
        for word in ["NWConnection", "CFSocket", "socket(", "WKWebView", "import WebKit", "uploadTask", "httpBody"] {
            XCTAssertFalse(text.contains(word), "the updater uses \(word)")
        }
        let hosts = try NSRegularExpression(pattern: "host == \"([^\"]+)\"|hasSuffix\\(\"([^\"]+)\"\\)")
        let named = hosts.matches(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { m in
            [1, 2].compactMap { Range(m.range(at: $0), in: text).map { String(text[$0]) } }
        }
        XCTAssertEqual(Set(named), ["github.com", ".githubusercontent.com"])
    }
}
