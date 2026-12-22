//
//  MarkdownStyler+Diagrams.swift
//  MarkdownEngine
//
//  Fenced blocks a `DiagramRenderer` knows (```mermaid) are drawn as its picture while the caret is
//  elsewhere; with the caret inside, or no picture yet, the block is the code it is.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation

extension MarkdownStyler {
    static func styleDiagrams(_ ctx: StylingContext) -> [StyledRange] {
        var attrs: [StyledRange] = []
        let renderer = ctx.services.diagrams
        for (idx, token) in ctx.tokens.enumerated() where token.kind == .codeBlock && ctx.inScope(token.range) {
            guard !ctx.activeTokenIndices.contains(idx),
                  token.markerRanges.count >= 2,
                  let language = MarkdownTokenizer.extractLanguage(from: token, in: ctx.nsText as String)?
                      .split(whereSeparator: { $0 == " " || $0 == "{" }).first.map(String.init),
                  renderer.supports(language: language) else { continue }
            // A block inside a list or quote isn't standalone; leave it as code.
            guard token.standaloneParagraphRange(in: ctx.nsText) != nil else { continue }

            let source = ctx.nsText.substring(with: token.contentRange)
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            let imageConfig = ctx.configuration.images
            let maxWidth: CGFloat = {
                if let tc = ctx.layoutBridge?.firstTextContainer {
                    let w = tc.size.width - tc.lineFragmentPadding * 2
                    if w > 0, w < imageConfig.unreasonableMaxWidth { return w }
                }
                return imageConfig.fallbackMaxWidth
            }()
            guard let diagram = renderer.image(language: language, source: source, maxWidth: maxWidth,
                                               theme: ctx.configuration.theme) else { continue }

            // Never wider than the page; keep the proportions.
            var size = diagram.size
            if size.width > maxWidth, size.width > 0 {
                size = CGSize(width: maxWidth, height: (size.height * maxWidth / size.width).rounded())
            }
            let before = ctx.nsText.substring(with: token.markerRanges[0])
            let after = ctx.nsText.substring(with: token.markerRanges[1])
            // The code background belongs to the source; the picture brings its own.
            attrs.append((token.range, [.backgroundColor: PlatformColor.clear, .spellingState: 0]))
            _ = appendRenderedStandaloneBlock(
                for: token,
                rawContent: source,
                image: diagram.image,
                imageBounds: CGRect(origin: .zero, size: size),
                paragraphSpacingBefore: imageConfig.paragraphSpacing,
                paragraphSpacing: imageConfig.paragraphSpacing,
                alignment: .center,
                leadingIndent: (max(0, maxWidth - size.width) / 2).rounded(.down),
                mode: .collapsedSource(markerTexts: [before, after]),
                ctx: ctx,
                attrs: &attrs,
            )
        }
        return attrs
    }
}
