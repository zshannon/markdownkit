//
//  MarkdownComponentTests.swift
//  MarkdownEngineTests
//
//  `remark-directive` 4.0.0 syntax, the codec between a directive and its props, and
//  the registry that hosts a SwiftUI view for it.
//
//  Reference implementation and test suite:
//  - https://github.com/remarkjs/remark-directive/tree/23b8f416da165b6ddaa4c5e7e82addaf6dcb96a9
//  - https://github.com/micromark/micromark-extension-directive/blob/d56ea8df2d3308f4f302ac2b260a2b700172f63b/test/index.js
//

import Foundation
@testable import MarkdownEngineCore
import SwiftUI
import Testing

private struct Badge: MarkdownComponent {
    enum Tone: String, Codable { case info, warning }

    static let name = "badge"
    var label: String
    var tone: Tone?
}

private struct Callout: MarkdownComponent {
    static let name = "callout"
    var label: String?
    var tone: Badge.Tone?
}

/// One property of every kind an attribute can hold.
private struct Sampler: MarkdownComponent {
    enum Level: Int, Codable { case high = 2, low = 1 }

    static let name = "sampler"
    var classes: [String] = []
    var code = ""
    var count = 0
    var id: String?
    var isOn = false
    var isOpen: Bool?
    var label: String?
    var level = Level.low
    var ratio = 0.0
}

private struct YouTube: MarkdownComponent {
    static let name = "youtube"
    var autoplay = false
    let id: String
    var label: String?
    var start: Int?
}

// MARK: - Parser

@Suite("Directive syntax")
struct DirectiveSyntaxTests {
    private func blocks(_ text: String) -> [String] {
        BlockParser.parse(text).map { "\($0.kind): \((text as NSString).substring(with: $0.range))" }
    }

    private func directives(_ text: String) -> [MarkdownDirective] {
        sources(text).compactMap(MarkdownDirective.init)
    }

    private func sources(_ text: String) -> [String] {
        MarkdownTokenizer.parseTokensViaAST(in: text).filter(\.kind.isDirective)
            .map { (text as NSString).substring(with: $0.range) }
    }

    @Test func textDirectiveIsOneOpaqueToken() throws {
        let text = "A :badge[**Beta** `x`]{tone=info} b"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
        let token = try #require(tokens.first)
        #expect(tokens.count == 1)
        #expect(token.kind == .textDirective)
        let ns = text as NSString
        #expect(ns.substring(with: token.contentRange) == "**Beta** `x`")
        #expect(token.markerRanges.map(ns.substring) == [":badge[", "]{tone=info}"])
        #expect(directives(text) == [MarkdownDirective(
            attributes: MarkdownDirectiveAttributes(items: [.pair(key: "tone", value: "info")]), form: .text,
            label: "**Beta** `x`", name: "badge",
        )])
    }

    @Test(arguments: [
        (":badge[Beta]", "(:badge[Beta])"),
        (":badge{tone=info}", "**:badge{tone=info}**"),
        (":badge[]", ":badge[]"),
        (":badge{}", ":badge{}"),
        (":badge[a]", ":badge[a]b]"),
        (":badge[a [b] c]", ":badge[a [b] c]"),
        (#":badge[a \] b]"#, #":badge[a \] b]"#),
        (#":badge{title="a } \" b"}"#, #":badge{title="a } \" b"} c}"#),
        (":badge[x]", ":badge[x]{not, valid}"),
        (":badge[x]", "# Title :badge[x]"),
        (":badge[x]", "- [ ] task :badge[x]"),
        (":badge[x]", "| a :badge[x] |"),
        (":badge[x]", "[:badge[x]](u)"),
    ])
    func findsTextDirectives(source: String, text: String) {
        #expect(sources(text) == [source])
    }

    /// Swift says that both spellings are equal, but the ranges are about their UTF-16 units.
    @Test func cachedRangesAreThoseOfTheLiteralText() {
        for label in ["e\u{301}", "\u{E9}", "e\u{301}"] {
            let text = ":badge[\(label)]"
            let length = text.utf16.count
            let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
            #expect(tokens.map(\.range) == [NSRange(location: 0, length: length)])
            #expect(tokens.map(\.contentRange) == [NSRange(location: 7, length: length - 8)])
        }
    }

    @Test(arguments: [
        "10:30", "foo:bar", ":smile:", ":smile:[x]", "a:badge[x]", "9:badge[x]", "_:badge[x]", "in ::badge[x]",
        #"\:badge[x]"#, ":badge", ":badge [x]", ":badge{not, valid}", ":1badge[x]", "`:badge[x]`", ":badge[a\nb]",
    ])
    func proseStaysProse(text: String) {
        #expect(sources(text).isEmpty)
    }

    @Test func leafDirectiveIsALineOfItsOwn() {
        let text = "before\n::youtube[Demo]{id=abc start=42 autoplay}  \nafter"
        #expect(blocks(text) == [
            "paragraph: before\n", "leafDirective: ::youtube[Demo]{id=abc start=42 autoplay}  \n", "paragraph: after",
        ])
        #expect(directives(text) == [MarkdownDirective(
            attributes: MarkdownDirectiveAttributes(items: [
                .pair(key: "id", value: "abc"), .pair(key: "start", value: "42"), .flag("autoplay"),
            ]),
            form: .leaf,
            label: "Demo",
            name: "youtube",
        )])
        #expect(blocks("::rule") == ["leafDirective: ::rule"])
        for text in ["::youtube[Demo] and more", "::youtube[Demo", "::youtube{a,b}", " ::youtube", "::", "::[x]"] {
            #expect(blocks(text) == ["paragraph: \(text)"])
        }
    }

    @Test(arguments: ["\n", "\r\n"])
    func containerKeepsItsBodyVerbatim(newline: String) throws {
        let body = ["Body with **md** and :badge[x]", "", "```", "# not a heading", "::leaf"].joined(separator: newline)
        let source = [":::callout[Heads up]{tone=warning}", body, ":::"].joined(separator: newline)
        let text = "a\(newline)\(source) \(newline)**b**"
        let tokens = MarkdownTokenizer.parseTokensViaAST(in: text)
        #expect(tokens.map(\.kind) == [.containerDirective, .bold])
        let token = try #require(tokens.first)
        let ns = text as NSString
        #expect(ns.substring(with: token.range) == source)
        #expect(ns.substring(with: token.contentRange) == body)
        #expect(token.markerRanges.map(ns.substring) == [":::callout[Heads up]{tone=warning}\(newline)", ":::"])
        #expect(directives(text) == [MarkdownDirective(
            attributes: MarkdownDirectiveAttributes(items: [.pair(key: "tone", value: "warning")]), body: body,
            form: .container,
            label: "Heads up", name: "callout",
        )])
    }

    @Test func onlyEnoughColonsCloseAContainer() {
        let nested = "::::outer\n:::inner\nx\n:::\n::::: \nafter"
        #expect(blocks(nested) == ["containerDirective: ::::outer\n:::inner\nx\n:::\n::::: \n", "paragraph: after"])
        #expect(directives(nested).map(\.body) == [":::inner\nx\n:::"])
        #expect(directives(":::a\n:::").map(\.body) == [""])
        #expect(directives(":::a\n\n:::").map(\.body) == [""])
    }

    /// Like a code fence: opaque to the end of the document, but not a directive yet.
    @Test func unclosedContainerIsNoDirective() {
        for text in [":::callout\n**a**\n::\nb", ":::callout", ":::callout\n", "::::callout\n:::\n"] {
            #expect(blocks(text) == ["containerDirective: \(text)"])
            #expect(MarkdownTokenizer.parseTokensViaAST(in: text).isEmpty)
        }
        #expect(blocks(":::\n") == ["paragraph: :::\n"])
    }

    /// Types `snippet` into a document and deletes it again, one character at a time. Whatever the
    /// caches carry over, each step has to equal a parse from scratch. One at a time, since the
    /// cases share those caches.
    @Test(.serialized, arguments: [
        (":::callout[Heads up]{title=\"a } b\"}\n", "**far** :badge[x]\n\n:::\n\n**end**\n"),
        // Nothing closes it, so every step decides about the rest of the document.
        (":::callout[Heads up]{title=\"a } b\"}\n", "**far**\n\n**further** :badge[x]\n\n# **end**\n"),
        ("\n:::    \n", ":::callout\n**in**<>\n**far**\n\n:::note\n**x**\n:::\n"),
        (":::x\n", "```\n**code**\n```\n:::\n**end** $x+1$\n:::\n"),
        ("::youtube[Demo]{id=abc}\n", "**after**\n"),
        (":", ":::callout\n<>::\n**out**\n::::\n"),
    ])
    func incrementalEditsMatchAColdParse(snippet: String, surroundings: String) {
        let marker = surroundings.range(of: "<>")
        let head = "# Top\n\nIntro *a*\n\n" + surroundings[..<(marker?.lowerBound ?? surroundings.startIndex)]
        let tail = surroundings[(marker?.upperBound ?? surroundings.startIndex)...]
        let typed = (0 ... snippet.count).map { head + snippet.prefix($0) + tail }
        let steps = typed + typed.reversed()
        func parse(_ text: String) -> ([Block], [NSRange]) {
            (BlockParser.parse(text), MarkdownTokenizer.parseTokensViaAST(in: text).map(\.range))
        }
        let cold = steps.map { text in
            _ = parse("")
            return parse(text)
        }
        _ = parse("")
        for (text, expected) in zip(steps, cold) {
            let warm = parse(text)
            #expect(warm.0 == expected.0, "\(text)")
            #expect(warm.1 == expected.1, "\(text)")
        }
    }

    @Test func theCensusCountsTheFencesThatMatter() {
        func fences(_ text: String) -> [Int] { FenceCensus(in: text as NSString).directives }
        #expect(fences("a\n:::note[A]{b=1}\nx\n:::\n::::x\n::::: \n") == [3, -3, 4, -5])
        // Neither text that isn't a fence nor a body in between makes a difference.
        #expect(fences("::leaf\n :::note\na :::\n:::note and more\n:::[x]\n::\n10:::30") == [])
        #expect(fences(":::note\nx\n:::") == fences(":::other{y}\nx\ny\nz\n:::"))
        #expect(fences(":::note[A\n") != fences(":::note[A]\n"))
        #expect(FenceCensus(in: "```\n:::\n```") == FenceCensus(backticks: 2, directives: [-3]))
    }

    @Test(arguments: [
        (true, ":badge[x]{|"), (true, "a :badge{id=|"), (true, "::leaf[a ] b]{title=\"|\"}"), (true, ":x{a=\"}\" b=|"),
        (true, ":x{a='}|"), (false, ":badge[x|]{}"), (false, ":badge[x]{a=1}|"), (false, "{|"), (false, "a: {|"),
        (false, ":1x{|"), (false, ":x{a\n|"), (false, "|:x{a}"),
    ])
    func attributesAreKnownBeforeTheirBraceCloses(isInside: Bool, text: String) {
        let caret = (text as NSString).range(of: "|").location
        let source = text.replacingOccurrences(of: "|", with: "") as NSString
        #expect(MarkdownDirective.isInAttributes(at: caret, in: source) == isInside)
    }

    @Test func containerFencesForceAFullReparse() {
        func hasDelimiter(_ text: String, _ location: Int) -> Bool {
            BlockParser.hasBlockDelimiter(Array(text.utf16), location, location)
        }
        #expect(hasDelimiter("a\n:::note\nb", 3))
        // The label decides whether the line is a fence, however long it is.
        #expect(hasDelimiter("a\n:::note[a long label]\nb", 22))
        #expect(!hasDelimiter("a\n:::note[a long label]\nb", 25))
        #expect(!hasDelimiter("a :: b", 3))
    }

    @MainActor
    @Test func unregisteredDirectivesArePlainText() {
        let text = ":::note[*a*]\n**b**\n:::\n::leaf{#x}\nsee :badge[**c**]"
        #expect(MarkdownHTML.body(for: text) == """
        <p>:::note[*a*]<br>**b**<br>:::</p>
        <p>::leaf{#x}</p>
        <p>see :badge[**c**]</p>

        """)
        #expect(MarkdownFormatting.inlineStyles(for: NSRange(location: 15, length: 0), in: text).isEmpty)
    }
}

// MARK: - Codec

@Suite("Directive codec")
struct DirectiveCodecTests {
    private func decode<Props: MarkdownComponent>(_ type: Props.Type, _ source: String) throws -> Props {
        try MarkdownDirectiveDecoder().decode(type, from: #require(MarkdownDirective(source: source)))
    }

    private func encode(
        _ props: some MarkdownComponent, body: String = "", form: MarkdownDirective.Form = .leaf,
    ) throws -> String {
        try MarkdownDirectiveEncoder().encode(props, body: body, form: form).markdown()
    }

    @Test func readsAndWritesEveryForm() throws {
        let badge = Badge(label: "Beta", tone: .info)
        #expect(try decode(Badge.self, ":badge[Beta]{tone=info}") == badge)
        #expect(try encode(badge, form: .text) == ":badge[Beta]{tone=info}")

        let video = YouTube(autoplay: true, id: "abc", label: "Demo", start: 42)
        #expect(try decode(YouTube.self, "::youtube[Demo]{id=abc start=42 autoplay}") == video)
        #expect(try encode(video) == "::youtube[Demo]{autoplay id=abc start=42}")

        let callout = Callout(label: "Heads up", tone: .warning)
        #expect(try decode(Callout.self, ":::callout[Heads up]{tone=warning}\nBody\n:::") == callout)
        #expect(try encode(callout, body: "Body", form: .container) == ":::callout[Heads up]{tone=warning}\nBody\n:::")
    }

    /// The property's type decides how the text is read.
    @Test func typesDecideWhatAnAttributeMeans() throws {
        let sampler = try decode(
            Sampler.self,
            #"::sampler{code=0123 count=0123 ratio=2 level=2 isOn=true isOpen=false id="a b" unknown=x other}"#,
        )
        #expect(sampler == Sampler(
            code: "0123", count: 123, id: "a b", isOn: true, isOpen: false, level: .high, ratio: 2,
        ))
    }

    @Test func labelIdAndClassShortcutsHaveKeys() throws {
        let head = "count=1 level=1 ratio=0"
        let sampler = try decode(Sampler.self, #"::sampler[A \[b\] *c*]{code #intro .a.b class="c d" .e \#(head)}"#)
        #expect(sampler.classes == ["a", "b", "c", "d", "e"])
        #expect(sampler.code == "")
        #expect(sampler.id == "intro")
        #expect(sampler.label == "A [b] *c*")
        #expect(try decode(Badge.self, ":badge[a]{label=b}").label == "b")

        struct Styled: MarkdownComponent {
            static let name = "styled"
            let `class`: String
        }
        #expect(try decode(Styled.self, "::styled{.a .b}") == Styled(class: "a b"))
        #expect(try decode(Styled.self, encode(Styled(class: "a b"))) == Styled(class: "a b"))
    }

    @Test(arguments: [
        ("{id=a}", false, nil), ("{id=a isOn isOpen}", true, true), ("{id=a isOn=true isOpen=true}", true, true),
        ("{id=a isOn=false isOpen=false}", false, false),
    ] as [(String, Bool, Bool?)])
    func boolsAreFlags(attributes: String, isOn: Bool, isOpen: Bool?) throws {
        struct Flags: MarkdownComponent {
            static let name = "flags"
            let isOn: Bool
            let isOpen: Bool?
        }
        let flags = try decode(Flags.self, "::flags\(attributes)")
        #expect(flags == Flags(isOn: isOn, isOpen: isOpen))
        #expect(try decode(Flags.self, encode(flags)) == flags)
    }

    @Test func onlyWhatIsSetIsWritten() throws {
        struct Rule: MarkdownComponent {
            static let name = "rule"
            var isWide: Bool?
        }
        #expect(try encode(Rule()) == "::rule")
        #expect(try encode(Rule(isWide: true)) == "::rule{isWide}")
        #expect(try encode(Rule(isWide: false)) == "::rule{isWide=false}")
        // Without a label or attributes it would be prose.
        #expect(try encode(Rule(), form: .text) == ":rule{}")
    }

    /// What only directives have stays out of the attributes of images and links.
    @Test func onlyDirectivesHaveFlagsJoinedShortcutsAndSingleQuotes() throws {
        let source = "{autoplay id=abc start=42 .a.b#c title='x y' loop}"
        #expect(MarkdownAttributes(source: source) == nil)
        let attributes = try #require(MarkdownDirectiveAttributes(source: source))
        #expect(attributes.items == [
            .flag("autoplay"), .pair(key: "id", value: "abc"), .pair(key: "start", value: "42"),
            .class("a"), .class("b"), .id("c"), .pair(key: "title", value: "x y"), .flag("loop"),
        ])
        #expect(attributes.markdown() == #"{autoplay id=abc start=42 .a .b #c title="x y" loop}"#)
        #expect(MarkdownDirectiveAttributes(source: attributes.markdown()) == attributes)
        for invalid in ["{a,b}", "{a=}", #"{a="b}"#, "{.}", "{a b", "{=b}"] {
            #expect(MarkdownDirectiveAttributes(source: invalid) == nil, "\(invalid)")
        }
    }

    @Test func quotedValuesResolveCharacterReferences() throws {
        let source = ##"{t="&quot;a&quot; \"b\" &amp;quot; &copy; &#33;&#x21;" u=&quot;}"##
        let attributes = try #require(MarkdownDirectiveAttributes(source: source))
        #expect(attributes.items == [
            .pair(key: "t", value: #""a" "b" &quot; &copy; !!"#), .pair(key: "u", value: "&quot;"),
        ])
        #expect(MarkdownDirectiveAttributes(source: attributes.markdown()) == attributes)
    }

    @Test(arguments: [
        ("plain", "plain"), ("", #""""#), ("a b", #""a b""#), (#"say "hi""#, #""say &quot;hi&quot;""#),
        ("a=1", #""a=1""#), ("{x}", #""{x}""#), ("it's", #""it's""#), ("<b>", #""<b>""#), (
            "a?b=1&c=2",
            #""a?b=1&c=2""#,
        ),
        ("&quot;", #""&amp;quot;""#), ("a&copy", #""a&amp;copy""#), ("&copy; &amp;", #""&amp;copy; &amp;amp;""#), (
            #"C:\dir\"#,
            #"C:\dir\"#,
        ),
        (#"\d+ \"#, #""\d+ &#92;""#), (#"\" x"#, #""\&quot; x""#), ("a\r\nb", #""a&#13;&#10;b""#), (
            "a\u{2028}b",
            #""a&#8232;b""#,
        ),
        ("héllo 🎉", #""héllo 🎉""#),
    ])
    func valuesSurviveQuoting(value: String, written: String) throws {
        let sampler = Sampler(code: value)
        for form in [MarkdownDirective.Form.leaf, .text] {
            let source = try encode(sampler, form: form)
            #expect(source.contains("{code=\(written) "))
            let tokens = MarkdownTokenizer.parseTokensViaAST(in: source)
            #expect(tokens.map(\.range) == [NSRange(location: 0, length: source.utf16.count)])
            #expect(try decode(Sampler.self, source) == sampler)
        }
    }

    @Test(arguments: [
        ("Beta", "[Beta]"), ("a ] b", #"[a \] b]"#), ("[x](y)", #"[\[x\](y)]"#), (#"\"#, #"[\\]"#), (
            #"\[ \* \\ "#,
            #"[\\\[ \* \\\ ]"#,
        ),
        ("*a* `b", "[*a* `b]"),
    ])
    func labelsSurviveEscaping(label: String, written: String) throws {
        for form in [MarkdownDirective.Form.leaf, .text] {
            let source = try encode(Badge(label: label), form: form)
            #expect(source.hasSuffix("badge\(written)"))
            #expect(MarkdownTokenizer.parseTokensViaAST(in: source).count == 1)
            #expect(try decode(Badge.self, source).label == label)
        }
    }

    /// Brackets have no way to hold these.
    @Test(arguments: ["", "a\nb"])
    func labelsWithoutABracketFormBecomeAttributes(label: String) throws {
        let source = try encode(Badge(label: label), form: .text)
        #expect(source.hasPrefix(":badge{label="))
        #expect(try decode(Badge.self, source).label == label)
    }

    @Test func everyKindOfPropertyRoundTrips() throws {
        for sampler in [
            Sampler(),
            Sampler(
                classes: ["wide", "md:w-1/2", "dark"], code: "0123", count: -7, id: "x", isOn: true, isOpen: false,
                label: "L", level: .high, ratio: 1.5e-9,
            ),
            Sampler(count: 1, isOpen: true, ratio: 1),
        ] {
            #expect(try decode(Sampler.self, encode(sampler)) == sampler)
        }
        #expect(try encode(Sampler(classes: ["wide", "md:w-1/2"])).contains(#".wide class=md:w-1/2 "#))
    }

    @Test(arguments: [
        (MarkdownDirectiveError(attribute: "id", reason: .missing), "::youtube{start=1}"),
        (
            MarkdownDirectiveError(attribute: "start", reason: .invalid(type: "Int", value: "abc")),
            "::youtube{id=a start=abc}",
        ),
        (MarkdownDirectiveError(attribute: "start", reason: .invalid(type: "Int", value: "")), "::youtube{id=a start}"),
        (MarkdownDirectiveError(
            attribute: "autoplay", reason: .invalid(type: "Bool", value: "yes"),
        ), "::youtube{id=a autoplay=yes}"),
    ])
    func errorsNameTheirAttribute(error: MarkdownDirectiveError, source: String) {
        #expect(throws: error) { try decode(YouTube.self, source) }
    }

    @Test func errorsExplainThemselves() throws {
        let tone = try #require(throws: MarkdownDirectiveError.self) { try decode(Badge.self, ":badge[a]{tone=loud}") }
        #expect(tone.localizedDescription == "“tone” is “loud”, which is not a valid Tone.")
        let id = try #require(throws: MarkdownDirectiveError.self) { try decode(YouTube.self, "::youtube") }
        #expect(id.localizedDescription == "“id” is missing.")

        struct Nested: MarkdownComponent {
            static let name = "nested"
            var ids: [Int]
        }
        let read = try #require(throws: MarkdownDirectiveError.self) { try decode(Nested.self, "::nested{ids=1}") }
        #expect(read.attribute == "ids")
        let written = try #require(throws: MarkdownDirectiveError.self) { try encode(Nested(ids: [1])) }
        #expect(written == MarkdownDirectiveError(attribute: "ids", reason: .unsupported(type: "Array<Int>")))
    }

    @Test(arguments: [
        ("plain", ":::"), ("", ":::"), (":a[x]\n::b", ":::"), (":::\n", "::::"), (":::a\nx\n:::", "::::"),
        ("  :::::", "::::::"), ("x\r\n:::: y\r\n", ":::::"), ("a ::: b", ":::"),
    ])
    func noBodyClosesItsOwnFence(body: String, fence: String) throws {
        let source = try encode(Callout(tone: .info), body: body, form: .container)
        #expect(source == "\(fence)callout{tone=info}\n\(body)\n\(fence)")
        #expect(MarkdownDirective(source: source)?.body == body)
        #expect(MarkdownTokenizer.parseTokensViaAST(in: source + "\nafter").map(\.range) == [
            NSRange(location: 0, length: source.utf16.count),
        ])
    }
}

// MARK: - Registry and hosts

@MainActor
@Suite("Component registry")
struct ComponentRegistryTests {
    /// What the hosted views and the editor behind them heard.
    @MainActor
    private final class Probe {
        var actions: MarkdownComponentActions {
            MarkdownComponentActions(
                replaceSource: { [weak self] in self?.sources.append($0) },
                revealSource: { [weak self] in self?.reveals += 1 },
            )
        }

        var component: MarkdownComponentContext<Badge>?
        var container: MarkdownContainerContext<Callout>?
        var renders: [String] = []
        var reveals = 0
        var sources: [String] = []
        var states: [UUID] = []
    }

    /// Reports the identity SwiftUI gave it, which only survives an update in place.
    private struct Remembering: View {
        @State private var identity = UUID()
        let probe: Probe
        let title: String

        var body: some View {
            probe.states.append(identity)
            probe.renders.append(title)
            return Text(title)
        }
    }

    private func directive(_ source: String) throws -> MarkdownDirective {
        try #require(MarkdownDirective(source: source))
    }

    private func layOut(_ host: any HostedComponentBox) {
        #if os(macOS)
            host.viewController.view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            host.viewController.view.layoutSubtreeIfNeeded()
        #else
            host.viewController.view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            host.viewController.view.layoutIfNeeded()
        #endif
    }

    /// None of the closures needs a type annotation, however much it takes.
    @Test func closureArityPicksTheForm() throws {
        let showsVideo = true
        let editor = NativeTextViewWrapper(text: .constant("")).components {
            Component(Badge.self) { badge in Text(badge.label) }
            if showsVideo {
                Component(YouTube.self) { video, context in
                    Text(video.id)
                    Button("Edit") { context.startEditing() }
                }
            }
            Component(Callout.self) { callout, body, context in
                Text(callout.label ?? "")
                Button(body) { context.update(callout, body: "") }
            }
            for _ in 0 ..< 1 { Component(Sampler.self) { Text($0.code) } }
        }
        let registry = try #require(editor.componentRegistry)
        #expect(try registry[directive(":badge[x]")]?.isContainer == false)
        #expect(try registry[directive("::badge[x]")]?.name == "badge")
        #expect(try registry[directive("::youtube{id=a}")] != nil)
        #expect(try registry[directive("::sampler")] != nil)
        #expect(try registry[directive(":::callout\n:::")]?.isContainer == true)
        #expect(try registry[directive(":::badge\n:::")] == nil)
        #expect(try registry[directive("::callout")] == nil)
        #expect(try registry[directive("::unknown")] == nil)
        #expect(NativeTextViewWrapper(text: .constant("")).componentRegistry == nil)
    }

    @Test func oneNameCanHaveBothForms() throws {
        let registry = MarkdownComponentRegistry([
            Component(Badge.self) { Text($0.label) },
            Component(Badge.self) { badge, body, _ in Text(badge.label + body) },
        ])
        #expect(try registry[directive("::badge")]?.isContainer == false)
        #expect(try registry[directive(":::badge\n:::")]?.isContainer == true)
    }

    @Test func onlyAChangedDirectiveRendersAgain() throws {
        let probe = Probe()
        let registration = Component(Callout.self) { callout, body, _ in
            probe.renders.append("\(callout.label ?? ""): \(body)")
            return Text(body)
        }
        let host = try registration.makeHost(directive(":::callout[A]\nx\n:::"), true, probe.actions)
        #expect(probe.renders == ["A: x"])
        // Written differently, but nothing the view shows is different.
        try host.update(directive("::::callout{unknown=1 label=A}\nx\n::::"), isEditable: true)
        #expect(probe.renders == ["A: x"])
        try host.update(directive(":::callout[A]\ny\n:::"), isEditable: true)
        try host.update(directive(":::callout[B]\ny\n:::"), isEditable: true)
        try host.update(directive(":::callout[B]\ny\n:::"), isEditable: false)
        #expect(probe.renders == ["A: x", "A: y", "B: y", "B: y"])
        #expect(throws: MarkdownDirectiveError.self) {
            try host.update(directive(":::callout{tone=loud}\nz\n:::"), isEditable: false)
        }
        #expect(probe.renders.count == 4)
    }

    @Test func updatesAndNewClosuresKeepTheViewsState() throws {
        let probe = Probe()
        func registration(_ prefix: String) -> MarkdownComponentRegistration {
            Component(Badge.self) { badge in Remembering(probe: probe, title: prefix + badge.label) }
        }
        let host = try registration("1 ").makeHost(directive(":badge[a]"), true, probe.actions)
        let controller = host.viewController
        layOut(host)
        try host.update(directive(":badge[b]"), isEditable: true)
        layOut(host)
        // SwiftUI evaluated the editor's body again, so the closure may have captured something new.
        #expect(registration("2 ").refresh(host))
        layOut(host)
        #expect(probe.renders == ["1 a", "1 b", "2 b"])
        #expect(Set(probe.states).count == 1)
        #expect(host.viewController === controller)

        let other = Component(Badge.self) { badge in Text(badge.label) }
        #expect(!other.refresh(host))
        #expect(probe.renders.count == 3)
    }

    @Test func aNestedEditorOutlivesUpdatesOfItsContainer() throws {
        #if os(macOS)
            _ = NSApplication.shared
            func editor(in view: NSView) -> PlatformEditorTextView? {
                view as? PlatformEditorTextView ?? view.subviews.lazy.compactMap(editor).first
            }
        #else
            func editor(in view: UIView) -> PlatformEditorTextView? {
                view as? PlatformEditorTextView ?? view.subviews.lazy.compactMap(editor).first
            }
        #endif
        func registration(fontSize: CGFloat) -> MarkdownComponentRegistration {
            Component(Callout.self) { callout, body, context in
                Text(callout.label ?? "")
                NativeTextViewWrapper(
                    text: Binding(get: { body }, set: { context.update(callout, body: $0) }), fontSize: fontSize,
                )
                .components { Component(Badge.self) { Text($0.label) } }
            }
        }
        let probe = Probe()
        let host = try registration(fontSize: 14).makeHost(directive(":::callout[A]\nx\n:::"), true, probe.actions)
        layOut(host)
        let nested = try #require(editor(in: host.viewController.view))
        #expect(nested.string == "x")
        try host.update(directive(":::callout[B]\nx **y**\n:::"), isEditable: true)
        layOut(host)
        #expect(registration(fontSize: 18).refresh(host))
        layOut(host)
        #expect(editor(in: host.viewController.view) === nested)
        #expect(nested.string == "x **y**")
        #expect(nested.baseFont.pointSize == 18)
    }

    @Test func contextsRewriteTheDirectiveFromPropsAlone() throws {
        let probe = Probe()
        let badge = Component(Badge.self) { badge, context in
            probe.component = context
            return Text(badge.label)
        }
        for (source, colons) in [(":badge[a]{tone=info .old #x gone=1}", ":"), ("::badge[a]", "::")] {
            _ = try badge.makeHost(directive(source), true, probe.actions)
            probe.component?.update(Badge(label: "b"))
            #expect(probe.sources.last == "\(colons)badge[b]")
        }
        let callout = Component(Callout.self) { _, body, context in
            probe.container = context
            return Text(body)
        }
        _ = try callout.makeHost(directive(":::callout[a]{gone=1}\nold\n:::"), true, probe.actions)
        probe.container?.update(Callout(tone: .warning), body: "new\n:::\n")
        #expect(probe.sources.last == "::::callout{tone=warning}\nnew\n:::\n\n::::")
        probe.component?.startEditing()
        probe.container?.startEditing()
        #expect(probe.reveals == 2)
    }

    @Test func readOnlyContextsDoNothing() throws {
        let probe = Probe()
        let host = try Component(Badge.self) { badge, context in
            probe.component = context
            return Text(badge.label)
        }.makeHost(directive(":badge[a]"), true, probe.actions)
        #expect(probe.component?.isEditable == true)
        try host.update(directive(":badge[a]"), isEditable: false)
        #expect(probe.component?.isEditable == false)
        _ = try Component(Callout.self) { _, body, context in
            probe.container = context
            return Text(body)
        }.makeHost(directive(":::callout\n:::"), false, probe.actions)
        probe.component?.startEditing()
        probe.component?.update(Badge(label: "b"))
        probe.container?.startEditing()
        probe.container?.update(Callout(), body: "x")
        #expect(probe.reveals == 0)
        #expect(probe.sources.isEmpty)
    }
}

// MARK: - Mounted editor

#if os(macOS)
    @MainActor
    @Suite("Revealed directive in an editor")
    struct RevealedDirectiveTests {
        @Test func revealFollowsItsSourceUntilTheCaretLeaves() {
            _ = NSApplication.shared
            let text = "Intro\n\n::youtube[Demo]{id=abc}\n\nOutro"
            let coordinator = NativeTextViewCoordinator(
                text: .constant(text), fontName: "Helvetica", fontSize: 14, onLinkClick: nil,
            )
            coordinator.componentRegistry = MarkdownComponentRegistry([Component(YouTube.self) { Text($0.id) }])
            let view = NativeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            view.isEditable = true
            view.delegate = coordinator
            coordinator.textView = view
            coordinator.rebuildTextStorageAndStyle(view, from: text)
            func source() -> Int { (view.string as NSString).range(of: "::youtube").location }

            #expect(coordinator.session.component.revealed == nil)
            #expect(coordinator.session.activeTokens.isEmpty)
            view.setSelectedRange(NSRange(location: source() + 12, length: 0))
            #expect(coordinator.session.component.revealed == source())
            #expect(coordinator.session.activeTokens == [0])

            // The first edit moves the directive, the second is inside it.
            insertAwayFromCaret("**New** ", at: 0, in: view)
            #expect(coordinator.session.component.revealed == source())
            view.insertText("!", replacementRange: view.selectedRange())
            #expect(view.string.contains("::youtube[De!mo]"))
            #expect(coordinator.session.component.revealed == source())
            #expect(coordinator.session.activeTokens.count == 1)

            view.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(coordinator.session.component.revealed == nil)
        }

        /// Leaves the caret in the text it was in, as AppKit does.
        private func insertAwayFromCaret(_ string: String, at location: Int, in view: NativeTextView) {
            let range = NSRange(location: location, length: 0)
            guard view.shouldChangeText(in: range, replacementString: string) else { return }
            view.textStorage?.replaceCharacters(in: range, with: string)
            view.didChangeText()
        }
    }
#endif
