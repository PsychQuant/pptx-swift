import Foundation
import OPCScript
import Testing
@testable import PPTXScript

@Suite("presentations as scripts")
struct PresentationScriptTests {
    /// Removed when the test process exits.
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pptx-script-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: PresentationScriptTests.directory) }
        return url
    }()

    static func file(_ suffix: String) -> URL { directory.appendingPathComponent(UUID().uuidString + suffix) }

    static let namespaces = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        + "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" "
        + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\""

    static func shape(_ id: Int, _ name: String, ph: String = "", _ body: String) -> String {
        "<p:sp><p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvSpPr/><p:nvPr>\(ph)</p:nvPr></p:nvSpPr><p:spPr/>"
            + "<p:txBody><a:bodyPr/><a:lstStyle/>\(body)</p:txBody></p:sp>"
    }

    static let title = "<a:p><a:pPr algn=\"ctr\"/><a:r><a:rPr lang=\"en-US\" sz=\"2800\"/><a:t>A &amp; B</a:t></a:r></a:p>"
    static let list = "<a:p><a:pPr lvl=\"1\"/><a:r><a:rPr b=\"1\"/><a:t>To</a:t></a:r><a:r><a:rPr sz=\"1400\"><a:latin typeface=\"X\"/></a:rPr>"
        + "<a:t>gether</a:t></a:r></a:p><a:p><a:r><a:t>second</a:t></a:r><a:br/><a:r><a:t>line</a:t></a:r></a:p>"
    static let empty = "<a:p><a:endParaRPr lang=\"zh-TW\" sz=\"1200\"><a:ea typeface=\"Y\"/></a:endParaRPr></a:p>"

    static var shapes: String {
        shape(2, "Title 1", ph: "<p:ph type=\"title\"/>", title) + shape(3, "List: main", ph: "<p:ph idx=\"1\"/>", list) + shape(4, "Blank", empty)
            + "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"5\" name=\"Group\"/></p:nvGrpSpPr>\(shape(6, "Twin", title))\(shape(7, "Twin", title))</p:grpSp>"
            + "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"8\" name=\"Table\"/></p:nvGraphicFramePr><a:graphic><a:graphicData><a:tbl>"
            + "<a:tr><a:tc gridSpan=\"2\"><a:txBody><a:p><a:r><a:t>wide</a:t></a:r></a:p></a:txBody></a:tc><a:tc hMerge=\"1\"><a:txBody><a:p/></a:txBody></a:tc></a:tr>"
            + "</a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
            + shape(9, "Date", "<a:p><a:fld id=\"{1}\" type=\"datetime1\"><a:t>today</a:t></a:fld></a:p>")
            + "<p:pic><p:nvPicPr><p:cNvPr id=\"10\" name=\"Picture\"/></p:nvPicPr></p:pic>"
    }

    static func slide(_ content: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\r\n<p:sld \(namespaces)><!-- <p:sp> --><p:cSld><p:spTree>\(content)</p:spTree></p:cSld></p:sld>"
    }

    /// Two slides; the one shown first is stored as slide2.xml.
    static func presentation(_ content: String = shapes) throws -> URL {
        let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let files: [(String, String)] = [
            ("[Content_Types].xml", "<Types/>"),
            ("_rels/.rels", "<Relationships><Relationship Id=\"rId1\" Type=\"\(relationships)/officeDocument\" Target=\"/ppt/presentation.xml\"/></Relationships>"),
            ("ppt/presentation.xml", "<p:presentation \(namespaces)><p:sldIdLst><p:sldId id=\"257\" r:id=\"rId2\"/><p:sldId id=\"256\" r:id=\"rId1\"/></p:sldIdLst></p:presentation>"),
            ("ppt/_rels/presentation.xml.rels", "<Relationships><Relationship Id=\"rId1\" Type=\"\(relationships)/slide\" Target=\"slides/slide1.xml\"/>"
                + "<Relationship Id=\"rId2\" Type=\"\(relationships)/slide\" Target=\"slides/slide2.xml\"/></Relationships>"),
            ("ppt/slides/slide1.xml", slide(shape(2, "Other", title))),
            ("ppt/slides/slide2.xml", slide(content)),
        ]
        var package = PackageParts()
        for (path, text) in files { #expect(package.add(.init(path: path, data: Data(text.utf8))) == nil) }
        #expect(package.add(.init(path: "ppt/media/image1.png", data: Data([0x89, 0x50, 0xFF, 0x00, 0x0A]))) == nil)
        #expect(package.add(.init(path: "docProps/bom.xml", data: Data([0xEF, 0xBB, 0xBF] + Array("<x>\u{2028}\u{0}</x>".utf8)))) == nil)
        let url = file(".pptx")
        try package.write(to: url)
        return url
    }

    /// The slide's XML after giving `slots` new values, through a script on disk.
    static func fill(_ slots: [(anchor: String, value: String)]) throws -> String {
        let input = try presentation(), script = file(".mpptx.swift"), output = file(".pptx")
        var parsed = try PresentationScript(presentation: input, slots: slots.enumerated().map { try TextSlot("s\($0)=\($1.anchor)") })
        for (index, slot) in slots.enumerated() { parsed.values["s\(index)"] = slot.value }
        try Data(parsed.source().utf8).write(to: script)
        let result = try PresentationScript.render(script: script, to: output)
        let before = try PackageParts(contentsOf: input), after = try PackageParts(contentsOf: output)
        #expect(after.parts.map(\.path) == before.parts.map(\.path))
        #expect(after.differences(from: before) == result.filledParts)
        #expect(result.filledParts.allSatisfy { $0 == "ppt/slides/slide2.xml" })
        return String(decoding: try #require(after["ppt/slides/slide2.xml"]), as: UTF8.self)
    }

    static let everyAnchor = ["1:name=Title 1", "1:ph=1:p=1", "1:name=List: main:p=2", "1:id=4", "1:id=6", "1:id=8:cell=1,1", "2:id=2"]

    @Test("a script run unchanged gives every part back")
    func unchanged() throws {
        let input = try Self.presentation()
        for slots in [[], Self.everyAnchor] {
            let script = try PresentationScript(presentation: input, slots: slots.enumerated().map { try TextSlot("s\($0)=\($1)") })
            #expect(try PresentationScript(source: script.source()) == script)
            let file = Self.file(".mpptx.swift"), output = Self.file(".pptx")
            // A file saved with CRLF line ends reads the same.
            try Data(script.source().split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\r\n").utf8).write(to: file)
            let result = try PresentationScript.render(script: file, to: output, verifyAgainst: input)
            #expect(result.written == output.path && result.verified == true)
            #expect(result.differingParts.isEmpty && result.filledParts.isEmpty)
            #expect(try PackageParts(contentsOf: output) == PackageParts(contentsOf: input))
        }
    }

    @Test("lists the text of shapes and visible cells in the order shown")
    func texts() throws {
        let texts = try PresentationScript.texts(in: Self.presentation())
        #expect(texts.map(\.shapeID) == ["2", "3", "4", "6", "7", "8", "9", "2"])
        #expect(texts.map(\.slide) == [1, 1, 1, 1, 1, 1, 1, 2])
        #expect(texts[0].text == "A & B")
        #expect(texts[0].placeholder == "0")
        #expect(texts[1].text == "Together\nsecond\u{B}line")
        #expect(texts[5].cell == .init(row: 1, column: 1))
        #expect(texts[6].text == "today")
    }

    @Test("a new value keeps the paragraph's properties and the longest run's format")
    func fills() throws {
        #expect(try Self.fill([("1:ph=0", "1 <\u{338} 2 & \"三\"")])
            == Self.slide(Self.shapes.replacingFirst("A &amp; B", with: "1 &lt;\u{338} 2 &amp; \"三\"")))
        let long = "<a:rPr sz=\"1400\"><a:latin typeface=\"X\"/></a:rPr>"
        #expect(try Self.fill([("1:id=3:p=1", "new\u{B}line")]) == Self.slide(Self.shapes.replacingFirst(
            Self.list.prefix(upTo: Self.list.range(of: "<a:p><a:r><a:t>second")!.lowerBound),
            with: "<a:p><a:pPr lvl=\"1\"/><a:r>\(long)<a:t>new</a:t></a:r><a:br>\(long)</a:br><a:r>\(long)<a:t>line</a:t></a:r></a:p>")))
    }

    @Test("an empty text takes the format it is waiting with, and an emptied one keeps its own")
    func empties() throws {
        #expect(try Self.fill([("1:id=4", "填")]).contains(
            "<a:p><a:r><a:rPr lang=\"zh-TW\" sz=\"1200\"><a:ea typeface=\"Y\"/></a:rPr><a:t>填</a:t></a:r><a:endParaRPr lang=\"zh-TW\" sz=\"1200\">"))
        #expect(try Self.fill([("1:ph=0", "")]).contains("<a:p><a:pPr algn=\"ctr\"/><a:endParaRPr lang=\"en-US\" sz=\"2800\"/></a:p>"))
    }

    @Test("more lines repeat the last paragraph, fewer remove the ones left over")
    func paragraphs() throws {
        let second = "<a:p><a:r><a:t>second</a:t></a:r><a:br/><a:r><a:t>line</a:t></a:r></a:p>"
        #expect(try Self.fill([("1:id=3", "Together\nsecond\u{B}line\nthird")])
            == Self.slide(Self.shapes.replacingFirst(second, with: second + "<a:p><a:r><a:t>third</a:t></a:r></a:p>")))
        #expect(try Self.fill([("1:id=3", "Together")]) == Self.slide(Self.shapes.replacingFirst(second, with: "")))
    }

    @Test("several slots on one slide, a table cell among them")
    func several() throws {
        let slide = try Self.fill([("1:id=8:cell=1,1", "cell"), ("1:id=7", "seven"), ("1:id=3:p=2", "two")])
        for text in ["<a:t>cell</a:t>", "<a:t>seven</a:t>", "<a:t>two</a:t>", "<a:t>gether</a:t>"] { #expect(slide.contains(text)) }
    }

    @Test("text in several formats is reported")
    func mixed() throws {
        let slots = try ["a=1:id=3:p=1", "b=1:id=2", "c=1:id=3:p=2"].map(TextSlot.init)
        #expect(try PresentationScript(presentation: Self.presentation(), slots: slots).slotsWithMixedFormatting == ["a"])
    }

    @Test("slots that cannot be honoured are refused by name", arguments: [
        ("let=1:id=2", .invalidName), ("Title=1:id=2", .invalidName), ("a=id=2", .invalidAnchor("id=2")), ("a=0:id=2", .invalidAnchor("0:id=2")),
        ("a=1:id=8:cell=1", .invalidAnchor("1:id=8:cell=1")), ("a=3:id=2", .noSuchSlide(number: 3, count: 2)), ("a=1:id=99", .noSuchShape),
        ("a=1:name=Twin", .ambiguousShape(count: 2)), ("a=1:id=8", .noText), ("a=1:id=8:cell=2,1", .noSuchCell),
        ("a=1:id=8:cell=1,2", .mergedCell), ("a=1:id=2:cell=1,1", .noSuchCell), ("a=1:id=3:p=3", .noSuchParagraph(count: 2)),
        ("a=1:id=9", .unsupportedContent("fld")),
    ] as [(String, TextSlotReason)])
    func refusedSlots(slot: String, reason: TextSlotReason) throws {
        let input = try Self.presentation()
        let name = String(slot.prefix { $0 != "=" })
        #expect(throws: PresentationScriptError.slot(name: name, reason: reason)) {
            try PresentationScript(presentation: input, slots: [TextSlot(slot)])
        }
    }

    @Test("two slots over the same text are refused")
    func overlaps() throws {
        let input = try Self.presentation()
        #expect(throws: PresentationScriptError.slot(name: "b", reason: .overlaps("a"))) {
            try PresentationScript(presentation: input, slots: [TextSlot("a=1:id=3"), TextSlot("b=1:ph=1:p=2")])
        }
        #expect(throws: PresentationScriptError.slot(name: "a", reason: .duplicateName)) {
            try PresentationScript(presentation: input, slots: [TextSlot("a=1:id=3"), TextSlot("a=1:id=2")])
        }
    }

    @Test("values that cannot be stored are refused")
    func refusedValues() throws {
        #expect(throws: PresentationScriptError.slot(name: "s0", reason: .lineBreak)) { try Self.fill([("1:id=3:p=1", "a\nb")]) }
        #expect(throws: PresentationScriptError.slot(name: "s0", reason: .forbiddenCharacter(1))) { try Self.fill([("1:id=2", "\u{1}")]) }
    }

    @Test("an edited script is refused where it no longer says what it does")
    func refusedScripts() throws {
        let script = try PresentationScript(presentation: Self.presentation(), slots: [TextSlot("a=1:id=2"), TextSlot("b=1:id=4")])
        let source = try script.source()
        func refuses(_ text: String, _ replacement: String, _ expected: ScriptReason) {
            let edited = source.replacingFirst(text, with: replacement)
            #expect(edited != source)
            #expect { try PresentationScript(source: edited) } throws: { error in
                guard case .script(_, let reason)? = error as? PresentationScriptError else { return false }
                return reason == expected
            }
        }
        refuses("// @slot {\"name\":\"a\"", "// slot {\"name\":\"a\"", .unboundSlot("a"))
        refuses("// @slot", "//@slot", .unexpectedLine)
        refuses("// @slot", "// @slots", .unknownDirective("slots"))
        refuses("// @slot", "// @expect \"x\"\n// @slot", .unknownDirective("expect"))
        refuses("    a: String,\n", "", .unboundSlot("a"))
        refuses("a: \"A & B\",\n", "", .missingValue("a"))
        refuses("a: \"A & B\"", "c: \"A & B\"", .unknownValue("c"))
        refuses("\"A & B\"", "\"A \\(x) B\"", .malformedString)
        refuses("\"A & B\"", "\"A\" + \"B\"", .malformedString)
        refuses("// @part {\"path\"", "// @part {\"paths\"", .malformedDirective)
        refuses("ppt/slides/slide1.xml\",\"xml", "../slide1.xml\",\"xml", .badPart(.unsafeName("../slide1.xml")))
        refuses("let presentation", "print(1)\nlet presentation", .unexpectedLine)
    }

    @Test("invisible characters in a value are written so they can be seen")
    func literals() throws {
        var script = try PresentationScript(presentation: Self.presentation(), slots: [TextSlot("a=1:id=2")])
        let value = "39\u{A0}則\u{B}\u{200B}\"\\\t\u{3000}é👩‍👩‍👧"
        script.values["a"] = value
        #expect(try script.source().contains("a: \"39\\u{A0}則\\u{B}\\u{200B}\\\"\\\\\\t\\u{3000}é"))
        #expect(try PresentationScript(source: script.source()).values["a"] == value)
    }

    @Test("a failed comparison writes nothing, and an existing file needs permission")
    func output() throws {
        let input = try Self.presentation(), other = try Self.presentation(Self.shape(2, "x", Self.title))
        let script = Self.file(".mpptx.swift"), output = Self.file(".pptx")
        try Data(PresentationScript(presentation: input).source().utf8).write(to: script)
        let failed = try PresentationScript.render(script: script, to: output, verifyAgainst: other)
        #expect(failed.written == nil && failed.verified == false)
        #expect(failed.differingParts == ["ppt/slides/slide2.xml"])
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let broken = Self.file(".mpptx.swift")
        try (Data(contentsOf: script) + [0xFF]).write(to: broken)
        #expect(throws: PresentationScriptError.script(line: 1, reason: .notUTF8)) { try PresentationScript.render(script: broken, to: output) }
        #expect(throws: PresentationScriptError.outputExists(other.path)) { try PresentationScript.render(script: script, to: other) }
        #expect(throws: PresentationScriptError.outputNotAFile(Self.directory.path)) {
            try PresentationScript.render(script: script, to: Self.directory, overwrite: true)
        }
        #expect(throws: PresentationScriptError.outputIsInput(script.path)) { try PresentationScript.render(script: script, to: script, overwrite: true) }
        #expect(try PresentationScript.render(script: script, to: other, overwrite: true).verified == nil)
        #expect(try PackageParts(contentsOf: other) == PackageParts(contentsOf: input))
        // The output may be what it is compared with.
        #expect(try PresentationScript.render(script: script, to: input, verifyAgainst: input, overwrite: true).verified == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: Self.directory.path).allSatisfy { !$0.hasSuffix(".pptx-tmp") })
    }

    @Test("files that are not presentations are refused")
    func notPresentations() throws {
        let text = Self.file(".pptx")
        try Data("text".utf8).write(to: text)
        #expect(throws: PresentationScriptError.unreadablePackage(path: text.path, reason: .notAZip)) { try PresentationScript(presentation: text) }
        var package = PackageParts()
        #expect(package.add(.init(path: "a.xml", data: Data("<a/>".utf8))) == nil)
        #expect(package.add(.init(path: "a.xml", data: Data())) == .duplicateName("a.xml"))
        let url = Self.file(".pptx")
        try package.write(to: url)
        #expect(throws: PresentationScriptError.wrongDocument(url.path)) { try PresentationScript(presentation: url) }
    }

    @Test("the repository's PowerPoint files come back part for part", arguments: ["sample1", "header", "table", "shapes", "comment", "perf", "audio", "cropped"])
    func realFiles(name: String) throws {
        let input = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).pptx")
        let texts = try PresentationScript.texts(in: input).filter { !$0.text.isEmpty }
        // Every text that can be a slot is one.
        var slots: [TextSlot] = []
        for (index, text) in texts.enumerated() {
            let slot = TextSlot(name: "s\(index)", anchor: TextAnchor(slide: text.slide, shape: .id(text.shapeID), cell: text.cell))
            if (try? PresentationScript(presentation: input, slots: [slot])) != nil { slots.append(slot) }
        }
        #expect(texts.isEmpty || !slots.isEmpty)
        var script = try PresentationScript(presentation: input, slots: slots)
        script = try PresentationScript(source: script.source())
        #expect(try script.filled() == PackageParts(contentsOf: input))
        for slot in slots { script.values[slot.name] = "新 " + slot.name }
        let filled = Self.file(".pptx")
        try script.filled().write(to: filled)
        let after = try PresentationScript.texts(in: filled)
        for slot in slots {
            #expect(after.contains { $0.slide == slot.anchor.slide && .id($0.shapeID) == slot.anchor.shape && $0.cell == slot.anchor.cell && $0.text == "新 " + slot.name })
        }
    }
}

private extension String {
    func replacingFirst(_ text: some StringProtocol, with replacement: String) -> String {
        range(of: text).map { replacingCharacters(in: $0, with: replacement) } ?? self
    }
}
