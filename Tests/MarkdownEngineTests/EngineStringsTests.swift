//
//  EngineStringsTests.swift
//  MarkdownEngineTests
//
//  The editor's menu titles have Polish translations, and titles without
//  one are shown as written.
//

import Foundation
@testable import MarkdownEngineCore
import Testing

@Suite("Engine strings")
struct EngineStringsTests {
    /// The Polish text for `title`. Xcode's build system compiles the catalog into `pl.lproj`; SwiftPM's native
    /// one (CI's Xcode 26) only copies it, so read the catalog itself then.
    private func polish(_ title: String) throws -> String? {
        if let lproj = EngineStrings.bundle.path(forResource: "pl", ofType: "lproj").flatMap(Bundle.init(path:)) {
            let value = lproj.localizedString(forKey: title, value: "∅", table: nil)
            return value == "∅" ? nil : value
        }
        let url = try #require(EngineStrings.bundle.url(forResource: "Localizable", withExtension: "xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let localizations = strings[title]?["localizations"] as? [String: [String: [String: Any]]]
        return localizations?["pl"]?["stringUnit"]?["value"] as? String
    }

    @Test func everyMenuTitleIsTranslated() throws {
        let missing = try MenuIcons.titles.filter { title in
            try !(title.count == 2 && title.hasPrefix("H")) && polish(title) == nil
        }
        #expect(missing.isEmpty, "No Polish for: \(missing.sorted())")
        #expect(try polish("Delete Row") == "Usuń wiersz")
    }

    @Test func unknownTitlesStayAsWritten() {
        #expect(EngineStrings.localized("Link to Note") == "Link to Note")
    }
}
