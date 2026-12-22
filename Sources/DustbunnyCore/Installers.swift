import Foundation

/// Tells which installed app a disk image or package is the installer of, by its file name (phase 16). Nothing is
/// opened or mounted. It says nothing rather than guess: every word next to the app's name must be a version, a
/// processor or another word installers carry.
public enum Installers {
    static let words: Set<String> = [
        "mac", "macos", "macosx", "osx", "darwin", "arm", "arm64", "aarch64", "x64", "x86", "amd64", "intel", "apple", "silicon",
        "applesilicon", "universal", "universal2", "installer", "install", "setup", "latest", "stable", "release", "dmg", "pkg", "signed",
        "notarized", "version", "v", "copy", "en", "us", "full", "offline",
    ]

    /// The name of the app in `apps` that `fileName` installs, the longest that fits; nil when none clearly does.
    public static func app(for fileName: String, among apps: [String]) -> String? {
        let stem = (fileName as NSString).deletingPathExtension.lowercased()
        return apps.filter { fits(stem, $0) }.max { ($0.count, $1) < ($1.count, $0) }
    }

    private static func fits(_ stem: String, _ app: String) -> Bool {
        let name = app.lowercased().filter { $0.isLetter || $0.isNumber }
        guard name.count >= 3 else { return false }
        var starts = [stem[...]]
        for w in ["install", "installer", "setup"] where stem.hasPrefix(w) {
            let rest = stem.dropFirst(w.count)
            if let c = rest.first, !c.isLetter, !c.isNumber { starts.append(rest) }
        }
        return starts.contains { start in
            var left = name[...], rest = start
            while let want = left.first {
                guard let c = rest.popFirst() else { return false }
                if c == want { left.removeFirst() } else if c.isLetter || c.isNumber { return false }
            }
            // "Arcade.dmg" isn't Arc's; "Arc2.dmg" can be.
            if rest.first?.isLetter == true { return false }
            return rest.split { !$0.isLetter && !$0.isNumber }.allSatisfy { w in
                words.contains(String(w)) || w.first!.isNumber || (w.first == "v" && w.dropFirst().first?.isNumber == true)
            }
        }
    }
}
