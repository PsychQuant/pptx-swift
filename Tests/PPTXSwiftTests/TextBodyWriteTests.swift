import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// A text box built in code must come out the way it was described: the East
/// Asian font of a run (`a:ea`), and the text frame's `a:bodyPr` attributes
/// (wrap, anchor, insets, autofit). Before this, the writer emitted only
/// `a:latin` and always a bare `<a:bodyPr/>`, so CJK text fell back to the
/// theme font and every box was top-anchored with default insets.
struct TextBodyWriteTests {

    private static func presentation(_ body: TextBody) -> Presentation {
        var pres = PptxWriter.createNew()
        pres.slides = [Slide(elements: [
            .shape(Shape(id: 2, name: "Box", geometry: .roundRect,
                         position: Position(x: 100, y: 200), size: Size(width: 3_000_000, height: 1_000_000),
                         textBody: body)),
        ])]
        return pres
    }

    private static func slideXML(_ pres: Presentation, _ label: String) throws -> XMLDocument {
        let url = TemporaryPPTX.url(label)
        defer { try? FileManager.default.removeItem(at: url) }
        try PptxWriter.write(pres, to: url)
        let package = try PackageInspector(url)
        defer { package.cleanup() }
        return try package.xml("ppt/slides/slide1.xml")
    }

    private static func attribute(_ doc: XMLDocument, _ xpath: String, _ name: String) throws -> String? {
        (try doc.nodes(forXPath: xpath).first as? XMLElement)?.attribute(forName: name)?.stringValue
    }

    @Test func eastAsianFontIsWrittenAfterLatin() throws {
        var props = TextRunProperties()
        props.fontName = "Arial"
        props.eastAsianFontName = "Microsoft JhengHei"
        let body = TextBody(paragraphs: [TextParagraph(runs: [TextRun(text: "研究目的 PRS", properties: props)])])
        let doc = try Self.slideXML(Self.presentation(body), "ea-font")

        #expect(try Self.attribute(doc, "//*[local-name()='rPr']/*[local-name()='latin']", "typeface") == "Arial")
        #expect(try Self.attribute(doc, "//*[local-name()='rPr']/*[local-name()='ea']", "typeface") == "Microsoft JhengHei")
        // CT_TextCharacterProperties order: latin, then ea.
        let children = (try doc.nodes(forXPath: "//*[local-name()='rPr']/*").compactMap { ($0 as? XMLElement)?.localName })
        #expect(children == ["latin", "ea"])
    }

    @Test func runWithoutEastAsianFontWritesNoEaElement() throws {
        var props = TextRunProperties()
        props.fontName = "Arial"
        let body = TextBody(paragraphs: [TextParagraph(runs: [TextRun(text: "abc", properties: props)])])
        let doc = try Self.slideXML(Self.presentation(body), "no-ea-font")
        #expect(try doc.nodes(forXPath: "//*[local-name()='rPr']/*[local-name()='ea']").isEmpty)
    }

    @Test func bodyPropertiesAreWritten() throws {
        var bodyProps = BodyProperties()
        bodyProps.wrap = "square"
        bodyProps.anchor = "ctr"
        bodyProps.autoFit = .shrinkText
        bodyProps.margins = TextMargins(top: 36000, bottom: 36000, left: 72000, right: 72000)
        let body = TextBody(paragraphs: [TextParagraph(text: "x")], bodyProperties: bodyProps)
        let doc = try Self.slideXML(Self.presentation(body), "body-pr")

        let bodyPr = "//*[local-name()='txBody']/*[local-name()='bodyPr']"
        #expect(try Self.attribute(doc, bodyPr, "wrap") == "square")
        #expect(try Self.attribute(doc, bodyPr, "anchor") == "ctr")
        #expect(try Self.attribute(doc, bodyPr, "tIns") == "36000")
        #expect(try Self.attribute(doc, bodyPr, "bIns") == "36000")
        #expect(try Self.attribute(doc, bodyPr, "lIns") == "72000")
        #expect(try Self.attribute(doc, bodyPr, "rIns") == "72000")
        #expect(try doc.nodes(forXPath: bodyPr + "/*[local-name()='normAutofit']").count == 1)
    }

    @Test func noAutoFitWritesNoAutofitElement() throws {
        var bodyProps = BodyProperties()
        bodyProps.autoFit = .noAutoFit
        let body = TextBody(paragraphs: [TextParagraph(text: "x")], bodyProperties: bodyProps)
        let doc = try Self.slideXML(Self.presentation(body), "no-autofit")
        #expect(try doc.nodes(forXPath: "//*[local-name()='bodyPr']/*[local-name()='noAutofit']").count == 1)
    }

    @Test func defaultBodyPropertiesStayABareElement() throws {
        let body = TextBody(paragraphs: [TextParagraph(text: "x")])
        let doc = try Self.slideXML(Self.presentation(body), "bare-body-pr")
        let bodyPr = try #require(try doc.nodes(forXPath: "//*[local-name()='txBody']/*[local-name()='bodyPr']").first as? XMLElement)
        #expect((bodyPr.attributes ?? []).isEmpty)
        #expect((bodyPr.children ?? []).isEmpty)
    }

    @Test func eastAsianFontAndBodyPropertiesRoundTrip() throws {
        var props = TextRunProperties()
        props.fontName = "Arial"
        props.eastAsianFontName = "Microsoft JhengHei"
        var bodyProps = BodyProperties()
        bodyProps.anchor = "ctr"
        bodyProps.autoFit = .shrinkText
        bodyProps.margins = TextMargins(top: 1, bottom: 2, left: 3, right: 4)
        let body = TextBody(paragraphs: [TextParagraph(runs: [TextRun(text: "中", properties: props)])],
                            bodyProperties: bodyProps)
        let url = TemporaryPPTX.url("text-round-trip")
        defer { try? FileManager.default.removeItem(at: url) }
        try PptxWriter.write(Self.presentation(body), to: url)

        let read = try PptxReader.read(from: url)
        let shape = try #require(read.slides.first?.shapes.first)
        let back = try #require(shape.textBody)
        #expect(back.paragraphs.first?.runs.first?.properties.eastAsianFontName == "Microsoft JhengHei")
        #expect(back.bodyProperties.anchor == "ctr")
        #expect(back.bodyProperties.autoFit == .shrinkText)
        #expect(back.bodyProperties.margins?.top == 1)
        #expect(back.bodyProperties.margins?.bottom == 2)
        #expect(back.bodyProperties.margins?.left == 3)
        #expect(back.bodyProperties.margins?.right == 4)
    }
}

/// The package skeleton `PptxWriter` produces must be one PowerPoint opens
/// without repairing. `CT_SlideMaster` requires `p:clrMap`; without it
/// PowerPoint repairs the file on open (LibreOffice and python-pptx do not
/// mind, so nothing else caught it).
struct PackageSkeletonTests {
    @Test func slideMasterDeclaresAColorMapAfterCSld() throws {
        let url = TemporaryPPTX.url("skeleton")
        defer { try? FileManager.default.removeItem(at: url) }
        try PptxWriter.write(PptxWriter.createNew(), to: url)
        let package = try PackageInspector(url)
        defer { package.cleanup() }
        let master = try package.xml("ppt/slideMasters/slideMaster1.xml")
        let children = (master.rootElement()?.children ?? []).compactMap { ($0 as? XMLElement)?.localName }
        #expect(children == ["cSld", "clrMap", "sldLayoutIdLst"])
        let clrMap = try #require(try master.nodes(forXPath: "/*/*[local-name()='clrMap']").first as? XMLElement)
        let expected = ["bg1": "lt1", "tx1": "dk1", "bg2": "lt2", "tx2": "dk2",
                        "accent1": "accent1", "accent2": "accent2", "accent3": "accent3",
                        "accent4": "accent4", "accent5": "accent5", "accent6": "accent6",
                        "hlink": "hlink", "folHlink": "folHlink"]
        for (name, value) in expected {
            #expect(clrMap.attribute(forName: name)?.stringValue == value, "\(name)")
        }
    }
}
