import Foundation

/// The line that says which build of the app is running.
public enum AppVersion {
    /// From the app's Info.plist, such as "Version 0.1.0 (build 1a2b3c4)".
    public static func line(_ info: [String: Any]?) -> String {
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        guard let build = info?["CFBundleVersion"] as? String, build != "unknown" else { return "Version \(version)" }
        return "Version \(version) (build \(build))"
    }
}
