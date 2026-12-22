import AppKit
import DustbunnyCore

extension ScanEnvironment {
    /// The environment the app and the command line scan with: Spotlight's dates and macOS's list of installed apps.
    /// One builder, so `dustbunny scan` finds what the Scan button finds.
    static func live(home: URL, applicationFolders: [URL], projectRoots: [URL], fullDiskAccess: Bool,
                     tempRoot: URL = Rules.systemTemp, appNames: [String: String]) -> ScanEnvironment {
        var e = ScanEnvironment(
            home: home, applicationFolders: applicationFolders, projectRoots: projectRoots,
            appLastUsed: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemLastUsedDate") as? Date },
            appAdded: { url in NSMetadataItem(url: url)?.value(forAttribute: "kMDItemDateAdded") as? Date }
        )
        // An app in the Trash is deleted: its data counts as left behind before the Trash is emptied too.
        e.appExists = { LeftoverWatcher.copyOutsideTrash($0) }
        e.goneAppName = { LeftoverWatcher.goneAppName($0, names: appNames) }
        e.fullDiskAccess = fullDiskAccess
        e.tempRoot = tempRoot
        return e
    }
}
