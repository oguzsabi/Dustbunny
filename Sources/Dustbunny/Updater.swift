import Foundation
import DustbunnyCore

// The only file in Dustbunny with network code or web addresses (PrivacyTests checks both). It talks to one
// place, GitHub's page for this app's latest release, and only when the person agreed to automatic checks or
// pressed Check now. It sends nothing about the person or the Mac: a request with Dustbunny's version as its
// user agent, which GitHub sees together with the network address, as with any download.

/// A newer release, read from GitHub's answer and checked before anything is downloaded.
struct UpdateOffer: Equatable, Sendable {
    let version: AppVersion
    /// The disk image, always on github.com in this repository's releases.
    let download: URL
    let size: Int
    /// The release's page, for people who'd rather download it themselves.
    let page: URL
    /// What changed, as plain text.
    let notes: String

    static let repository = "oguzsabi/Dustbunny"
    static let maxDownloadSize = 300 * 1024 * 1024
    static let maxAnswerSize = 1024 * 1024

    enum Problem: Error, Equatable {
        case unreadable
        case noDiskImage
        case unexpectedAddress
    }

    /// The offer in GitHub's "latest release" answer, or nil when it isn't newer than `current`.
    /// Anything unexpected (another host, a draft, a missing or oddly named disk image) is refused.
    static func from(json data: Data, current: AppVersion) throws -> UpdateOffer? {
        guard data.count <= maxAnswerSize else { throw Problem.unreadable }
        struct Asset: Decodable { let name: String; let size: Int; let browser_download_url: String }
        struct Release: Decodable {
            let tag_name: String; let html_url: String; let body: String?
            let draft: Bool?; let prerelease: Bool?; let assets: [Asset]
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              release.draft != true, release.prerelease != true,
              let version = AppVersion(release.tag_name) else { throw Problem.unreadable }
        guard current < version else { return nil }

        let expected = "Dustbunny-\(version).dmg"
        guard let asset = release.assets.first(where: { $0.name == expected }),
              asset.size > 0, asset.size <= maxDownloadSize else { throw Problem.noDiskImage }
        guard let download = URL(string: asset.browser_download_url),
              isGitHub(download, pathPrefix: "/\(repository)/releases/download/v\(version)/"),
              download.lastPathComponent == expected,
              let page = URL(string: release.html_url),
              isGitHub(page, pathPrefix: "/\(repository)/releases/") else { throw Problem.unexpectedAddress }
        return UpdateOffer(version: version, download: download, size: asset.size, page: page,
                           notes: plainNotes(release.body ?? ""))
    }

    private static func isGitHub(_ url: URL, pathPrefix: String) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.port == nil && url.user == nil
            && url.path.hasPrefix(pathPrefix) && !url.path.contains("/../")
    }

    /// Release notes as plain text: no control characters, and no longer than a screen can show.
    static func plainNotes(_ text: String) -> String {
        let kept = text.unicodeScalars.filter { $0 == "\n" || !CharacterSet.controlCharacters.contains($0) }
        let plain = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count > 4000 ? String(plain.prefix(4000)) + "…" : plain
    }

    /// Where a download may be sent on to: GitHub's own hosts, over https.
    static func allowsRedirect(to url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host, url.user == nil else { return false }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }
}

/// GitHub asked not to be asked again before `until` (its hourly limit for people who aren't signed in).
struct UpdateLimited: Error, Equatable {
    let until: Date

    /// From a refused answer: the time GitHub gives (Retry-After, or the limit's reset), never more than a day
    /// ahead. Nil when the answer isn't a limit, so other refusals keep their own message.
    static func from(status: Int, header: (String) -> String?, now: Date = Date()) -> UpdateLimited? {
        guard status == 403 || status == 429 else { return nil }
        let latest = now.addingTimeInterval(24 * 60 * 60)
        if let seconds = header("Retry-After").flatMap(TimeInterval.init), seconds >= 0 {
            return UpdateLimited(until: min(now.addingTimeInterval(seconds), latest))
        }
        if header("X-RateLimit-Remaining") == "0", let reset = header("X-RateLimit-Reset").flatMap(TimeInterval.init) {
            return UpdateLimited(until: min(max(Date(timeIntervalSince1970: reset), now), latest))
        }
        return status == 429 ? UpdateLimited(until: now.addingTimeInterval(60 * 60)) : nil
    }
}

/// How the updater reaches GitHub. Tests pass their own to count requests.
protocol UpdateTransport: Sendable {
    /// GitHub's answer about the latest release.
    func latestRelease() async throws -> Data
    /// Downloads `url`, which must be `size` bytes, to `destination`.
    func download(_ url: URL, size: Int, to destination: URL) async throws
}

struct GitHubTransport: UpdateTransport {
    static let latestReleaseAddress = URL(string: "https://api.github.com/repos/oguzsabi/Dustbunny/releases/latest")!

    enum Failure: LocalizedError {
        case answer(Int)
        case size
        var errorDescription: String? {
            switch self {
            case .answer(let code): return "GitHub answered with an error (\(code))."
            case .size: return "The download wasn't the size GitHub listed."
            }
        }
    }

    /// No cookies, no cache, nothing kept between requests.
    private func session(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.httpAdditionalHeaders = ["User-Agent": "Dustbunny/\(Bundle.main.shortVersion)"]
        return URLSession(configuration: config)
    }

    func latestRelease() async throws -> Data {
        var request = URLRequest(url: Self.latestReleaseAddress)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session(timeout: 30).data(for: request, delegate: RedirectGuard(allowAny: false))
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if let limited = UpdateLimited.from(status: code, header: { http?.value(forHTTPHeaderField: $0) }) { throw limited }
        guard code == 200 else { throw Failure.answer(code) }
        return data
    }

    func download(_ url: URL, size: Int, to destination: URL) async throws {
        guard UpdateOffer.allowsRedirect(to: url) else { throw UpdateOffer.Problem.unexpectedAddress }
        let (file, response) = try await session(timeout: 120).download(from: url, delegate: RedirectGuard(allowAny: true))
        defer { try? FileManager.default.removeItem(at: file) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw Failure.answer(code) }
        let got = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        guard got == size else { throw Failure.size }
        try FileManager.default.moveItem(at: file, to: destination)
    }
}

/// The release answer never moves; a download may only go on to GitHub's own hosts, over https.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let allowAny: Bool
    init(allowAny: Bool) { self.allowAny = allowAny }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        allowAny && UpdateOffer.allowsRedirect(to: request.url) ? request : nil
    }
}
