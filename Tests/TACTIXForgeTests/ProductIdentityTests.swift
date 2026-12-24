import XCTest
@testable import TACTIXForge

final class ProductIdentityTests: XCTestCase {
    func testIdentityMatchesShippingMetadata() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Support/Info.plist"))
        let metadata = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        for key in ["CFBundleDisplayName", "CFBundleName", "CFBundleExecutable"] {
            XCTAssertEqual(metadata[key] as? String, ProductIdentity.name)
        }
        XCTAssertEqual(metadata["CFBundleIdentifier"] as? String, ProductIdentity.identifier)
        XCTAssertTrue(try XCTUnwrap(metadata["NSHumanReadableCopyright"] as? String).contains(ProductIdentity.company))
        let icon = try XCTUnwrap(metadata["CFBundleIconName"] as? String)
        XCTAssertEqual(metadata["CFBundleIconFile"] as? String, icon)
        let document = root.appendingPathComponent("Support/\(icon).icon/icon.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: document.path))
    }

    func testPreferencesAreMigratedOnceWithoutOverwritingNewChoices() throws {
        let source = UUID().uuidString, destination = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: destination))
        defer {
            defaults.removePersistentDomain(forName: source)
            defaults.removePersistentDomain(forName: destination)
        }
        defaults.setPersistentDomain(["theme": "Dark", "recentProjects": ["/a"], "keyBindings": ["Save": "⌘S"],
                                      "Forge.Exclusions./a": ["generated"], "unrelated": "no"], forName: source)
        defaults.set("Light", forKey: "theme")
        ProductIdentity.migratePreferences(into: defaults, previousDomain: source)
        XCTAssertEqual(defaults.string(forKey: "theme"), "Light")
        XCTAssertEqual(defaults.stringArray(forKey: "recentProjects"), ["/a"])
        XCTAssertEqual(defaults.stringArray(forKey: "TACTIXForge.Exclusions./a"), ["generated"])
        XCTAssertEqual(defaults.dictionary(forKey: "keyBindings")?["Save"] as? String, "⌘S")
        XCTAssertNil(defaults.object(forKey: "unrelated"))
        defaults.removeObject(forKey: "recentProjects")
        ProductIdentity.migratePreferences(into: defaults, previousDomain: source)
        XCTAssertNil(defaults.object(forKey: "recentProjects"))
        XCTAssertNotNil(defaults.persistentDomain(forName: source))
    }
}
