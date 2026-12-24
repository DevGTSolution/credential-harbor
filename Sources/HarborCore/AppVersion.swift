import Foundation

/// "Credential Harbor 1.4.0 (140)" from an Info.plist dictionary, so the Settings header always shows the build that is running.
public func versionLabel(_ info: [String: Any]?) -> String {
    guard let short = info?["CFBundleShortVersionString"] as? String, !short.isEmpty else { return "Credential Harbor" }
    guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return "Credential Harbor \(short)" }
    return "Credential Harbor \(short) (\(build))"
}

/// The CLI's own version line (1.7: harbor --version and help's first line). The CLI is a bare executable, so
/// build-app.sh links an Info.plist into its __TEXT,__info_plist section; a plain `swift build` has none.
public func cliVersionLine(_ info: [String: Any]?) -> String {
    let label = versionLabel(info)
    return label == "Credential Harbor" ? "harbor (Credential Harbor, development build: no version linked in)" : "harbor · \(label)"
}
