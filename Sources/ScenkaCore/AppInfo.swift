import Foundation

/// Author and license, shown in the About panel and kept in step with LICENSE.
public enum AppInfo {
    public static let name = "Scenka"
    public static let author = "s3ga"
    public static let email = "s3ga@cyber7.eu"
    public static let license = "MIT"
    public static let year = 2026

    public static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }
}
