//
//  DiagramStylingTests.swift
//  MarkdownEngineTests
//
//  A fenced block a DiagramRenderer supports is drawn as its picture when the caret is elsewhere;
//  anything else stays code.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
@testable import MarkdownEngineCore
import Testing

private struct FakeDiagrams: DiagramRenderer {
    var ready = true
    func supports(language: String) -> Bool { language.lowercased() == "mermaid" }
    func image(language _: String, source _: String, maxWidth _: CGFloat,
               theme _: MarkdownEditorTheme) -> DiagramImage?
    {
        guard ready else { return nil }
        let size = CGSize(width: 300, height: 120)
        #if os(macOS)
            return DiagramImage(image: NSImage(size: size), size: size)
        #else
            return DiagramImage(image: UIGraphicsImageRenderer(size: size).image { _ in }, size: size)
        #endif
    }

    func fingerprint() -> AnyHashable { ready }
}

@MainActor
@Suite("Diagram blocks")
struct DiagramStylingTests {
    private let text = "Intro\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\nOutro\n"

    private func styled(_ text: String, diagrams: any DiagramRenderer, caret: Int = -1,
                        active: Set<Int> = []) -> NSAttributedString
    {
        var configuration = MarkdownEditorConfiguration.default
        configuration.services.diagrams = diagrams
        let font = PlatformFont.systemFont(ofSize: 14)
        let storage = NSMutableAttributedString(string: text)
        let ns = text as NSString
        var paragraphs: [NSRange] = []
        var cursor = 0
        while cursor < ns.length {
            let p = ns.paragraphRange(for: NSRange(location: cursor, length: 0))
            paragraphs.append(p)
            cursor = NSMaxRange(p)
        }
        TextStylingService.applyStyledRanges(
            MarkdownStyler.styleAttributes(text: text, fontName: font.fontName, fontSize: 14, caretLocation: caret,
                                           activeTokenIndices: active, configuration: configuration),
            paragraphs: paragraphs, baseAttributes: [.font: font], to: storage,
        )
        return storage
    }

    private func hasPicture(_ storage: NSAttributedString) -> Bool {
        var found = false
        storage.enumerateAttribute(.latexImage, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if value != nil { found = true }
        }
        return found
    }

    @Test func supportedBlockBecomesAPicture() {
        #expect(hasPicture(styled(text, diagrams: FakeDiagrams())))
    }

    @Test func notReadyStaysCode() {
        #expect(!hasPicture(styled(text, diagrams: FakeDiagrams(ready: false))))
    }

    @Test func noRendererStaysCode() {
        #expect(!hasPicture(styled(text, diagrams: NoOpDiagramRenderer())))
    }

    @Test func otherLanguagesStayCode() {
        #expect(!hasPicture(styled(text.replacingOccurrences(of: "mermaid", with: "swift"), diagrams: FakeDiagrams())))
    }

    @Test func theSourceIsHiddenBehindThePicture() {
        let storage = styled(text, diagrams: FakeDiagrams())
        let at = (text as NSString).range(of: "flowchart").location
        let color = storage.attribute(.foregroundColor, at: at + 1, effectiveRange: nil) as? PlatformColor
        #expect(color == PlatformColor.clear)
    }
}
