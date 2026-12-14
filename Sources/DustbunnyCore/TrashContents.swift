import Foundation

/// Whether there is anything to empty. "Empty Trash" empties every Trash at once (home's, iCloud Drive's, each
/// drive's), so it's only called empty when all of them are.
public enum TrashContents: Sendable, Equatable {
    case empty
    case hasItems
    /// A Trash couldn't be looked into, so nothing is claimed about it.
    case unknown

    /// What's in `folders`. A folder that isn't there is an empty Trash; one that can't be read is unknown.
    public static func of(_ folders: [URL]) -> TrashContents {
        var all = TrashContents.empty
        for folder in folders {
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                if names.contains(where: { !finderFiles.contains($0) }) { return .hasItems }
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                all = .unknown
            }
        }
        return all
    }

    /// What Finder keeps in a Trash for itself (the second one on drives not formatted for the Mac).
    public static let finderFiles: Set<String> = [".DS_Store", "._.DS_Store"]

    /// Every Trash macOS uses for this person: home's, and those of iCloud Drive, other cloud folders and mounted
    /// drives that have one. Only looks them up. Ask only with Full Disk Access: without it, macOS may ask about
    /// each drive.
    public static func folders(home: URL) -> [URL] {
        let fm = FileManager.default
        let library = home.appendingPathComponent("Library")
        let cloud = (try? fm.contentsOfDirectory(at: library.appendingPathComponent("CloudStorage"), includingPropertiesForKeys: nil)) ?? []
        let places = [library.appendingPathComponent("Mobile Documents/com~apple~CloudDocs")] + cloud
            + (fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [])
        var seen: Set<String> = []
        return ([home.appendingPathComponent(".Trash")] + places.compactMap {
            try? fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: $0, create: false)
        }).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }
}
