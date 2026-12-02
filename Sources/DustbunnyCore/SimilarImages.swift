import Foundation
import Vision

/// Photos that look almost the same (bursts, retakes, edited copies).
public struct SimilarGroup: Identifiable, Sendable, Hashable {
    public let files: [URL]
    public let bytes: [Int64]
    public var id: String { files.map(\.path).joined(separator: "|") }
    public var totalBytes: Int64 { bytes.reduce(0, +) }
    /// The biggest file is kept by default: usually the best quality.
    public var keeper: URL { zip(files, bytes).max { $0.1 < $1.1 }!.0 }
}

/// Finds look-alike images on this Mac with Apple's Vision framework. Nothing leaves the Mac.
public enum SimilarImageFinder {
    public static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif", "bmp"]
    /// Feature-print distance under which two images count as look-alikes.
    public static let defaultThreshold: Float = 0.4
    public static let maxImages = 5000

    public static func imageFiles(in roots: [URL]) -> [URL] {
        let fm = FileManager.default
        var out: [URL] = []
        for root in roots {
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                                        options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                        errorHandler: { _, _ in true }) else { continue }
            while let url = e.nextObject() as? URL {
                if ["photoslibrary", "app"].contains(url.pathExtension.lowercased()) { e.skipDescendants(); continue }
                guard imageExtensions.contains(url.pathExtension.lowercased()),
                      let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      v.isRegularFile == true, v.isSymbolicLink != true, (v.fileSize ?? 0) >= 20_000 else { continue }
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
                            progress: @Sendable (DuplicateProgress) -> Void = { _ in }) -> [SimilarGroup] {
        let files = imageFiles(in: roots)
        var prints: [(URL, VNFeaturePrintObservation)] = []
        for (i, url) in files.enumerated() {
            if Task.isCancelled { return [] }
            if let fp = featurePrint(url) { prints.append((url, fp)) }
            if i % 10 == 0 { progress(DuplicateProgress(stage: "Looking at photos", done: i, total: files.count)) }
        }

        // Union-find over pairs closer than the threshold.
        var parent = Array(prints.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for i in prints.indices {
            if Task.isCancelled { return [] }
            for j in (i + 1)..<prints.count {
                var d: Float = 0
                guard (try? prints[i].1.computeDistance(&d, to: prints[j].1)) != nil, d < threshold else { continue }
                parent[root(j)] = root(i)
            }
            if i % 50 == 0 { progress(DuplicateProgress(stage: "Comparing", done: i, total: prints.count)) }
        }
        var clusters: [Int: [URL]] = [:]
        for i in prints.indices { clusters[root(i), default: []].append(prints[i].0) }
        return clusters.values.filter { $0.count > 1 }.map { urls in
            let sorted = urls.sorted { $0.path < $1.path }
            return SimilarGroup(files: sorted, bytes: sorted.map { DiskSize.allocated($0) })
        }
        .sorted { $0.totalBytes > $1.totalBytes }
    }
}
