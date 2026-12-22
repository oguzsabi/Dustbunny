import Foundation
import ImageIO

/// What decides which copy of a group stays, read when the group is found.
public struct CopyInfo: Sendable, Hashable {
    /// The file's own size, whatever it shares with other files.
    public var size: Int64
    public var created: Date?
    /// When it came into its folder. A copy made on a Mac keeps the creation date of its original, so this tells them apart.
    public var added: Date?
    /// The same for files that share their data (APFS clones).
    public var contentID: Int64?
    /// Width and height of a photo.
    public var width = 0, height = 0
    var pixels: Int { width * height }

    public init(size: Int64, created: Date? = nil, added: Date? = nil, contentID: Int64? = nil, width: Int = 0, height: Int = 0) {
        self.size = size
        self.created = created
        self.added = added
        self.contentID = contentID
        self.width = width
        self.height = height
    }

    static func read(_ url: URL, size: Int64, photo: Bool = false) -> CopyInfo {
        let v = try? url.resourceValues(forKeys: [.creationDateKey, .addedToDirectoryDateKey, .fileContentIdentifierKey])
        var info = CopyInfo(size: size, created: v?.creationDate, added: v?.addedToDirectoryDate, contentID: v?.fileContentIdentifier)
        if photo, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            info.width = p[kCGImagePropertyPixelWidth] as? Int ?? 0
            info.height = p[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        return info
    }
}

/// Which copy of a group stays.
public enum KeepRule: Sendable, CaseIterable { case suggested, oldest, newest }

/// Files where one copy should stay: exact duplicates, or photos that look alike.
public struct CopyGroup: Identifiable, Sendable, Hashable {
    public let files: [URL]
    /// About each file, in the same order.
    public let info: [CopyInfo]
    /// What removing each file frees while `keeper` stays, in the same order.
    public let bytes: [Int64]
    /// The copy to keep unless you say otherwise.
    public let suggested: URL
    /// The copy `bytes` counts as staying: the suggested one, or the one a rule you chose keeps.
    public let keeper: URL
    /// A file is in one group only, so its first file names it.
    public var id: String { files[0].path }
    public var totalBytes: Int64 { bytes.reduce(0, +) }
    /// What removing all but the kept copy frees.
    public var extraBytes: Int64 { totalBytes - (zip(files, bytes).first { $0.0 == keeper }?.1 ?? 0) }

    init(files: [URL], info: [CopyInfo], suggested: URL, keeper: URL? = nil) {
        self.files = files
        self.info = info
        self.suggested = suggested
        self.keeper = keeper ?? suggested
        bytes = CopyGroup.freeable(files, info: info, keeper: self.keeper)
    }

    /// Files whose dates and data aren't known: each frees its own size.
    public init(files: [URL], bytes: [Int64], keeper: URL) {
        self.init(files: files, info: bytes.map { CopyInfo(size: $0) }, suggested: keeper)
    }

    /// Identical files of `size` bytes each.
    static func duplicates(_ files: [URL], size: Int64) -> CopyGroup {
        let sorted = files.sorted { $0.path < $1.path }
        return duplicates(sorted, info: sorted.map { CopyInfo.read($0, size: size) })
    }

    static func duplicates(_ files: [URL], info: [CopyInfo]) -> CopyGroup {
        CopyGroup(files: files, info: info, suggested: suggestedDuplicate(files, info))
    }

    static func lookAlikes(_ files: [URL], info: [CopyInfo]) -> CopyGroup {
        CopyGroup(files: files, info: info, suggested: suggestedPhoto(files, info))
    }

    /// The copy that looks like the one you filed: outside Downloads and Desktop, then without a copy's name
    /// ("x copy", "x (1)"), then the oldest, then the shortest path.
    static func suggestedDuplicate(_ files: [URL], _ info: [CopyInfo]) -> URL {
        func rank(_ u: URL) -> Int { (isPassingPlace(u) ? 2 : 0) + (hasCopyName(u) ? 1 : 0) }
        let best = files.map(rank).min()!
        let left = zip(files, info).filter { rank($0.0) == best }
        return first(left, by: isOlder)
    }

    /// The photo with the most pixels, then the biggest file, then the oldest.
    static func suggestedPhoto(_ files: [URL], _ info: [CopyInfo]) -> URL {
        first(Array(zip(files, info))) { a, b in
            a.pixels != b.pixels ? a.pixels > b.pixels : a.size != b.size ? a.size > b.size : isOlder(a, b)
        }
    }

    static func isPassingPlace(_ url: URL) -> Bool {
        url.deletingLastPathComponent().pathComponents.contains { $0 == "Downloads" || $0 == "Desktop" }
    }

    static func hasCopyName(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent
            .range(of: #"( copy( \d+)?| ?\(\d{1,2}\))$|^Copy of "#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// By creation date, then by when it came into its folder. A file without a date is never the older one.
    private static func isOlder(_ a: CopyInfo, _ b: CopyInfo) -> Bool {
        let (ca, cb) = (a.created ?? .distantFuture, b.created ?? .distantFuture)
        return ca != cb ? ca < cb : (a.added ?? .distantFuture) < (b.added ?? .distantFuture)
    }

    /// The first file in that order; of equal ones, the shortest path.
    private static func first(_ files: [(URL, CopyInfo)], by before: (CopyInfo, CopyInfo) -> Bool) -> URL {
        files.min { a, b in
            if before(a.1, b.1) { return true }
            if before(b.1, a.1) { return false }
            return a.0.path.count != b.0.path.count ? a.0.path.count < b.0.path.count : a.0.path < b.0.path
        }!.0
    }

    /// The copy a rule keeps. Nil for the oldest or newest when the dates don't tell the copies apart.
    public func kept(by rule: KeepRule) -> URL? {
        if rule == .suggested { return suggested }
        let all = Array(zip(files, info))
        guard all.allSatisfy({ $0.1.created != nil }),
              all.contains(where: { a in all.contains { CopyGroup.isOlder(a.1, $0.1) } }) else { return nil }
        return CopyGroup.first(all) { rule == .oldest ? CopyGroup.isOlder($0, $1) : CopyGroup.isOlder($1, $0) }
    }

    /// The same group with another copy staying, which changes what removing the others frees.
    public func keeping(_ url: URL) -> CopyGroup {
        CopyGroup(files: files, info: info, suggested: suggested, keeper: files.contains(url) ? url : suggested)
    }

    /// The group without the files that are gone; nil once there's nothing left to compare.
    public func without(_ isGone: (URL) -> Bool, identical: Bool) -> CopyGroup? {
        let left = zip(files, info).filter { !isGone($0.0) }
        guard left.count > 1 else { return nil }
        guard left.count < files.count else { return self }
        let files = left.map(\.0), info = left.map(\.1)
        return identical ? .duplicates(files, info: info) : .lookAlikes(files, info: info)
    }

    /// True when every copy has the same creation date, so only the date it was added says which came first.
    public var sameCreationDate: Bool { Set(info.map(\.created)).count == 1 }

    /// What removing each file frees. An APFS clone shares its data with the file it was cloned from (Finder's
    /// Duplicate makes clones), so a file sharing the kept copy's data frees nothing, and of several sharing
    /// other data only the first counts. The kept copy keeps its own size.
    static func freeable(_ files: [URL], info: [CopyInfo], keeper: URL) -> [Int64] {
        var seen = Set<Int64>()
        if let i = files.firstIndex(of: keeper), let k = info[i].contentID { seen.insert(k) }
        return zip(files, info).map { file, info in
            guard file != keeper, let id = info.contentID else { return info.size }
            return seen.insert(id).inserted ? info.size : 0
        }
    }
}
