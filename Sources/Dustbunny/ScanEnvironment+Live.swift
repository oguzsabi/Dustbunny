import AppKit
import DustbunnyCore

extension ScanEnvironment {
    /// The environment the app and the command line scan with: Spotlight's dates and macOS's list of installed apps.
    /// One builder, so `dustbunny scan` finds what the Scan button finds.
    static func live(home: URL, applicationFolders: [URL], projectRoots: [URL], fullDiskAccess: Bool,
                     tempRoot: URL = Rules.systemTemp) -> ScanEnvironment {
        var e = ScanEnvironment(
            home: home, applicationFolders: applicationFolders, projectRoots: projectRoots,
            appLastUsed: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date },
            appAdded: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemDateAdded") as? Date }
        )
        e.appExists = { id in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil }
        e.fullDiskAccess = fullDiskAccess
        e.tempRoot = tempRoot
        return e
    }
}
