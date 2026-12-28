import Foundation

/// About-menu destinations. Bundle metadata supplies an identifier, never a URL.
package enum ProjectLinks {
    package static let feedbackAddress = "lhyfst@gmail.com"
    package static let feedbackURL: URL = {
        var mail = URLComponents()
        mail.scheme = "mailto"
        mail.path = feedbackAddress
        mail.queryItems = [URLQueryItem(name: "subject", value: "5hSmoo \(QWSVersion.display) feedback")]
        return mail.url!  // All components are defined here, not taken from bundle metadata.
    }()

    package struct GitHubPages {
        package let home: URL
        package var issues: URL { home.appendingPathComponent("issues") }
        package var releases: URL { home.appendingPathComponent("releases") }

        package init?(infoDictionary: [String: Any]?) {
            guard let repository = infoDictionary?["SmooGitHubRepository"] as? String else { return nil }
            let parts = repository.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[1] == "5hSmoo", (1...39).contains(parts[0].utf8.count),
                  parts[0].wholeMatch(of: #/[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/#) != nil,
                  let url = URL(string: "https://github.com/\(repository)") else { return nil }
            home = url
        }
    }
}
