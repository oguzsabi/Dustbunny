import XCTest
import SwiftUI
import DustbunnyCore
@testable import Dustbunny

/// Settings stays still and short. Drawn in windows that are never shown.
@MainActor
final class SettingsViewTests: XCTestCase {
    private func drawn(_ view: some View, width: CGFloat, height: CGFloat? = nil, dark: Bool = false) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height ?? host.fittingSize.height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        return picture
    }

    /// Check now became a small spinner, so the card shrank and grew again under the pointer (2.7.1).
    func testLookingForAnUpdateMovesNothing() {
        let offer = UpdateOffer(version: AppVersion("2.8.0")!, download: URL(string: "https://github.com")!, size: 1,
                                page: URL(string: "https://github.com")!, notes: "")
        let states: [UpdateModel.State] = [.idle, .checking, .upToDate, .available(offer), .installing, .failed("No."),
                                           .failed(UpdateModel.limitMessage(Date())), .failed(UpdateModel.busyMessage)]
        for state in states {
            let row = UpdateRow(state: state, lastCheck: Date()) {} install: {}
            XCTAssertEqual(NSHostingView(rootView: row.frame(width: 460)).fittingSize.height, 34, "\(state)")
        }
        func width(_ busy: Bool) -> CGFloat { NSHostingView(rootView: BusyButton(title: "Check now", busy: busy) {}).fittingSize.width }
        XCTAssertEqual(width(true), width(false))
        XCTAssertGreaterThan(width(true), 60)
    }

    func testUpdateStatusIsShort() {
        XCTAssertEqual(UpdateRow.status(.idle, lastCheck: nil), "Not checked yet.")
        XCTAssertTrue(UpdateRow.status(.upToDate, lastCheck: Date()).hasPrefix("Up to date, checked "))
        XCTAssertEqual(UpdateRow.status(.failed("Why"), lastCheck: Date()), "Why")
    }

    /// `DUSTBUNNY_PICTURES=<folder>` saves each page as a picture, to look at.
    func testEveryPageDraws() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = try temporaryDefaults()
        let model = AppModel(store: HistoryStore(directory: home))
        for page in SettingsView.Page.allCases {
            for dark in [false, true] {
                let picture = try drawn(SettingsView(page: page).environment(model).defaultAppStorage(defaults), width: 560, height: 640, dark: dark)
                XCTAssertGreaterThan(picture.pixelsWide, 500)
                if let folder = ProcessInfo.processInfo.environment["DUSTBUNNY_PICTURES"] {
                    try picture.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(page.rawValue)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
