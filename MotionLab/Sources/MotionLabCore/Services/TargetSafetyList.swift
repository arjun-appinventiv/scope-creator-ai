import Foundation

/// Applications MotionLab refuses to target, because synthetic input there could change
/// security settings or reach stored credentials.
public enum TargetSafetyList {
    public static let blockedBundleIdentifiers: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.apple.systempreferences",
        "com.apple.SecurityAgent",
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
        "com.lastpass.LastPass",
        "org.keepassxc.keepassxc",
    ]

    public static func isBlocked(_ target: TargetApplication) -> Bool {
        guard let bundleIdentifier = target.bundleIdentifier else { return false }
        return blockedBundleIdentifiers.contains(bundleIdentifier)
    }
}
