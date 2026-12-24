import FormatChefCore
import Foundation
import Testing
@testable import FormatChef

/// Texts the compiler can't see, because the app looks them up by a value: a catalog sync drops them unless they are kept by hand.
@MainActor
struct LocalizationTests {
    private static let missing = "\u{0}missing"

    private func vietnamese() throws -> Bundle {
        try #require(Bundle.main.path(forResource: "vi", ofType: "lproj").flatMap(Bundle.init(path:)))
    }

    @Test func builtInPresetsHaveVietnameseNames() throws {
        let bundle = try vietnamese()
        #expect(Preset.builtIn.map(\.name).filter { bundle.localizedString(forKey: $0, value: Self.missing, table: nil) == Self.missing } == [])
    }

    @Test func theCatalogHasVietnameseForEveryText() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FormatChefApp/Resources/Localizable.xcstrings")
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let untranslated = strings.filter { key, entry in !key.isEmpty && (entry["localizations"] as? [String: Any])?["vi"] == nil }.keys
        #expect(strings.count > 200 && untranslated.sorted() == [])
    }

    @Test func everyBuiltInPresetSaysWhatItIsFor() {
        #expect(Preset.builtIn.filter { !$0.isUnderASize && $0.note == nil }.map(\.id) == [])
    }
}
