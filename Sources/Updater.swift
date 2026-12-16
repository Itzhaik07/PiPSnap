import Cocoa
import Security

/// Updates PiPSnap from its GitHub releases.
///
/// A download is only installed if it is signed with the same certificate as the running app
/// and is a newer version, so a tampered or mismatched file is refused. Keeping the same
/// signature is also what lets macOS carry the Accessibility permission over.
enum Updater {
    struct Release {
        let version: String
        let page: URL
        let download: URL
    }

    enum Failure: LocalizedError {
        case notConfigured, noRelease, badResponse, unpack, untrusted, notNewer, cannotReplace

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "This build doesn't know where to look for updates."
            case .noRelease: return "No release has been published yet."
            case .badResponse: return "GitHub sent an unexpected answer. Try again later."
            case .unpack: return "The update couldn't be unpacked."
            case .untrusted: return "The update isn't signed by the same developer as this copy, so it wasn't installed."
            case .notNewer: return "The downloaded app isn't newer than this one, so it wasn't installed."
            case .cannotReplace: return "PiPSnap can't replace itself where it is now. Move it to the Applications folder and try again."
            }
        }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// "owner/name", set in Info.plist.
    private static var repository: String? {
        guard let repo = Bundle.main.object(forInfoDictionaryKey: "PiPSnapRepository") as? String,
              repo.contains("/") else { return nil }
        return repo
    }

    static var releasesPage: URL? {
        repository.flatMap { URL(string: "https://github.com/\($0)/releases/latest") }
    }

    private static var feed: URL? {
        // Lets a test point at a local file; the signature check still applies.
        if let override = ProcessInfo.processInfo.environment["PIPSNAP_UPDATE_FEED"] { return URL(string: override) }
        return repository.flatMap { URL(string: "https://api.github.com/repos/\($0)/releases/latest") }
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    /// The latest release, or nil if this copy is already up to date.
    static func check() async throws -> Release? {
        guard let feed else { throw Failure.notConfigured }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw Failure.noRelease }
            guard http.statusCode == 200 else { throw Failure.badResponse }
        }

        struct Answer: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let tag_name: String
            let html_url: URL
            let assets: [Asset]
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw Failure.badResponse }
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        guard isNewer(version, than: currentVersion) else { return nil }
        guard let zip = answer.assets.first(where: { $0.name.hasSuffix(".zip") }) else { throw Failure.badResponse }
        return Release(version: version, page: answer.html_url, download: zip.browser_download_url)
    }

    /// Downloads, verifies and swaps in the new version. The caller relaunches.
    static func install(_ release: Release) async throws {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL
        guard current.pathExtension == "app", !current.path.contains("/AppTranslocation/"),
              fm.isWritableFile(atPath: current.deletingLastPathComponent().path),
              let staging = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: current, create: true)
        else { throw Failure.cannotReplace }
        defer { try? fm.removeItem(at: staging) }

        let (file, response) = try await URLSession.shared.download(from: release.download)
        defer { try? fm.removeItem(at: file) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw Failure.badResponse }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", file.path, staging.path]
        try unzip.run()
        unzip.waitUntilExit()
        let fresh = staging.appendingPathComponent("PiPSnap.app")
        guard unzip.terminationStatus == 0, fm.fileExists(atPath: fresh.path) else { throw Failure.unpack }

        guard hasSameSigner(fresh) else { throw Failure.untrusted }
        let plist = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist"))
        guard let version = plist?["CFBundleShortVersionString"] as? String,
              isNewer(version, than: currentVersion) else { throw Failure.notNewer }

        do { _ = try fm.replaceItemAt(current, withItemAt: fresh) } catch { throw Failure.cannotReplace }
    }

    /// True if the app at `url` is intact and satisfies this app's own signing requirement.
    private static func hasSameSigner(_ url: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, requirement: SecRequirement?, theirs: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, [], &theirs) == errSecSuccess, let theirs
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(theirs, flags, requirement) == errSecSuccess
    }

    /// Starts the app again once this process has quit.
    static func relaunch() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; open \"$2\"", "sh",
                            String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path]
        try? helper.run()
        NSApp.terminate(nil)
    }
}
