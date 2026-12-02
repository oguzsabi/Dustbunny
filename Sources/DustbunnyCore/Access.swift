import Foundation

/// Whether macOS has given this app Full Disk Access. There is no API for it,
/// so this tries to read places only Full Disk Access unlocks.
public enum FullDiskAccess {
    public static func probePaths(home: URL) -> [URL] {
        [
            home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db"),
            home.appendingPathComponent("Library/Safari/Bookmarks.plist"),
            home.appendingPathComponent("Library/Mail"),
            home.appendingPathComponent("Library/Messages"),
            URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db"),
        ]
    }

    public static func isGranted(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        for url in probePaths(home: home) {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil { return true }
            } else {
                let fd = open(url.path, O_RDONLY)
                if fd >= 0 { close(fd); return true }
            }
        }
        return false
    }

    /// Opens straight to the Full Disk Access list in System Settings.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
}
