import XCTest
@testable import DustbunnyCore

/// Leftovers: a card per removed app.
final class LeftoverGroupsTests: XCTestCase {
    private func left(_ path: String, _ bytes: Int64, name: String? = nil) -> Finding {
        let url = URL(fileURLWithPath: "/Users/me/Library/" + path)
        return Finding(ruleID: "orphans", area: .leftovers, url: url, title: "", detail: "", bytes: bytes, safety: .review, appName: name)
    }

    func testOneGroupPerAppWithItsHelpers() {
        let groups = LeftoverGroup.groups([
            left("HTTPStorages/com.example.small", 5),
            left("LaunchAgents/com.example.Gone.agent.plist", 1, name: "Gone Agent"),
            left("WebKit/com.example.gone", 30, name: "Gone"),
            left("Group Containers/ABCDE12345.com.example.gone", 40),
            left("Application Support/com.example.gone", 20),
            left("Saved Application State/com.example.gone.savedState", 50),
            left("HTTPStorages/com.example.gone-setapp", 7),
        ])
        XCTAssertEqual(groups.map(\.id), ["com.example.gone", "com.example.gone-setapp", "com.example.small"], "the biggest first")
        XCTAssertEqual(groups.map(\.name), ["Gone", nil, nil], "the app's own name, not its helper's")
        XCTAssertEqual(groups[0].bytes, 141)
        XCTAssertEqual(groups[0].items.map { LeftoverKind(of: $0.url) }, [.loginItem, .appData, .sharedContainer, .webData, .savedWindows])
    }

    func testAnItemWithNoBundleIDIsItsOwnGroup() {
        let groups = LeftoverGroup.groups([left("Application Support/Odd", 3), left("Application Support/Odd2", 4)])
        XCTAssertEqual(groups.map(\.id), ["Odd2", "Odd"])
        XCTAssertTrue(LeftoverGroup.groups([]).isEmpty)
    }

    /// Every folder the rule looks in has a name for what's there.
    func testEveryFolderHasAKind() {
        for folder in AppTraces.orphanFolders {
            XCTAssertNotEqual(LeftoverKind(of: URL(fileURLWithPath: "/Users/me/\(folder)/x")), .other, folder)
        }
        XCTAssertEqual(Set(LeftoverKind.allCases.map(\.title)).count, LeftoverKind.allCases.count)
    }

    func testTheNameComesFromWhoKnowsIt() async throws {
        let h = try FakeHome()
        defer { h.remove() }
        try h.put("Library/WebKit/com.example.Known/x")
        try h.put("Library/WebKit/com.example.unknown/x")
        var env = h.env()
        env.goneAppName = { $0 == "com.example.Known" ? "Known" : nil }
        let found = await Scanner(env: env).scan([Rules.rule("orphans")!])
        XCTAssertEqual(Set(found.map(\.title)), ["Known · Web data", "com.example.unknown · Web data"])
        XCTAssertEqual(Set(LeftoverGroup.groups(found).map(\.name)), ["Known", nil])
    }

    /// Tests keep their settings in a temporary folder (`temporaryDefaults`): a named suite leaves a file in the real
    /// `~/Library/Preferences` on every run.
    func testNoTestLeavesSettingsFilesBehind() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "TemporaryDefaults.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(text.contains("UserDefaults(" + "suiteName"), file.lastPathComponent)
        }
    }
}
