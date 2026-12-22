import Foundation

enum ProductIdentity {
    static let name = "TACTIX Forge"
    static let company = "TACTIX Engineering"
    static let identifier = "com.tactixengineering.forge"

    /// Only copy application-owned preferences. Do not import global defaults,
    /// security bookmarks, Cocoa window state or values already set here.
    static func migratePreferences(into defaults: UserDefaults = .standard,
                                   previousDomain: String = "dev.ziz.Forge") {
        let marker = "didMigratePreferencesV1"
        guard !defaults.bool(forKey: marker) else { return }
        let previous = defaults.persistentDomain(forName: previousDomain) ?? [:]
        let keys: Set<String> = [
            "recentProjects", "keyBindings", "theme", "indent", "fontName", "fontSize",
            "showWhitespace", "caretStyle", "ligatures", "sticky", "minimap", "vim"
        ]
        for (key, value) in previous {
            let destination: String
            if keys.contains(key) { destination = key }
            else if key.hasPrefix("Forge.Exclusions.") || key.hasPrefix("Forge.Indent.") {
                destination = "TACTIX" + key
            } else { continue }
            if defaults.object(forKey: destination) == nil { defaults.set(value, forKey: destination) }
        }
        defaults.set(true, forKey: marker)
    }
}
