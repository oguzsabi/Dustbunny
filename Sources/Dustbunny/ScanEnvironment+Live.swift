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
        e.installers = { spotlightInstallers(in: home) }
        e.fullDiskAccess = fullDiskAccess
        e.tempRoot = tempRoot
        return e
    }

    /// Disk images and installer packages in `home`, asked of Spotlight's index; nothing is read or opened. Empty when
    /// Spotlight is off.
    static func spotlightInstallers(in home: URL) -> [URL] {
        let query = "kMDItemContentTypeTree == 'public.disk-image' || kMDItemContentType == 'com.apple.installer-package-archive'"
        guard let q = MDQueryCreate(kCFAllocatorDefault, query as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(q, [home.path] as CFArray, 0)
        guard MDQueryExecute(q, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(q)).compactMap { i in
            guard let raw = MDQueryGetResultAtIndex(q, i) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            return (MDItemCopyAttribute(item, kMDItemPath) as? String).map { URL(fileURLWithPath: $0) }
        }
    }
}
