import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// A placeholder without its own `a:xfrm` takes its position from the layout,
/// then the master (PsychQuant/macdoc#291 item 4). It used to be read as
/// 0,0,0,0 and written back as an explicit 0 × 0 box.
struct PlaceholderTransformTests {

    private static func fixture(_ name: String) throws -> URL {
        try #require(RealFileTests.fixturePath(name))
    }

    /// `[x, y, cx, cy]` of a shape.
    private static func frame(_ shape: Shape) -> [Int] {
        [shape.position.x, shape.position.y, shape.size.width, shape.size.height]
    }

    /// `[x, y, cx, cy]` of each `p:sp` written to a slide, nil for one with no `a:xfrm`.
    private static func writtenFrames(_ package: PackageInspector, slide: Int) throws -> [[Int]?] {
        let xml = try package.xml("ppt/slides/slide\(slide).xml")
        return try xml.nodes(forXPath: "//*[local-name()='sp']/*[local-name()='spPr']").map { spPr in
            guard let xfrm = try spPr.nodes(forXPath: "*[local-name()='xfrm']").first else { return nil }
            func value(_ child: String, _ attribute: String) throws -> Int {
                let element = try #require(try xfrm.nodes(forXPath: "*[local-name()='\(child)']").first as? XMLElement)
                return try #require(element.attribute(forName: attribute)?.stringValue.flatMap { Int($0) })
            }
            return [try value("off", "x"), try value("off", "y"), try value("ext", "cx"), try value("ext", "cy")]
        }
    }

    /// `sample1.pptx` with `edit` applied to the named parts' text.
    private static func edited(_ parts: [String], _ edit: (String) -> String) throws -> Presentation {
        let unpacked = try ZipHelper.unzip(try fixture("sample1.pptx"))
        defer { ZipHelper.cleanup(unpacked) }
        for part in parts {
            let url = unpacked.appendingPathComponent(part)
            let original = try String(contentsOf: url, encoding: .utf8)
            let text = edit(original)
            try #require(text != original, "the edit must change \(part)")
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        return try PptxReader.read(unpackedPackageAt: unpacked)
    }

    private static func removingTransforms(_ xml: String) -> String {
        xml.replacingOccurrences(of: #"(?s)<a:xfrm.*?</a:xfrm>"#, with: "", options: .regularExpression)
    }

    // MARK: - Reading

    @Test func `The layout positions a placeholder that has no transform`() throws {
        let slide = try PptxReader.read(from: Self.fixture("sample1.pptx")).slides[0]
        #expect(slide.shapes.map(Self.frame) == [[685_800, 2_130_425, 7_772_400, 1_470_025],
                                                 [1_371_600, 3_886_200, 6_400_800, 1_752_600]])
        #expect(slide.shapes.allSatisfy { $0.transformSource == .inherited })
    }

    @Test func `The master positions a placeholder its layout leaves open`() throws {
        // Slide 2's body is `<p:ph idx="1"/>` (type obj); the master's is type body.
        let slide = try PptxReader.read(from: Self.fixture("sample1.pptx")).slides[1]
        #expect(slide.shapes.map(Self.frame) == [[457_200, 274_638, 8_229_600, 1_143_000],
                                                 [457_200, 1_600_200, 8_229_600, 4_525_963]])
        #expect(slide.shapes.allSatisfy { $0.transformSource == .inherited })
    }

    @Test func `A slide number whose index differs in the master still finds it`() throws {
        // idx 12 on the slide and layout, idx 4 on the master.
        let pres = try PptxReader.read(from: Self.fixture("perf.pptx"))
        let number = try #require(pres.slides[6].shapes.first { $0.placeholder == .slideNumber })
        #expect(Self.frame(number) == [6_858_000, 6_248_400, 1_905_000, 457_200])
    }

    @Test func `A placeholder's own transform wins over the layout's`() throws {
        // The layout's subtitle is 1,752,600 high; the slide's own is 762,000.
        let subtitle = try #require(
            try PptxReader.read(from: Self.fixture("perf.pptx")).slides[0].shapes.first { $0.placeholder == .subtitle })
        #expect(Self.frame(subtitle) == [1_828_800, 3_276_600, 6_400_800, 762_000])
        #expect(subtitle.transformSource == .explicit)
    }

    @Test func `Rotation and flip are inherited with the position`() throws {
        let pres = try Self.edited(["ppt/slideLayouts/slideLayout1.xml"]) {
            $0.replacingOccurrences(of: "<a:xfrm>", with: "<a:xfrm rot=\"1800000\" flipH=\"1\">")
        }
        let title = try #require(pres.slides[0].shapes.first)
        #expect(title.rotation == 1_800_000)
        #expect(title.flipHorizontal)
    }

    @Test func `A picture in a placeholder inherits its position too`() throws {
        let pres = try Self.edited(["ppt/slides/slide1.xml"]) {
            $0.replacingOccurrences(of: "</p:spTree>", with: """
                <p:pic><p:nvPicPr><p:cNvPr id="90" name="Pic"/><p:cNvPicPr/><p:nvPr><p:ph type="pic" idx="1"/></p:nvPr></p:nvPicPr>\
                <p:blipFill><a:blip/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr/></p:pic></p:spTree>
                """)
        }
        let picture = try #require(pres.slides[0].pictures.first)
        let frame: [Int] = [picture.position.x, picture.position.y, picture.size.width, picture.size.height]
        #expect(frame == [1_371_600, 3_886_200, 6_400_800, 1_752_600])
        #expect(picture.transformSource == .inherited)
    }

    // MARK: - Writing

    @Test func `An inherited position is written out, since the written layout is blank`() throws {
        let pres = try PptxReader.read(from: Self.fixture("sample1.pptx"))
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Self.writtenFrames(package, slide: 1) == pres.slides[0].shapes.map(Self.frame))
            #expect(try Self.writtenFrames(package, slide: 2) == pres.slides[1].shapes.map(Self.frame))
        }
    }

    @Test func `Moving an inherited placeholder keeps its other three values`() throws {
        var pres = try PptxReader.read(from: Self.fixture("sample1.pptx"))
        guard case .shape(var title) = pres.slides[0].elements[0] else {
            Issue.record("slide 1 starts with its title")
            return
        }
        title.position.x = 914_400
        #expect(title.transformSource == .explicit)
        pres.slides[0].elements[0] = .shape(title)
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Self.writtenFrames(package, slide: 1)[0] == [914_400, 2_130_425, 7_772_400, 1_470_025])
        }
    }

    @Test func `A placeholder nothing positions is written without a transform until it gets one`() throws {
        var pres = try Self.edited(["ppt/slideLayouts/slideLayout1.xml", "ppt/slideMasters/slideMaster1.xml"],
                                   Self.removingTransforms)
        #expect(pres.slides[0].shapes.map(\.transformSource) == [.missing, .missing])
        let titleId = try #require(pres.slides[0].shapes.first).id
        try pres.slides[0].setGeometry(ofElementId: titleId, xCm: 1, yCm: 2, widthCm: 3, heightCm: 4)
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try Self.writtenFrames(package, slide: 1) == [[360_000, 720_000, 1_080_000, 1_440_000], nil])
        }
    }

    @Test func `An explicit zero transform stays zero`() throws {
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.shape(Shape(id: 2, name: "Title", placeholder: .title))]
        try TemporaryPPTX.written(pres) { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Self.writtenFrames(package, slide: 1) == [[0, 0, 0, 0]])
            #expect(try PptxReader.read(from: url).slides[0].shapes.first?.transformSource == .explicit)
        }
    }

    @Test func `Every placeholder of the real files has a size`() throws {
        for file in ["sample1.pptx", "shapes.pptx", "perf.pptx", "header.pptx", "comment.pptx"] {
            for (index, slide) in try PptxReader.read(from: Self.fixture(file)).slides.enumerated() {
                for shape in slide.shapes where shape.placeholder != nil {
                    #expect(shape.size.width > 0 && shape.size.height > 0, "\(file) slide \(index + 1) \(shape.name)")
                }
            }
        }
    }
}
