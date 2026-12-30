import Foundation

/// The one version source for the app, the CLI and the bundle (review 12-26 v2).
/// `marketing` follows Apple's three-number rule for CFBundleShortVersionString; a pre-release label lives in
/// `prerelease` (and in the Git tag / release notes), never in the bundle's short version.
public enum QWSVersion {
    public static let marketing = "0.5.1"
    #if os(Windows)
    public static let prerelease = "windows-preview.1"
    #else
    public static let prerelease = ""
    #endif

    /// Shown in the app and by `smoo --version`.
    public static var display: String { prerelease.isEmpty ? marketing : "\(marketing)-\(prerelease)" }
}
