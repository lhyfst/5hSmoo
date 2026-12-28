import XCTest
@testable import QWSCore

final class ProjectLinksTests: XCTestCase {
    func testOnlyCanonicalGitHubPagesAreProduced() throws {
        for owner in ["smoo-ci-fixture", "A", "7", "A1-b2-C3", String(repeating: "z", count: 39)] {
            let repo = "\(owner)/5hSmoo"
            let pages = try XCTUnwrap(ProjectLinks.GitHubPages(infoDictionary: ["SmooGitHubRepository": repo]))
            let home = "https://github.com/\(repo)"
            XCTAssertEqual(pages.home.absoluteString, home)
            XCTAssertEqual(pages.issues.absoluteString, home + "/issues")
            XCTAssertEqual(pages.releases.absoluteString, home + "/releases")
        }
    }

    func testMissingOrMalformedRepositoryLeavesOnlyFeedbackEmail() throws {
        XCTAssertNil(ProjectLinks.GitHubPages(infoDictionary: nil))
        XCTAssertNil(ProjectLinks.GitHubPages(infoDictionary: [:]))
        let invalid: [Any] = [true, 17, ["owner/5hSmoo"], "", "5hSmoo", "/5hSmoo", "a/", "a/5hsmoo", "a/5hSmoo.git",
            "https://github.com/a/5hSmoo", "//github.com/a/5hSmoo", "github.com/5hSmoo", "user@host/5hSmoo",
            "a:80/5hSmoo", "a/5hSmoo/", "a/5hSmoo/releases", "a/5hSmoo?tab=x", "a/5hSmoo#top",
            "../5hSmoo", "a%2fb/5hSmoo", "a\\b/5hSmoo", "a_b/5hSmoo", "a--b/5hSmoo", "-a/5hSmoo",
            "a-/5hSmoo", "á/5hSmoo", " a/5hSmoo", "a/5hSmoo\n", String(repeating: "a", count: 40) + "/5hSmoo"]
        for repo in invalid {
            XCTAssertNil(ProjectLinks.GitHubPages(infoDictionary: ["SmooGitHubRepository": repo]), String(describing: repo))
        }
        let mail = try XCTUnwrap(URLComponents(url: ProjectLinks.feedbackURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(mail.scheme, "mailto")
        XCTAssertEqual(mail.path, "lhyfst@gmail.com")
        XCTAssertEqual(mail.queryItems, [URLQueryItem(name: "subject", value: "5hSmoo \(QWSVersion.display) feedback")])
    }

    /// The former install pipeline was reachable via AppModel. Guard against accidentally restoring it,
    /// including in a new app source file; no test launches the app, installs anything, or opens a URL.
    func testAppHasNoReleaseDownloaderOrSelfInstaller() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = root.appendingPathComponent("Sources/QWSApp")
        let files = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for marker in ["Updater.install", "checkForUpdates(install:", "api.github.com", "browser_download_url", "URLSession.shared.download", "trashItem(at:", "/usr/bin/ditto"] {
                XCTAssertFalse(source.contains(marker), "\(file.lastPathComponent) contains retired updater marker: \(marker)")
            }
        }
    }
}
