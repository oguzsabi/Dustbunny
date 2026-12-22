import XCTest

extension XCTestCase {
    /// Settings of their own for a test, in a temporary folder. A suite with a plain name leaves a file in the real
    /// `~/Library/Preferences` on every run.
    func temporaryDefaults() throws -> UserDefaults {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("defaults-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = dir.appendingPathComponent("test").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            defaults.synchronize()
            try? FileManager.default.removeItem(at: dir)
        }
        return defaults
    }
}
