import Foundation

/// Facts about SessionNotch entries in a Claude settings file. The installer (F1.7) uses the same marker.
public enum HookSettings {
    /// An entry is a SessionNotch entry when its command contains this text (AC1.7-10).
    public static let commandMarker = "/SessionNotch/bin/sessionnotch-hook"

    /// True when the settings JSON has at least one hook command with the marker (AC1.3-14). Reads only the
    /// `hooks` object; returns false for any file it cannot parse.
    public static func containsSessionNotchEntry(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return false }
        for case let groups as [Any] in hooks.values {
            for case let group as [String: Any] in groups {
                for case let h as [String: Any] in (group["hooks"] as? [Any]) ?? [] {
                    if let c = h["command"] as? String, c.contains(commandMarker) { return true }
                }
            }
        }
        return false
    }
}
