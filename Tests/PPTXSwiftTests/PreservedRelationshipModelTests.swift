import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#16 在模型上新增的欄位（`Slide.preservedRelationships`、
/// `Presentation.preservedParts`、`WriteBlocker.detail`）：reader 記了什麼、哪些情況
/// 仍然拒絕存檔與訊息怎麼說、writer 怎麼配 Id。往返的檢查在
/// `PreservedRelationshipRoundTripTests`。
@Suite(.serialized)
struct PreservedRelationshipModelTests {
    typealias Probe = RelationshipProbePackage

    static func blipFill(_ id: String) -> String {
        "<a:blipFill xmlns:a=\"\(Probe.nsA)\" xmlns:r=\"\(Probe.nsR)\"><a:blip r:embed=\"\(id)\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>"
    }

    /// 寫出必須失敗，而且不留下檔案；回傳錯誤訊息。
    static func refusal(_ pres: Presentation, _ label: String) throws -> String {
        let url = TemporaryPPTX.url(label)
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path), "nothing may be written")
        guard case .writeError(let message)? = error else {
            Issue.record("expected .writeError, got \(String(describing: error))")
            return ""
        }
        return message
    }

    static func rawElements(_ slide: Slide) -> [RawSlideElement] {
        slide.elements.compactMap { element in
            if case .raw(let raw) = element { return raw }
            return nil
        }
    }

    // MARK: - reader 記了什麼

    @Test func `The reader records the relationships passthrough XML refers to and loads their parts`() throws {
        let pres = try Probe.read(Probe.everything)
        let table = pres.slides[0].preservedRelationships
        let byId = Dictionary(table.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        #expect(Set(table.map(\.id)) == ["rId1", "rId2", "rId3", "rId4", "rId5", "rId6", "rId10", "rId11", "rId12", "rId13",
                                         "rId14", "rId15", "rId16"])
        #expect(table.count == 13, "each Id once")
        #expect(byId[Probe.sourcePictureId] == nil, "the typed picture's own relationship is the writer's to allocate")
        #expect(byId[Probe.sourceLayoutId] == nil, "the layout is not referenced by any attribute")

        #expect(byId["rId2"] == PreservedRelationship(id: "rId2", type: Probe.imageType, target: .media(fileName: "fill-a.png")))
        #expect(byId["rId16"]?.target == .media(fileName: "cell.png"))
        #expect(byId["rId5"] == PreservedRelationship(id: "rId5", type: Probe.chartType, target: .part(name: "ppt/charts/chart1.xml")))
        #expect(byId["rId14"] == PreservedRelationship(id: "rId14", type: Probe.hyperlinkType, target: .external("https://example.com/a?b=1&c=2")))
        #expect(byId["rId15"]?.target == .external("file:///C:/pics/linked%20one.png"))
        // 投影片 XML 裡沒有任何屬性引用 rId6：它是資料 part 的 dataModelExt 指名的。
        #expect(byId["rId6"] == PreservedRelationship(id: "rId6", type: Probe.diagramDrawingType, target: .part(name: "ppt/diagrams/drawing1.xml")))

        #expect(Set(pres.preservedParts.map(\.name)) == [
            "ppt/charts/chart1.xml", "ppt/charts/style1.xml", "ppt/charts/colors1.xml", "ppt/embeddings/Microsoft_Excel_Sheet1.xlsx",
            "ppt/diagrams/data1.xml", "ppt/diagrams/layout1.xml", "ppt/diagrams/quickStyle1.xml", "ppt/diagrams/colors1.xml",
            "ppt/diagrams/drawing1.xml",
        ])
        #expect(pres.preservedParts.count == 9, "each part once, although two parts point at the same image")

        let chart = try #require(pres.preservedParts.first { $0.name == "ppt/charts/chart1.xml" })
        let source = try #require(Probe.chart.parts.first { $0.name == chart.name })
        #expect(chart.data == source.data)
        #expect(chart.contentType == Probe.chartContentType)
        #expect(chart.relationships == [
            PreservedRelationship(id: "rId1", type: Probe.nsR + "/package", target: .part(name: "ppt/embeddings/Microsoft_Excel_Sheet1.xlsx")),
            PreservedRelationship(id: "rId2", type: Probe.nsR + "/oleObject", target: .external("file:///C:\\Data\\book%20one.xlsx")),
            PreservedRelationship(id: "rId3", type: "http://schemas.microsoft.com/office/2011/relationships/chartStyle", target: .part(name: "ppt/charts/style1.xml")),
            PreservedRelationship(id: "rId4", type: Probe.imageType, target: .media(fileName: "chart-fill.png")),
            PreservedRelationship(id: "rId5", type: "http://schemas.microsoft.com/office/2011/relationships/chartColorStyle", target: .part(name: "ppt/charts/colors1.xml")),
        ])
        let workbook = try #require(pres.preservedParts.first { $0.name.hasSuffix(".xlsx") })
        #expect(workbook.contentType == Probe.workbookContentType, "from the Default for its extension")
        #expect(workbook.relationships.isEmpty)
        #expect(Set(pres.imagesInUse.map(\.fileName)) == [
            "probe.png", "fill-a.png", "fill-b.png", "choice.png", "fallback.png", "chart-fill.png", "diagram.png", "cell.png",
        ])
    }

    @Test func `A presentation without passthrough references has nothing preserved`() throws {
        let pres = try Probe.read(Probe.Source())
        #expect(pres.slides[0].preservedRelationships.isEmpty)
        #expect(pres.preservedParts.isEmpty)
        #expect(Slide().preservedRelationships.isEmpty && Presentation().preservedParts.isEmpty)
    }

    /// 保留的 part 自己指向 pptx-swift 會重新產生的 part（這裡是一張投影片）：那一筆
    /// relationship 留在模型上但不讀內容，存檔被拒絕，而不是默默少一筆。
    @Test func `A preserved part that points at a part the writer regenerates is recorded and refuses the save`() throws {
        var source = Probe.chart
        source.parts[0].relationships.append(
            Probe.Relationship(id: "rId9", type: Probe.nsR + "/slide", target: "../slides/slide1.xml"))
        let pres = try Probe.read(source)
        let chart = try #require(pres.preservedParts.first { $0.name == "ppt/charts/chart1.xml" })
        #expect(chart.relationships.last == PreservedRelationship(id: "rId9", type: Probe.nsR + "/slide", target: .part(name: "ppt/slides/slide1.xml")))
        #expect(!pres.preservedParts.contains { $0.name.hasPrefix("ppt/slides/") })

        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.detail?.contains("ppt/slides/slide1.xml") == true && blocker.detail?.contains("rId5") == true, "\(blocker.detail ?? "nil")")
        #expect(try Self.refusal(pres, "rel16-part-to-slide").contains("pptx-swift 自己會寫的 part"))
    }

    /// 與 media 同一個原則：符號連結不是 part，不讀、不跟著走。
    @Test func `A symbolic link is not loaded as a preserved part`() throws {
        let url = try Probe.build(Probe.chart)
        defer { try? FileManager.default.removeItem(at: url) }
        let dir = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(dir) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("pptx-outside-\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("<secret/>".utf8).write(to: outside)
        let chart = dir.appendingPathComponent("ppt/charts/chart1.xml")
        try FileManager.default.removeItem(at: chart)
        try FileManager.default.createSymbolicLink(at: chart, withDestinationURL: outside)

        let pres = try PptxReader.read(unpackedPackageAt: dir)
        #expect(pres.preservedParts.isEmpty)
        #expect(pres.slides[0].preservedRelationships.isEmpty)
        #expect(!pres.writeBlockers.isEmpty, "the chart's reference cannot be carried")
    }

    /// part 自己的 rels 讀不了時，不能把它當成沒有 relationship 的 part 寫回去
    /// （內容裡的引用會全部懸空）：整個 part 不保留，存檔被拒絕。這裡的 rels 是
    /// 一個指到套件外面的符號連結。
    @Test func `A preserved part whose own relationships part is not a regular file is not kept`() throws {
        let url = try Probe.build(Probe.chart)
        defer { try? FileManager.default.removeItem(at: url) }
        let dir = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(dir) }
        let rels = dir.appendingPathComponent("ppt/charts/_rels/chart1.xml.rels")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("pptx-outside-\(UUID().uuidString).rels")
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.moveItem(at: rels, to: outside)
        try FileManager.default.createSymbolicLink(at: rels, withDestinationURL: outside)

        let pres = try PptxReader.read(unpackedPackageAt: dir)
        #expect(!pres.preservedParts.contains { $0.name == "ppt/charts/chart1.xml" })
        #expect(pres.slides[0].preservedRelationships.isEmpty)
        #expect(pres.writeBlockers.count == 1)
        _ = try Self.refusal(pres, "rel16-linked-part-rels")
    }

    /// rels 的內容壞掉：不論解析器是丟錯（part 不保留）還是勉強讀出殘缺的內容
    /// （少了 Id 與 Target 的 relationship），結果都是拒絕存檔，不是少寫幾筆。
    @Test func `A preserved part with a broken relationships part refuses the save`() throws {
        let url = try Probe.build(Probe.chart)
        defer { try? FileManager.default.removeItem(at: url) }
        let dir = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(dir) }
        try Data("<Relationships><Relationship".utf8)
            .write(to: dir.appendingPathComponent("ppt/charts/_rels/chart1.xml.rels"))

        let pres = try PptxReader.read(unpackedPackageAt: dir)
        #expect(pres.writeBlockers.count == 1)
        _ = try Self.refusal(pres, "rel16-broken-part-rels")
    }

    // MARK: - 仍然拒絕：引用帶不走

    @Test func `A hand-built fragment whose Id is not in the slide's table is refused, and saved once the entry is there`() throws {
        var pres = PptxWriter.createNew()
        pres.images = [MediaFile(id: "fill.png", fileName: "fill.png", data: Probe.png(9))]
        pres.slides[0].elements = [.shape(Shape(id: 2, name: "Filled", fill: .raw(Self.blipFill("rId5"))))]

        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers == [
            WriteBlocker(slideIndex: 0, element: .shape, elementId: 2, elementName: "Filled",
                         reason: .relationshipReference(part: .fill, attributes: ["r:embed"])),
        ])
        #expect(blocker.detail?.hasPrefix("投影片的 preservedRelationships 沒有 Id 為「rId5」的項目") == true, "\(blocker.detail ?? "nil")")
        #expect(blocker.description.hasPrefix(
            "投影片 1 的形狀 id=2「Filled」：spPr 的填色引用了 relationship（r:embed），但 pptx-swift 無法帶著它存檔："
                + "投影片的 preservedRelationships 沒有 Id 為「rId5」的項目"), "\(blocker.description)")
        #expect(try Self.refusal(pres, "rel16-no-entry") == blocker.description)

        // 另一張投影片的表不算：每張投影片各自一份。
        pres.slides.append(Slide(preservedRelationships: [
            PreservedRelationship(id: "rId5", type: Probe.imageType, target: .media(fileName: "fill.png")),
        ]))
        #expect(pres.writeBlockers.count == 1)

        pres.slides[0].preservedRelationships = pres.slides[1].preservedRelationships
        #expect(pres.writeBlockers == [])
        try TemporaryPPTX.written(pres, "rel16-entry-added") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            #expect(try Probe.imageData(for: "rId5", in: package) == pres.images[0].data)
            #expect(try package.relationships(of: "ppt/slides/slide2.xml").map(\.id) == ["rId1"],
                    "the second slide's entry is not referenced there, so it is not written")
        }
    }

    @Test func `An entry whose media is not in the presentation is refused`() throws {
        var pres = try Probe.read(Probe.pictureFilledShapes)
        pres.images.removeAll { $0.fileName == "fill-a.png" }
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.elementId == 20 && blocker.reason == .relationshipReference(part: .fill, attributes: ["r:embed"]))
        #expect(blocker.detail == "「rId2」指向的 media「fill-a.png」不在 Presentation.images 裡")
        #expect(try Self.refusal(pres, "rel16-no-media").contains("fill-a.png"))
    }

    @Test func `An entry whose part is not in the presentation is refused`() throws {
        var pres = try Probe.read(Probe.chart)
        pres.preservedParts.removeAll { $0.name == "ppt/charts/chart1.xml" }
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.element == .embeddedObject(.chart) && blocker.elementId == 45)
        #expect(blocker.detail == "「rId5」指向的 part「ppt/charts/chart1.xml」不在 Presentation.preservedParts 裡")
        let message = try Self.refusal(pres, "rel16-no-part")
        #expect(message.contains("圖表 id=45") && message.contains("ppt/charts/chart1.xml"), "\(message)")
    }

    /// 缺的是圖表 part 再引用的活頁簿、或圖表 part 用到的圖：沿著 part 自己的
    /// relationship 查得到。
    @Test(arguments: ["ppt/embeddings/Microsoft_Excel_Sheet1.xlsx", "chart-fill.png"])
    func `A part or media missing further down a preserved part's own relationships is refused`(missing: String) throws {
        var pres = try Probe.read(Probe.chart)
        pres.preservedParts.removeAll { $0.name == missing }
        pres.images.removeAll { $0.fileName == missing }
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.detail?.contains(missing) == true && blocker.detail?.hasPrefix("「rId5」") == true, "\(blocker.detail ?? "nil")")
        #expect(try Self.refusal(pres, "rel16-nested-missing").contains(missing))
    }

    @Test func `Two entries with the same Id on a slide are refused`() throws {
        var pres = try Probe.read(Probe.pictureFilledShapes)
        pres.slides[0].preservedRelationships.append(
            PreservedRelationship(id: "rId2", type: Probe.imageType, target: .media(fileName: "fill-b.png")))
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.detail?.contains("有 2 個 Id 為「rId2」的項目") == true, "\(blocker.detail ?? "nil")")
        _ = try Self.refusal(pres, "rel16-duplicate-id")
    }

    @Test func `Duplicate preserved parts and duplicate Ids inside a part are refused`() throws {
        var twice = try Probe.read(Probe.chart)
        twice.preservedParts.append(twice.preservedParts[0])
        #expect(twice.writeBlockers.first?.detail?.contains("有 2 個名稱是「ppt/charts/chart1.xml」的 part") == true,
                "\(twice.writeBlockers)")
        _ = try Self.refusal(twice, "rel16-duplicate-part")

        var sameId = try Probe.read(Probe.chart)
        sameId.preservedParts[0].relationships.append(
            PreservedRelationship(id: "rId1", type: Probe.imageType, target: .external("https://example.com/x.png")))
        #expect(sameId.writeBlockers.first?.detail?.contains("不只一個 Id 為「rId1」的 relationship") == true,
                "\(sameId.writeBlockers)")
        _ = try Self.refusal(sameId, "rel16-duplicate-part-id")
    }

    /// 名稱是模型資料：writer 絕不照著不安全的名稱寫檔，也不蓋掉自己寫的 part。
    @Test(arguments: [
        "", "../evil.xml", "ppt/charts/../../evil.xml", "/ppt/charts/chart1.xml", "ppt//chart1.xml", "ppt/./chart1.xml",
        "ppt/charts/chart1.xml/", "ppt\\charts\\chart1.xml", "ppt/charts/chart1.xml\u{0}", "ppt/charts/dot.",
        "ppt/charts/_rels/chart1.xml.rels", "_rels/.rels", "[Content_Types].xml",
        "ppt/slides/slide1.xml", "ppt/slides/slide9.xml", "PPT/Slides/Slide1.XML", "ppt/slideLayouts/slideLayout1.xml",
        "ppt/slideMasters/slideMaster1.xml", "ppt/notesSlides/notesSlide1.xml", "ppt/notesMasters/notesMaster1.xml",
        "ppt/handoutMasters/handoutMaster1.xml", "ppt/presentation.xml", "ppt/theme/theme1.xml", "ppt/theme/theme2.xml",
        "ppt/media/image1.png", "ppt/media/sub/x.bin", "docProps/core.xml", "docProps/custom.xml", "ppt", "ppt/slides", "ppt/theme",
        "ppt/charts/%2e%2e/%2E%2E/evil.xml", "ppt/%73lides/slide1.xml", "%2Fetc/x.xml",
    ])
    func `An unsafe or colliding preserved part name is refused`(name: String) throws {
        var pres = try Probe.read(Probe.chart)
        pres.preservedParts[0].name = name
        pres.slides[0].preservedRelationships = [PreservedRelationship(id: "rId5", type: Probe.chartType, target: .part(name: name))]
        let blocker = try #require(pres.writeBlockers.first, "\(name.debugDescription) must not be writable")
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.detail?.contains("part 名稱「\(name)」") == true, "\(blocker.detail ?? "nil")")
        let message = try Self.refusal(pres, "rel16-bad-name")
        #expect(message.contains("圖表 id=45"), "\(message)")
        // 同樣的名稱出現在保留的 part 自己的 relationship 裡，一樣擋得住。
        var nested = try Probe.read(Probe.chart)
        nested.preservedParts.append(PreservedPart(name: name, data: Data("x".utf8)))
        nested.preservedParts[0].relationships.append(
            PreservedRelationship(id: "rId77", type: Probe.nsR + "/package", target: .part(name: name)))
        #expect(nested.writeBlockers.count == 1, "\(name.debugDescription) one level down")
        _ = try Self.refusal(nested, "rel16-bad-name-nested")
    }

    @Test func `Part names that would be the same file or a file and its folder are refused`() throws {
        var caseTwins = try Probe.read(Probe.chart)
        caseTwins.preservedParts.append(PreservedPart(name: "ppt/charts/Chart1.XML", data: Data("x".utf8)))
        caseTwins.preservedParts[0].relationships.append(
            PreservedRelationship(id: "rId77", type: Probe.nsR + "/package", target: .part(name: "ppt/charts/Chart1.XML")))
        #expect(caseTwins.writeBlockers.first?.detail?.contains("只有大小寫") == true, "\(caseTwins.writeBlockers)")
        _ = try Self.refusal(caseTwins, "rel16-case-twins")

        var folder = try Probe.read(Probe.chart)
        folder.preservedParts.append(PreservedPart(name: "ppt/charts/chart1.xml/inner.bin", data: Data("x".utf8)))
        folder.preservedParts[0].relationships.append(
            PreservedRelationship(id: "rId77", type: Probe.nsR + "/package", target: .part(name: "ppt/charts/chart1.xml/inner.bin")))
        #expect(folder.writeBlockers.first?.detail?.contains("所在的資料夾") == true, "\(folder.writeBlockers)")
        _ = try Self.refusal(folder, "rel16-file-and-folder")

        // 沒有被引用的同名 part 不影響存檔：只有要寫出的才檢查。
        var unreferenced = try Probe.read(Probe.chart)
        unreferenced.preservedParts.append(PreservedPart(name: "ppt/charts/Chart1.XML", data: Data("x".utf8)))
        unreferenced.preservedParts.append(PreservedPart(name: "../evil.xml", data: Data("x".utf8)))
        #expect(unreferenced.writeBlockers == [])
        try TemporaryPPTX.written(unreferenced, "rel16-unreferenced") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try !package.partNames().contains { $0.hasSuffix("Chart1.XML") || $0.contains("evil") })
        }
    }

    /// 旗標說有引用、XML 裡卻找不到是哪一個：無從保留，照舊拒絕。
    @Test func `A raw element flagged as referencing a relationship that its XML does not show is still refused`() throws {
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.raw(RawSlideElement(
            localName: "contentPart", xml: "<p:contentPart xmlns:p=\"\(Probe.nsP)\"/>", elementIds: [7], referencesRelationship: true))]
        #expect(pres.writeBlockers.map(\.reason) == [.relationshipReference(part: .wholeElement, attributes: ["r:*"])])
        _ = try Self.refusal(pres, "rel16-flag-only")
    }

    @Test func `An empty relationship attribute is refused`() throws {
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.shape(Shape(id: 2, name: "s", fill: .raw(Self.blipFill(""))))]
        pres.slides[0].preservedRelationships = [PreservedRelationship(id: "", type: Probe.imageType, target: .external("x"))]
        #expect(pres.writeBlockers.first?.detail == "relationship 屬性的值是空的")
        _ = try Self.refusal(pres, "rel16-empty-id")
    }

    // MARK: - SmartArt 的 drawing relationship

    /// 資料 part 指名的 drawing relationship 不在投影片的表裡（PowerPoint 2007 的檔案
    /// 沒有 drawing 快取，或呼叫端拿掉了）：SmartArt 照樣存檔，但那個 Id 不能配給
    /// 別的東西。
    @Test func `A drawing Id the data part names but the slide does not have is left unused`() throws {
        var pres = try Probe.read(Probe.smartArt(drawingId: "rId2"))
        pres.slides[0].preservedRelationships.removeAll { $0.id == "rId2" }
        #expect(pres.writeBlockers == [])
        try TemporaryPPTX.written(pres, "rel16-no-drawing") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            let ids = try package.relationships(of: Probe.slidePart).map(\.id)
            #expect(!ids.contains("rId2"), "\(ids)")
            #expect(try !package.partNames().contains("ppt/diagrams/drawing1.xml"))
        }
    }

    @Test func `A drawing part that is missing blocks the SmartArt graphic that names it`() throws {
        var pres = try Probe.read(Probe.smartArt())
        pres.preservedParts.removeAll { $0.name == "ppt/diagrams/drawing1.xml" }
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.element == .embeddedObject(.smartArt))
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:dm"]))
        #expect(blocker.detail?.contains("drawing relationship") == true && blocker.detail?.contains("ppt/diagrams/drawing1.xml") == true,
                "\(blocker.detail ?? "nil")")
        _ = try Self.refusal(pres, "rel16-no-drawing-part")
    }

    // MARK: - 搬動元素

    /// 表是每張投影片各自的：元素搬到另一張投影片，項目要一起帶過去。
    @Test func `An element moved to another slide needs its entries moved with it`() throws {
        let source = Probe.chart
        var pres = try Probe.read(source)
        let chartIndex = try #require(pres.slides[0].elements.firstIndex { element in
            if case .raw(let raw) = element { return raw.elementIds.contains(45) }
            return false
        })
        var second = Slide()
        second.elements = [pres.slides[0].elements.remove(at: chartIndex)]
        pres.slides.append(second)

        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.slideIndex == 1 && blocker.detail?.contains("沒有 Id 為「rId5」的項目") == true, "\(blocker)")
        #expect(try Self.refusal(pres, "rel16-moved").hasPrefix("投影片 2 的圖表 id=45"))

        pres.slides[1].preservedRelationships = pres.slides[0].preservedRelationships
        #expect(pres.writeBlockers == [])
        try TemporaryPPTX.written(pres, "rel16-moved-with-entries") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            try Probe.expectCarried(source.relationships, of: "ppt/slides/slide2.xml", in: source, package: package)
            #expect(try package.relationships(of: Probe.slidePart).map(\.id).sorted() == ["rId1", "rId2"],
                    "the first slide no longer refers to rId5, so it is not written there")
            #expect(try package.partNames().filter { $0.hasPrefix("ppt/charts/") }.count == 4, "chart, its rels, style, colors: once")
        }
    }

    // MARK: - 從程式建立

    /// 不經過 reader，直接用公開的欄位放進一個圖表：relationship、part、part 自己的
    /// relationship 與 content type 都照著寫出。content type 沒給的 part 依副檔名
    /// 用預設值；名稱裡不能直接放進 URI 的字元在 Target 與 PartName 裡以百分比編碼。
    @Test func `Preserved content built in code is written, with fallback content types and encoded names`() throws {
        let odd = "ppt/embeddings/my sheet 表.bin"
        var pres = PptxWriter.createNew()
        pres.images = [MediaFile(id: "inner.png", fileName: "inner.png", data: Probe.png(9))]
        pres.preservedParts = [
            PreservedPart(name: "ppt/charts/chart7.xml", data: Probe.xml("<c:chartSpace xmlns:c=\"\(Probe.nsC)\"/>"),
                          contentType: Probe.chartContentType, relationships: [
                            PreservedRelationship(id: "rIdA", type: Probe.nsR + "/package", target: .part(name: odd)),
                            PreservedRelationship(id: "rIdB", type: Probe.imageType, target: .media(fileName: "inner.png")),
                            PreservedRelationship(id: "rIdC", type: Probe.nsR + "/customXml", target: .part(name: "customXml/item1.xml")),
                          ]),
            PreservedPart(name: odd, data: Data([1, 2, 3])),
            PreservedPart(name: "customXml/item1.xml", data: Probe.xml("<item/>")),
        ]
        // 自己宣告命名空間的片段，與 `PptxReader` 讀到的一樣是 self-contained。
        let frame = Probe.graphicFrame(id: 9, name: "Built", uri: Probe.nsC, body: "<c:chart xmlns:c=\"\(Probe.nsC)\" r:id=\"chartRel\"/>")
            .replacingOccurrences(
                of: "<p:graphicFrame>",
                with: "<p:graphicFrame xmlns:p=\"\(Probe.nsP)\" xmlns:a=\"\(Probe.nsA)\" xmlns:r=\"\(Probe.nsR)\">")
        pres.slides[0] = Slide(
            elements: [.raw(RawSlideElement(localName: "graphicFrame", xml: frame, elementIds: [9], referencesRelationship: true))],
            preservedRelationships: [PreservedRelationship(id: "chartRel", type: Probe.chartType, target: .part(name: "ppt/charts/chart7.xml"))])
        #expect(pres.writeBlockers == [])

        try TemporaryPPTX.written(pres, "rel16-built") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let slideRels = try package.relationships(of: Probe.slidePart)
            #expect(slideRels.map { "\($0.id) \($0.target)" } == ["rId1 ../slideLayouts/slideLayout1.xml", "chartRel ../charts/chart7.xml"])
            let chartRels = try package.relationships(of: "ppt/charts/chart7.xml")
            #expect(chartRels.map { "\($0.id) \($0.target)" } == [
                "rIdA ../embeddings/my%20sheet%20%E8%A1%A8.bin", "rIdB ../media/inner.png", "rIdC ../../customXml/item1.xml",
            ])
            #expect(try chartRels.map { package.resolve($0, from: "ppt/charts/chart7.xml") } == [odd, "ppt/media/inner.png", "customXml/item1.xml"])
            #expect(try Data(contentsOf: package.root.appendingPathComponent(odd)) == Data([1, 2, 3]))

            let types = try String(contentsOf: package.root.appendingPathComponent("[Content_Types].xml"), encoding: .utf8)
            #expect(types.contains("<Override PartName=\"/ppt/charts/chart7.xml\" ContentType=\"\(Probe.chartContentType)\"/>"))
            #expect(types.contains("<Override PartName=\"/ppt/embeddings/my%20sheet%20%E8%A1%A8.bin\" ContentType=\"application/octet-stream\"/>"))
            #expect(types.contains("<Override PartName=\"/customXml/item1.xml\" ContentType=\"application/xml\"/>"))

            // 讀回來是同一份內容，再存一次也一樣。
            let reread = try PptxReader.read(from: url)
            #expect(reread.slides[0].preservedRelationships == pres.slides[0].preservedRelationships)
            #expect(Set(reread.preservedParts.map(\.name)) == Set(pres.preservedParts.map(\.name)))
            #expect(reread.preservedParts.first { $0.name == odd }?.contentType == "application/octet-stream")
            #expect(reread.preservedParts.first { $0.name == "ppt/charts/chart7.xml" }?.relationships == pres.preservedParts[0].relationships)
            #expect(reread.writeBlockers == [])
            try TemporaryPPTX.written(reread, "rel16-built-2") { _ in }
        }
    }

    // MARK: - writer 配的 Id

    /// 版面配置、圖片（內嵌與連結）、備忘稿頁依序拿最小的、沒被保留的 relationship
    /// 用掉的 `rIdN`；比對不分大小寫。
    @Test func `Writer-allocated Ids take the lowest numbers the preserved relationships leave free`() throws {
        var pres = PptxWriter.createNew()
        pres.images = ["a", "b", "x", "y", "z"].enumerated().map { index, name in
            MediaFile(id: "\(name).png", fileName: "\(name).png", data: Probe.png(8 + index))
        }
        var linked = Picture(id: 4, name: "linked")
        linked.externalImageTarget = "https://example.com/linked.png"
        pres.slides[0].elements = [
            .shape(Shape(id: 10, name: "x", fill: .raw(Self.blipFill("rId1")))),
            .picture(Picture(id: 2, name: "a", mediaFileName: "a.png")),
            .shape(Shape(id: 11, name: "y", fill: .raw(Self.blipFill("RID3")))),
            .picture(Picture(id: 3, name: "b", mediaFileName: "b.png")),
            .picture(linked),
            .shape(Shape(id: 12, name: "z", fill: .raw(Self.blipFill("rId6")))),
        ]
        pres.slides[0].notes = "notes"
        pres.slides[0].preservedRelationships = [
            PreservedRelationship(id: "rId1", type: Probe.imageType, target: .media(fileName: "x.png")),
            PreservedRelationship(id: "RID3", type: Probe.imageType, target: .media(fileName: "y.png")),
            PreservedRelationship(id: "rId6", type: Probe.imageType, target: .media(fileName: "z.png")),
            // 沒有片段引用的項目不寫出，也不佔 Id。
            PreservedRelationship(id: "rId2", type: Probe.imageType, target: .media(fileName: "unused.png")),
        ]
        #expect(pres.writeBlockers == [])
        try TemporaryPPTX.written(pres, "rel16-allocation") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            let rels = try package.relationships(of: Probe.slidePart)
            #expect(rels.map { "\($0.id) \(($0.type as NSString).lastPathComponent) \($0.target)" } == [
                "rId2 slideLayout ../slideLayouts/slideLayout1.xml",
                "rId4 image ../media/a.png",
                "rId5 image ../media/b.png",
                "rId7 image https://example.com/linked.png",
                "rId8 notesSlide ../notesSlides/notesSlide1.xml",
                "rId1 image ../media/x.png",
                "RID3 image ../media/y.png",
                "rId6 image ../media/z.png",
            ])
            #expect(try !package.partNames().contains("ppt/media/unused.png"))
        }
    }

    // MARK: - 最後防線

    @Test func `strayRelationshipReferences accepts a reference only when its Id is a preserved relationship of the slide`() throws {
        let slide = "<p:sld xmlns:a=\"\(Probe.nsA)\" xmlns:r=\"\(Probe.nsR)\" xmlns:p=\"\(Probe.nsP)\"><p:cSld><p:spTree>"
            + "<p:pic><p:blipFill><a:blip r:embed=\"rId3\"/></p:blipFill></p:pic>"
            + "<p:sp><p:spPr><a:blipFill><a:blip r:embed=\"rId2\" r:link=\"rId9\"/></a:blipFill></p:spPr></p:sp>"
            + "</p:spTree></p:cSld></p:sld>"
        #expect(try PptxWriter.strayRelationshipReferences(inSlideXML: slide).count == 2)
        #expect(try PptxWriter.strayRelationshipReferences(inSlideXML: slide, preservedIds: ["rId2"]).count == 1)
        #expect(try PptxWriter.strayRelationshipReferences(inSlideXML: slide, preservedIds: ["rId2", "rId9"]) == [])
        #expect(try PptxWriter.strayRelationshipReferences(inSlideXML: slide, preservedIds: ["rId3"]).count == 2,
                "the picture's own blip never needed a preserved Id")
    }

    // MARK: - 小工具

    @Test func `A relationship target is written relative to the source part and percent-encoded`() {
        #expect(PptxWriter.relationshipTarget(from: "ppt/slides/slide1.xml", to: "ppt/charts/chart1.xml") == "../charts/chart1.xml")
        #expect(PptxWriter.relationshipTarget(from: "ppt/charts/chart1.xml", to: "ppt/charts/style1.xml") == "style1.xml")
        #expect(PptxWriter.relationshipTarget(from: "ppt/charts/chart1.xml", to: "ppt/charts/sub/x.xml") == "sub/x.xml")
        #expect(PptxWriter.relationshipTarget(from: "ppt/slides/slide1.xml", to: "customXml/item1.xml") == "../../customXml/item1.xml")
        #expect(PptxWriter.relationshipTarget(from: "ppt/a/b/c.xml", to: "ppt/a/d.xml") == "../d.xml")
        #expect(PptxWriter.relationshipTarget(from: "ppt/slides/slide1.xml", to: "ppt/embeddings/a b#c%20d.bin")
                == "../embeddings/a%20b%23c%20d.bin", "an existing escape is kept, other unsafe characters are encoded")
    }

    @Test func `WriteBlocker detail is explanatory text and takes no part in equality`() {
        let reason = WriteBlocker.Reason.relationshipReference(part: .fill, attributes: ["r:embed"])
        let plain = WriteBlocker(slideIndex: 0, element: .shape, elementId: 2, elementName: "s", reason: reason)
        let detailed = WriteBlocker(slideIndex: 0, element: .shape, elementId: 2, elementName: "s", reason: reason, detail: "「rId9」……")
        #expect(plain.detail == nil && plain == detailed)
        #expect(detailed.reasonDescription == "spPr 的填色引用了 relationship（r:embed），但 pptx-swift 無法帶著它存檔：「rId9」……")
        #expect(plain.reasonDescription.hasPrefix("spPr 的填色引用了 relationship（r:embed），但 pptx-swift 無法帶著它存檔：投影片的 preservedRelationships 沒有對應的項目"))
        #expect(plain != WriteBlocker(slideIndex: 1, element: .shape, elementId: 2, elementName: "s", reason: reason))
    }
}
