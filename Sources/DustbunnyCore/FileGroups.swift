import Foundation

/// How Large Files sorts its finds into groups (phase 13).
public enum FileGrouping: String, CaseIterable, Sendable {
    case kind, size, lastUsed

    public var title: String {
        switch self {
        case .kind: return "Kind"
        case .size: return "Size"
        case .lastUsed: return "Last used"
        }
    }

    /// The groups that have something in them, always in the same order. Inside a group the finds keep their order.
    public func groups(_ items: [Finding], now: Date = Date()) -> [FileGroup] {
        let names: [String], name: (Finding) -> String
        switch self {
        case .kind:
            names = FileKind.allCases.map(\.title)
            name = { FileKind(of: $0.url).title }
        case .size:
            let limit = Bytes.format(Rules.largeFileBytes)
            names = ["Over 1 GB", "\(limit) to 1 GB", "Under \(limit)"]   // the last: installers in Downloads
            name = { $0.bytes >= 1_000_000_000 ? names[0] : $0.bytes >= Rules.largeFileBytes ? names[1] : names[2] }
        case .lastUsed:
            names = ["Over a year ago", "Over a month ago", "Over a week ago", "In the last week", "Not known"]
            name = {
                guard let used = $0.lastUsed else { return names[4] }
                let days = now.timeIntervalSince(used) / 86_400
                return days > 365 ? names[0] : days > 30 ? names[1] : days > 7 ? names[2] : names[3]
            }
        }
        let found = Dictionary(grouping: items, by: name)
        return names.compactMap { n in found[n].map { FileGroup(title: n, items: $0) } }
    }
}

public struct FileGroup: Identifiable, Sendable {
    public var id: String { title }
    public let title: String
    public let items: [Finding]
}

/// What a file is, told by its extension only: nothing is opened.
public enum FileKind: String, CaseIterable, Sendable {
    case installers, archives, videos, images, audio, documents, other

    public var title: String {
        switch self {
        case .installers: return "Installers and disk images"
        case .archives: return "Archives"
        case .videos: return "Videos"
        case .images: return "Images"
        case .audio: return "Audio"
        case .documents: return "Documents"
        case .other: return "Other"
        }
    }

    public init(of url: URL) {
        let ext = url.pathExtension.lowercased()
        self = FileKind.allCases.first { $0.extensions.contains(ext) } ?? .other
    }

    var extensions: Set<String> {
        switch self {
        case .installers: return Scanner.installerExtensions.union(["img", "sparsebundle", "sparseimage", "ipsw", "exe", "msi"])
        case .archives: return ["zip", "zipx", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz", "zst", "lz4", "lzma", "cpgz", "sit", "sitx", "aar"]
        case .videos: return ["mov", "mp4", "m4v", "mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "m2ts", "mts", "ts", "vob", "3gp", "mxf", "ogv", "braw",
                              "fcpbundle", "imovielibrary"]
        case .images: return ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "avif", "psd", "psb", "ai", "svg", "eps", "exr", "tga",
                              "raw", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "sketch", "xcf", "afphoto", "afdesign", "procreate"]
        case .audio: return ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "flac", "alac", "ogg", "opus", "wma", "caf", "mid", "logicx", "band"]
        case .documents: return ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt", "ods", "odp", "rtf", "rtfd", "txt", "md",
                                 "csv", "tsv", "epub", "mobi", "azw3", "indd", "afpub", "xml", "json", "html", "tex", "djvu"]
        case .other: return []
        }
    }
}
