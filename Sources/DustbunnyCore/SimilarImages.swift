import Foundation
import Vision

/// Finds look-alike images on this Mac with Apple's Vision framework. Nothing leaves the Mac.
public enum SimilarImageFinder {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]
    /// Feature-print distance under which two images count as look-alikes.
    public static let defaultThreshold: Float = 0.4
    public static let maxImages = 5000

    public static func imageFiles(in roots: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        // Hard links are one photo under two names: removing one frees nothing.
        var seenInodes = Set<String>()
        for root in roots {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                if DuplicateFinder.skipExtensions.contains(url.pathExtension.lowercased()) { e.skipDescendants(); continue }
                guard imageExtensions.contains(url.pathExtension.lowercased()),
                      let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? 0) >= 20_000 else { continue }
                var st = stat()
                guard lstat(url.path, &st) == 0, seenInodes.insert("\(st.st_dev):\(st.st_ino)").inserted else { continue }
                out.append(url)
                if out.count >= maxImages { return out }
            }
        }
        return out
    }

    static func featurePrint(_ url: URL) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(url: url, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        return request.results?.first
    }

    public static func find(in roots: [URL], threshold: Float = defaultThreshold,
                            progress: @Sendable (DuplicateProgress) -> Void = { _ in }) -> [CopyGroup] {
        search(in: roots, threshold: threshold, progress: progress).groups
    }

    /// The groups, and whether the search stopped at `maxImages` photos.
    public static func search(in roots: [URL], threshold: Float = defaultThreshold,
                              progress: @Sendable (DuplicateProgress) -> Void = { _ in }) -> (groups: [CopyGroup], hitLimit: Bool) {
        let files = imageFiles(in: roots)
        let hitLimit = files.count >= maxImages
        var prints: [(URL, VNFeaturePrintObservation)] = []
        for (i, url) in files.enumerated() {
            if Task.isCancelled { return ([], false) }
            if let fp = featurePrint(url) { prints.append((url, fp)) }
            if i % 10 == 0 { progress(DuplicateProgress(stage: "Looking at photos", done: i, total: files.count)) }
        }

        let clusters = groups(count: prints.count, threshold: threshold) { i, j in
            var d: Float = 0
            return (try? prints[i].1.computeDistance(&d, to: prints[j].1)) != nil ? d : nil
        } progress: { i in
            if i % 50 == 0 { progress(DuplicateProgress(stage: "Comparing", done: i, total: prints.count)) }
        }
        let groups = clusters.map { $0.map { prints[$0].0 } }.map { urls in
            let sorted = urls.sorted { $0.path < $1.path }
            let bytes = sorted.map { DiskSize.allocated($0) }
            // The biggest file is kept by default: usually the best quality.
            let keeper = zip(sorted, bytes).max { $0.1 < $1.1 }!.0
            return CopyGroup(files: sorted, bytes: CopyGroup.freeable(sorted, bytes: bytes, keeper: keeper), keeper: keeper)
        }
        .sorted { $0.totalBytes > $1.totalBytes }
        return (groups, hitLimit)
    }

    /// Groups of indices that look alike. Each group forms around one image and holds only images close to
    /// that one, so a slow drift (a burst, a timelapse) doesn't chain unlike photos into one big group.
    static func groups(count: Int, threshold: Float, distance: (Int, Int) -> Float?,
                       progress: (Int) -> Void = { _ in }) -> [[Int]] {
        var taken = Array(repeating: false, count: count)
        var out: [[Int]] = []
        for i in 0..<count where !taken[i] {
            if Task.isCancelled { return [] }
            var group = [i]
            for j in (i + 1)..<count where !taken[j] {
                if let d = distance(i, j), d < threshold { group.append(j) }
            }
            if group.count > 1 {
                for k in group { taken[k] = true }
                out.append(group)
            }
            progress(i)
        }
        return out
    }
}
