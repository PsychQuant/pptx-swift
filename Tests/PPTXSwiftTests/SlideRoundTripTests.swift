import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// What reading a presentation and saving it again must keep around the
/// slides' shapes: speaker notes, slide order, hidden slides, white-space-only
/// runs — and what it must not keep, the pictures of deleted slides.
struct SlideRoundTripTests {

    // MARK: - Fixtures

    private static func textSlide(_ text: String, notes: String? = nil) -> Slide {
        let body = TextBody(paragraphs: [TextParagraph(runs: [TextRun(text: text)])])
        var shape = Shape(id: 2, name: "Text", position: Position(x: 914400, y: 914400),
                          size: Size(width: 1828800, height: 914400))
        shape.textBody = body
        return Slide(elements: [.shape(shape)], notes: notes)
    }

    private static func presentation(_ slides: [Slide]) -> Presentation {
        var pres = PptxWriter.createNew()
        pres.slides = slides
        return pres
    }

    /// Writes `presentation`, rewrites one part's text, and reads the result.
    private static func reading(
        _ presentation: Presentation, editing part: String, _ edit: (String) -> String
    ) throws -> Presentation {
        try TemporaryPPTX.written(presentation) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let partURL = package.root.appendingPathComponent(part)
            let before = try String(contentsOf: partURL, encoding: .utf8)
            let after = edit(before)
            try #require(after != before, "the edit did not change \(part)")
            try after.write(to: partURL, atomically: true, encoding: .utf8)
            let edited = TemporaryPPTX.url("edited")
            defer { try? FileManager.default.removeItem(at: edited) }
            try ZipHelper.zip(package.root, to: edited)
            return try PptxReader.read(from: edited)
        }
    }

    private static func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
    }

    // MARK: - Speaker notes

    @Test func `Speaker notes survive a save`() throws {
        let pres = Self.presentation([
            Self.textSlide("one"),
            Self.textSlide("two", notes: "第一段 <&> \"x\"\n\nthird  line "),
            Self.textSlide("three", notes: ""),
            Self.textSlide("four", notes: "last"),
        ])
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            let reread = try PptxReader.read(from: url)
            #expect(reread.slides.map(\.notes) == [nil, "第一段 <&> \"x\"\n\nthird  line ", nil, "last"])
        }
    }

    @Test func `Each notes page is linked to its slide and to the notes master`() throws {
        let pres = Self.presentation([Self.textSlide("one"), Self.textSlide("two", notes: "n2"), Self.textSlide("three", notes: "n3")])
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            func targets(of part: String) throws -> [String] {
                try package.relationships(of: part).compactMap { package.resolve($0, from: part) }.sorted()
            }
            #expect(try targets(of: "ppt/slides/slide1.xml") == ["ppt/slideLayouts/slideLayout1.xml"])
            #expect(try targets(of: "ppt/slides/slide3.xml") == ["ppt/notesSlides/notesSlide2.xml", "ppt/slideLayouts/slideLayout1.xml"])
            #expect(try targets(of: "ppt/notesSlides/notesSlide2.xml") == ["ppt/notesMasters/notesMaster1.xml", "ppt/slides/slide3.xml"])
            #expect(try targets(of: "ppt/notesMasters/notesMaster1.xml") == ["ppt/theme/theme2.xml"])

            // The master is listed in presentation.xml, before the slides.
            let children = try #require(try package.xml("ppt/presentation.xml").rootElement()?.children).compactMap(\.localName)
            #expect(children.prefix(3) == ["sldMasterIdLst", "notesMasterIdLst", "sldIdLst"])
            let ids = try package.relationshipReferences(in: "ppt/presentation.xml")
            let rels = try package.relationships(of: "ppt/presentation.xml")
            #expect(ids.count == 5)
            #expect(ids.dropFirst().first.flatMap { id in rels.first { $0.id == id } }?.type.hasSuffix("/notesMaster") == true)
        }
    }

    @Test func `A picture and notes on one slide get different relationship ids`() throws {
        var pres = Self.presentation([Self.textSlide("one", notes: "n")])
        pres.images = [MediaFile(id: "p.png", fileName: "p.png", data: try GeneratedImage.png(width: 4, height: 4))]
        pres.slides[0].elements.append(.picture(Picture(
            id: 3, name: "P", position: Position(x: 0, y: 0), size: Size(width: 914400, height: 914400),
            imageRelationshipId: "rId9", mediaFileName: "p.png")))
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try package.relationships(of: "ppt/slides/slide1.xml").count == 3)
        }
    }

    @Test func `A presentation without notes gets no notes parts`() throws {
        try TemporaryPPTX.written(Self.presentation([Self.textSlide("one")])) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.partNames().filter { $0.contains("notes") || $0.contains("theme2") } == [])
            let presentationXML = try String(contentsOf: package.root.appendingPathComponent("ppt/presentation.xml"), encoding: .utf8)
            #expect(!presentationXML.contains("notesMaster"))
        }
    }

    @Test func `Every kind of line ending in notes starts a paragraph`() throws {
        let pres = Self.presentation([Self.textSlide("one", notes: "a\r\nb\rc\u{0B}d\u{01}e")])
        try TemporaryPPTX.written(pres) { url in
            let reread = try PptxReader.read(from: url)
            #expect(reread.slides[0].notes == "a\nb\nc\nde")
        }
    }

    /// PowerPoint's own notes pages also hold a page number and a date.
    @Test func `Notes are the notes text, without the page number`() throws {
        let sample = try PptxReader.read(from: Self.fixture("sample1.pptx"))
        #expect(sample.slides.map(\.notes) == [
            "I am the notes of the first slide",
            "These are the notes of the 2nd slide\nTHIS LINE IS BOLD",
        ])
        let comment = try PptxReader.read(from: Self.fixture("comment.pptx"))
        #expect(comment.slides[0].notes == nil)   // only a date and a page number
    }

    /// PowerPoint writes a text body with an equation twice: for itself, and as
    /// a fallback for other programs.
    @Test func `Notes with a fallback are read once`() throws {
        let reread = try Self.reading(Self.presentation([Self.textSlide("one", notes: "n")]), editing: "ppt/notesSlides/notesSlide1.xml") {
            guard let start = $0.range(of: "<p:sp>", options: .backwards), let end = $0.range(of: "</p:sp>", options: .backwards) else { return $0 }
            let body = $0[start.lowerBound..<end.upperBound]
            return $0.replacingCharacters(in: start.lowerBound..<end.upperBound, with: "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Choice Requires=\"p\">\(body)</mc:Choice><mc:Fallback>\(body)</mc:Fallback></mc:AlternateContent>")
        }
        #expect(reread.slides[0].notes == "n")
    }

    @Test func `A notes page without a body placeholder gives its other text`() throws {
        let reread = try Self.reading(Self.presentation([Self.textSlide("one", notes: "kept")]),
                                      editing: "ppt/notesSlides/notesSlide1.xml") {
            $0.replacingOccurrences(of: "<p:ph type=\"body\" idx=\"1\"/>", with: "")
        }
        #expect(reread.slides[0].notes == "kept")
    }

    // MARK: - Slide order

    @Test func `Slides are read in the presentation's order, not by part name`() throws {
        let pres = Self.presentation(["one", "two", "three"].map { Self.textSlide($0, notes: $0) })
        let reread = try Self.reading(pres, editing: "ppt/presentation.xml") { xml in
            xml.replacingOccurrences(of: "r:id=\"rId3\"", with: "r:id=\"x\"")
                .replacingOccurrences(of: "r:id=\"rId5\"", with: "r:id=\"rId3\"")
                .replacingOccurrences(of: "r:id=\"x\"", with: "r:id=\"rId5\"")
        }
        #expect(reread.slides.map { $0.getText() } == ["three", "two", "one"])
        #expect(reread.slides.map(\.notes) == ["three", "two", "one"])
    }

    @Test func `A slide part the presentation does not list is not read`() throws {
        let pres = Self.presentation(["one", "two"].map { Self.textSlide($0) })
        let reread = try Self.reading(pres, editing: "ppt/presentation.xml") {
            $0.replacingOccurrences(of: "<p:sldId id=\"256\" r:id=\"rId3\"/>", with: "")
        }
        #expect(reread.slides.map { $0.getText() } == ["two"])
    }

    @Test func `Without a slide list the part names decide`() throws {
        let pres = Self.presentation((1...11).map { Self.textSlide("\($0)") })
        let reread = try Self.reading(pres, editing: "ppt/presentation.xml") {
            $0.replacingOccurrences(of: #"<p:sldId [^>]*/>"#, with: "", options: .regularExpression)
        }
        #expect(reread.slides.map { $0.getText() } == (1...11).map(String.init))
    }

    // MARK: - Hidden slides

    @Test func `A hidden slide stays hidden`() throws {
        var pres = Self.presentation([Self.textSlide("one"), Self.textSlide("two")])
        pres.slides[1].isHidden = true
        try TemporaryPPTX.written(pres) { url in
            let reread = try PptxReader.read(from: url)
            #expect(reread.slides.map(\.isHidden) == [false, true])
        }
        let shown = try Self.reading(pres, editing: "ppt/slides/slide2.xml") {
            $0.replacingOccurrences(of: "show=\"0\"", with: "show=\"true\"")
        }
        #expect(shown.slides[1].isHidden == false)
        #expect(try PptxReader.read(from: Self.fixture("perf.pptx")).slides.filter(\.isHidden).count == 2)
    }

    // MARK: - White-space-only runs

    @Test(arguments: [" ", "\t", "  \n"])
    func `A run that holds only white space keeps it`(blank: String) throws {
        var slide = Self.textSlide("")
        guard case .shape(var shape) = slide.elements[0] else { return }
        shape.textBody = TextBody(paragraphs: [TextParagraph(runs: [
            TextRun(text: "Hello"), TextRun(text: blank), TextRun(text: "world"),
        ])])
        slide.elements = [.shape(shape)]
        try TemporaryPPTX.written(Self.presentation([slide])) { url in
            let reread = try PptxReader.read(from: url)
            #expect(reread.slides[0].shapes.first?.textBody?.paragraphs.first?.runs.map(\.text) == ["Hello", blank, "world"])
        }
    }

    @Test func `White-space-only text in an element kept as raw XML stays`() throws {
        let raw = "<mc:AlternateContent xmlns:mc=\"http://schemas.openxmlformats.org/markup-compatibility/2006\"><mc:Fallback><p:sp><p:nvSpPr><p:cNvPr id=\"9\" name=\"R\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/><p:txBody><a:bodyPr/><a:p><a:r><a:t>a</a:t></a:r><a:r><a:t> </a:t></a:r><a:r><a:t>b</a:t></a:r></a:p></p:txBody></p:sp></mc:Fallback></mc:AlternateContent>"
        let reread = try Self.reading(Self.presentation([Self.textSlide("one")]), editing: "ppt/slides/slide1.xml") {
            $0.replacingOccurrences(of: "</p:spTree>", with: raw + "</p:spTree>")
        }
        let kept = try #require(reread.slides[0].elements.compactMap { element -> String? in
            if case .raw(let raw) = element { return raw.xml }
            return nil
        }.first)
        #expect(kept.contains("<a:t> </a:t>"))
        #expect(!kept.contains(BlankText.mark))
    }

    @Test func `Only white space after the mark is taken for a marked run`() {
        let mark = BlankText.mark
        #expect(BlankText.restored(mark + " \t") == " \t")
        #expect(BlankText.restored(mark) == mark)
        #expect(BlankText.restored(mark + " a") == mark + " a")
        #expect(BlankText.restored(inXML: "<a:t>\(mark)\n</a:t><a:t>\(mark)x</a:t>") == "<a:t>\n</a:t><a:t>\(mark)x</a:t>")
        func protected(_ xml: String) -> String { String(decoding: BlankText.protected(Data(xml.utf8)), as: UTF8.self) }
        #expect(protected("<a:t xml:space=\"preserve\"> </a:t>") == "<a:t xml:space=\"preserve\">\(mark) </a:t>")
        #expect(protected("<t> </t><a:t/> <a:tab> </a:tab><a:t></a:t>") == "<t>\(mark) </t><a:t/> <a:tab> </a:tab><a:t></a:t>")
        let utf16 = "<a:t> </a:t>".data(using: .utf16)!
        #expect(BlankText.protected(utf16) == utf16)
        #expect(protected("<?xml version=\"1.0\" encoding='utf-8'?><t> </t>").contains(mark))
        #expect(protected("<?xml version=\"1.0\"?><t> </t>").contains(mark))
        let latin = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><t> </t>"
        #expect(protected(latin) == latin)
    }

    @Test func `A slide declared in another encoding keeps its text`() throws {
        let reread = try Self.reading(Self.presentation([Self.textSlide("one"), Self.textSlide("two")]), editing: "ppt/slides/slide1.xml") {
            $0.replacingOccurrences(of: "encoding=\"UTF-8\"", with: "encoding=\"US-ASCII\"")
                .replacingOccurrences(of: "<a:t>one</a:t></a:r>", with: "<a:t>one</a:t></a:r><a:r><a:t> </a:t></a:r><a:r><a:t>more</a:t></a:r>")
        }
        guard case .shape(let shape)? = reread.slides.first?.elements.first else { Issue.record("no shape"); return }
        let runs = shape.textBody?.paragraphs.flatMap(\.runs).map(\.text) ?? []
        #expect(runs.first == "one" && runs.last == "more" && !runs.joined().contains(BlankText.mark))
    }

    // MARK: - Targets from the package root

    @Test func `Relationship targets may start at the package root`() throws {
        let pres = Self.presentation([Self.textSlide("one", notes: "n"), Self.textSlide("two")])
        let expected = try TemporaryPPTX.written(pres) { try PptxReader.read(from: $0) }
        let reread = try Self.reading(pres, editing: "ppt/_rels/presentation.xml.rels") {
            $0.replacingOccurrences(of: "Target=\"", with: "Target=\"/ppt/")
        }
        #expect(reread.slides.map(\.notes) == ["n", nil])
        #expect(reread.theme != nil && reread.theme?.name == expected.theme?.name)
        #expect(reread.slideMasters.count == expected.slideMasters.count && !reread.slideMasters.isEmpty)
    }

    /// OPC names the zip entry as the target spells it; some programs decode it.
    @Test(arguments: ["slide%201", "slide 1"]) func `A part with an escaped name is found under either name`(file: String) throws {
        var pres = Self.presentation([Self.textSlide("one", notes: "n"), Self.textSlide("two")])
        pres.images = [MediaFile(id: "p.png", fileName: "p.png", data: try GeneratedImage.png(width: 4, height: 4))]
        pres.slides[0].elements.append(.picture(Picture(
            id: 3, name: "P", position: Position(x: 0, y: 0), size: Size(width: 914400, height: 914400),
            imageRelationshipId: "rId9", mediaFileName: "p.png")))
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let root = package.root, media = file.replacingOccurrences(of: "slide", with: "p")
            for (from, to) in [("ppt/slides/slide1.xml", "ppt/slides/\(file).xml"),
                               ("ppt/slides/_rels/slide1.xml.rels", "ppt/slides/_rels/\(file).xml.rels"),
                               ("ppt/media/p.png", "ppt/media/\(media).png")] {
                try FileManager.default.moveItem(at: root.appendingPathComponent(from), to: root.appendingPathComponent(to))
            }
            for (part, from, to) in [("ppt/_rels/presentation.xml.rels", "slides/slide1.xml", "slides/slide%201.xml"),
                                     ("ppt/slides/_rels/\(file).xml.rels", "media/p.png", "media/p%201.png")] {
                let partURL = root.appendingPathComponent(part)
                let text = try String(contentsOf: partURL, encoding: .utf8)
                try #require(text.contains(from))
                try text.replacingOccurrences(of: from, with: to).write(to: partURL, atomically: true, encoding: .utf8)
            }
            let edited = TemporaryPPTX.url("edited")
            defer { try? FileManager.default.removeItem(at: edited) }
            try ZipHelper.zip(root, to: edited)
            let reread = try PptxReader.read(from: edited)
            #expect(reread.slides.map(\.notes) == ["n", nil])
            guard case .picture(let picture)? = reread.slides.first?.elements.last else { Issue.record("no picture"); return }
            #expect(picture.mediaFileName == "\(media).png")
        }
    }

    // MARK: - Media of deleted slides

    @Test func `The picture of a deleted slide is not left in the file`() throws {
        func picture(_ id: Int, _ name: String) -> Picture {
            Picture(id: id, name: name, position: Position(x: 0, y: 0), size: Size(width: 914400, height: 914400),
                    imageRelationshipId: "rId9", mediaFileName: name)
        }
        var pres = Self.presentation([Self.textSlide("one"), Self.textSlide("two")])
        pres.images = try ["a.png", "b.png", "c.png"].map {
            MediaFile(id: $0, fileName: $0, data: try GeneratedImage.png(width: 4, height: 4))
        }
        pres.slides[0].elements.append(.picture(picture(3, "a.png")))
        pres.slides[1].elements.append(.picture(picture(3, "b.png")))
        pres.slides[1].elements.append(.group(GroupShape(id: 4, name: "G", elements: [.picture(picture(5, "c.png"))])))

        func media(_ presentation: Presentation) throws -> [String] {
            try TemporaryPPTX.written(presentation) { url in
                let package = try PackageInspector(url)
                defer { package.cleanup() }
                #expect(try package.integrityViolations() == [])
                return try package.partNames().filter { $0.hasPrefix("ppt/media/") }
            }
        }
        #expect(try media(pres) == ["ppt/media/a.png", "ppt/media/b.png", "ppt/media/c.png"])
        try pres.deleteSlide(at: 1)
        #expect(try media(pres) == ["ppt/media/a.png"])
    }

    @Test func `A duplicated slide has its own notes page`() throws {
        var pres = Self.presentation([Self.textSlide("one", notes: "n")])
        _ = try pres.duplicateSlide(at: 0)
        pres.slides[1].notes = "copy"
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try PptxReader.read(from: url).slides.map(\.notes) == ["n", "copy"])
        }
    }
}
