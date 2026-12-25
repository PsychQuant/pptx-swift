import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#16：原樣保留的片段引用 relationship（`r:embed`／`r:link`／
/// `r:id`……）時，以前一律拒絕存檔。現在片段引用的 relationship 連同它指到的 part
/// 一起保留，寫出時沿用原本的 Id，writer 自己配的 Id 避開它們。
///
/// 這個檔案的測試只用 #16 之前就有的 API（讀檔、`writeBlockers`、寫檔、檢視寫出的
/// 套件），所以在修改前就能編譯並失敗。模型上新欄位的測試在
/// `PreservedRelationshipModelTests`。
struct PreservedRelationshipRoundTripTests {
    typealias Probe = RelationshipProbePackage

    /// 來源檔 → 讀 → 沒有 blocker → 寫 → 檢查寫出的套件 → 再讀、再寫 → 檢查一次，
    /// 並比對兩次寫出的投影片與 rels 相同。
    static func roundTrip(_ source: Probe.Source, label: String, notes: String? = nil) throws {
        var pres = try Probe.read(source)
        pres.slides[0].notes = notes
        let extra = notes == nil ? 0 : 1
        #expect(pres.writeBlockers.map(\.description) == [])

        try TemporaryPPTX.written(pres, "\(label)-1") { first in
            let package = try PackageInspector(first)
            defer { package.cleanup() }
            try Probe.verify(package, carries: source, extraSlideRelationships: extra)

            let reread = try PptxReader.read(from: first)
            #expect(reread.writeBlockers.map(\.description) == [])
            try TemporaryPPTX.written(reread, "\(label)-2") { second in
                let again = try PackageInspector(second)
                defer { again.cleanup() }
                try Probe.verify(again, carries: source, extraSlideRelationships: extra)
                #expect(try Probe.canonicalSlide(again) == Probe.canonicalSlide(package), "第二次寫出的投影片與第一次不同")
                #expect(try Probe.relationshipSummary(again) == Probe.relationshipSummary(package))
                #expect(try again.partNames() == package.partNames())
            }
        }
    }

    // MARK: - 帶著 relationship 一起保留

    /// 形狀的圖片填色用的是 `rId1`、`rId2`——writer 以前配給版面配置與第一張圖片的
    /// Id。#12 審查實測到的後果是「形狀顯示成投影片上的另一張圖」。
    @Test func `Picture-filled shapes keep their own images next to a typed picture`() throws {
        try Self.roundTrip(Probe.pictureFilledShapes, label: "rel16-fill")
    }

    @Test func `A picture inside mc colon AlternateContent keeps its image`() throws {
        try Self.roundTrip(Probe.alternateContentPicture, label: "rel16-altcontent")
    }

    @Test func `A chart keeps its part, the part's own relationships and its content type`() throws {
        try Self.roundTrip(Probe.chart, label: "rel16-chart")
    }

    /// SmartArt 的資料 part 以 `dataModelExt relId` 指名投影片的 drawing
    /// relationship；那個 Id 不在投影片 XML 裡，也不在 relationships 命名空間。
    @Test func `A SmartArt graphic keeps its four parts and the drawing its data part names`() throws {
        try Self.roundTrip(Probe.smartArt(), label: "rel16-smartart")
    }

    /// 資料 part 指名的 Id 是 `rId2`：writer 若只避開片段裡看得到的 Id，就會把它
    /// 配給 typed 圖片。
    @Test func `The drawing relationship a SmartArt data part names is not reused for a picture`() throws {
        try Self.roundTrip(Probe.smartArt(drawingId: "rId2"), label: "rel16-smartart-rid2")
    }

    @Test func `External relationships referenced from a raw fragment are kept`() throws {
        try Self.roundTrip(Probe.externalReferences, label: "rel16-external")
    }

    @Test func `A table cell picture fill keeps its image`() throws {
        try Self.roundTrip(Probe.tableCellPictureFill, label: "rel16-tcpr")
    }

    /// 全部放在同一張投影片，再加上備忘稿（備忘稿頁也要一個 writer 配的 Id）。
    @Test func `Everything on one slide with speaker notes round trips`() throws {
        try Self.roundTrip(Probe.everything, label: "rel16-all", notes: "speaker notes")
    }

    // MARK: - 刪掉引用它的元素

    /// 保留的 relationship 只在還有片段引用它時才寫出：刪掉圖表、SmartArt、圖片填色
    /// 的形狀之後，它們的 relationship、part 與 media 都不在寫出的檔案裡。
    @Test func `Deleting the elements leaves no relationship part or media behind`() throws {
        let source = Probe.everything
        var pres = try Probe.read(source)
        pres.slides[0].elements.removeAll { element in
            if case .picture(let picture) = element { return picture.name != "Probe" }
            return true
        }
        #expect(pres.writeBlockers.map(\.description) == [])
        try TemporaryPPTX.written(pres, "rel16-deleted") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try Probe.addedPartNames(in: package) == [])
            #expect(try Probe.mediaPartNames(in: package) == ["ppt/media/\(PictureProbePackage.mediaFileName)"])
            let rels = try package.relationships(of: Probe.slidePart)
            #expect(rels.map(\.id).sorted() == ["rId1", "rId2"], "只剩版面配置與 typed 圖片，照舊是 rId1、rId2")
        }
    }

    /// 只刪掉圖表：圖表的 part 不寫出，其他保留的內容不受影響。
    @Test func `Deleting only the chart drops the chart parts and keeps the rest`() throws {
        let source = Probe.everything
        var pres = try Probe.read(source)
        pres.slides[0].elements.removeAll { element in
            if case .raw(let raw) = element { return raw.elementIds.contains(45) }
            return false
        }
        #expect(pres.writeBlockers.map(\.description) == [])
        try TemporaryPPTX.written(pres, "rel16-chart-deleted") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            let names = try package.partNames()
            #expect(!names.contains { $0.hasPrefix("ppt/charts/") || $0.hasPrefix("ppt/embeddings/") }, "\(names)")
            #expect(!names.contains("ppt/media/chart-fill.png"))
            #expect(names.contains("ppt/diagrams/data1.xml") && names.contains("ppt/media/fill-a.png"))
            // 圖表原本的 rId5 空出來了，writer 可以拿去用；但不會再有指向圖表的 relationship。
            #expect(try !package.relationships(of: Probe.slidePart).contains { $0.type == Probe.chartType })
        }
    }

    // MARK: - 複製投影片

    /// 複製的投影片與原本那張引用同一批 part 與 media，各自的 rels 都完整。
    @Test func `Duplicating a slide keeps both copies valid`() throws {
        let source = Probe.everything
        var pres = try Probe.read(source)
        #expect(try pres.duplicateSlide(at: 0) == 1)
        #expect(pres.writeBlockers.map(\.description) == [])
        try TemporaryPPTX.written(pres, "rel16-duplicated") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            try Probe.verify(package, carries: source)
            let second = "ppt/slides/slide2.xml"
            try Probe.expectCarried(source.relationships, of: second, in: source, package: package)
            #expect(try Probe.relationshipSummary(package, of: second) == Probe.relationshipSummary(package))
            #expect(try Probe.canonicalSlide(package, part: second) == Probe.canonicalSlide(package))

            let reread = try PptxReader.read(from: url)
            #expect(reread.slides.count == 2)
            #expect(reread.writeBlockers.map(\.description) == [])
        }
    }

    // MARK: - 沒有保留的內容時，輸出與以前相同

    /// 兩張圖片（共用與不共用 media）、一張連結圖片、備忘稿：投影片 rels 的全文。
    /// 這段文字是在 #16 修改前的 writer 上擷取的。
    @Test func `Without preserved relationships the slide relationships are written exactly as before`() throws {
        var pres = PptxWriter.createNew()
        pres.images = [
            MediaFile(id: "a.png", fileName: "a.png", data: Probe.png(8)),
            MediaFile(id: "b.png", fileName: "b.png", data: Probe.png(9)),
        ]
        var linked = Picture(id: 4, name: "linked", mediaFileName: "a.png")
        linked.externalImageTarget = "https://example.com/x.png"
        pres.slides[0].elements = [
            .picture(Picture(id: 2, name: "a", mediaFileName: "a.png")),
            .picture(Picture(id: 3, name: "b", mediaFileName: "b.png")),
            .picture(linked),
        ]
        pres.slides[0].notes = "notes"
        try TemporaryPPTX.written(pres, "rel16-unchanged") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let rels = try String(contentsOf: package.root.appendingPathComponent("ppt/slides/_rels/slide1.xml.rels"), encoding: .utf8)
            let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            #expect(rels == """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="\(base)/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
              <Relationship Id="rId2" Type="\(base)/image" Target="../media/a.png"/>
              <Relationship Id="rId3" Type="\(base)/image" Target="../media/b.png"/>
              <Relationship Id="rId4" Type="\(base)/image" Target="https://example.com/x.png" TargetMode="External"/>
              <Relationship Id="rId5" Type="\(base)/notesSlide" Target="../notesSlides/notesSlide1.xml"/>
            </Relationships>
            """)
            let types = try String(contentsOf: package.root.appendingPathComponent("[Content_Types].xml"), encoding: .utf8)
            #expect(types.components(separatedBy: "<Override").count - 1 == 10,
                    "presentation, theme1, master, layout, core, app, slide1, notesMaster, theme2, notesSlide1")
            #expect(try package.integrityViolations() == [])
        }
    }

    // MARK: - 仍然拒絕

    /// 引用的 Id 在來源檔的 rels 裡根本沒有（懸空的引用）：無從保留，照舊拒絕。
    @Test func `A reference to a relationship the source slide does not have is still refused`() throws {
        var source = Probe.chart
        source.relationships = []
        let pres = try Probe.read(source)
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.description.contains("圖表 id=45") && blocker.description.contains("rId5"), "\(blocker.description)")
        let url = TemporaryPPTX.url("rel16-dangling")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// 未建模元素裡的超連結指向另一張投影片：那是 writer 重新產生的 part，寫出後的
    /// 檔名不保證是同一張，所以不保留，照舊拒絕。
    @Test func `A reference to another slide is still refused`() throws {
        let source = Probe.Source(
            shapeTreeXML: "<mc:AlternateContent xmlns:mc=\"\(Probe.nsMC)\"><mc:Choice xmlns:p14=\"http://schemas.microsoft.com/office/powerpoint/2010/main\" Requires=\"p14\">"
                + "<p:sp><p:nvSpPr><p:cNvPr id=\"70\" name=\"Jump\"><a:hlinkClick r:id=\"rId20\" action=\"ppaction://hlinksldjump\"/></p:cNvPr><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr/></p:sp>"
                + "</mc:Choice><mc:Fallback/></mc:AlternateContent>",
            relationships: [Probe.Relationship(id: "rId20", type: Probe.nsR + "/slide", target: "slide1.xml")])
        let pres = try Probe.read(source)
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.description.contains("rId20"), "\(blocker.description)")
        let url = TemporaryPPTX.url("rel16-slide-jump")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - 舊式 OLE（spid 與 VML 繪圖 part）

    /// 舊式 OLE：`p:oleObj spid` 指的是 VML 繪圖 part 裡 `id` 相同的圖形，投影片與那個
    /// part 之間的 vmlDrawing relationship 沒有任何屬性寫出 Id。它跟著 OLE 物件一起
    /// 保留：VML part、它自己指向預覽圖的 relationship、預覽圖都原樣寫回。
    @Test func `A legacy OLE object keeps the VML drawing its spid names`() throws {
        try Self.roundTrip(Probe.legacyOLE(), label: "rel16-legacy-ole")
    }

    /// 投影片沒有 vmlDrawing relationship，或它的 VML part 裡沒有那個圖形：`spid`
    /// 指不到東西，寫出去 PowerPoint 找不到圖形，照舊拒絕（即使 `r:id` 本身帶得走）。
    @Test(arguments: [false, true])
    func `A legacy OLE object whose VML shape cannot be found is still refused`(withDrawing: Bool) throws {
        let source = Probe.legacyOLE(drawingShapeId: "_x0000_s9999", withDrawing: withDrawing)
        let pres = try Probe.read(source)
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.element == .embeddedObject(.oleObject))
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.description.contains("OLE 內嵌物件 id=32") && blocker.description.contains("_x0000_s1026")
            && blocker.description.contains("VML"), "\(blocker.description)")
        let url = TemporaryPPTX.url("rel16-legacy-ole-refused")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// VML 繪圖 part 帶不走（不在 `preservedParts` 裡）時，OLE 物件也帶不走。
    @Test func `A legacy OLE object is refused when its VML drawing part is gone`() throws {
        var pres = try Probe.read(Probe.legacyOLE())
        #expect(pres.writeBlockers.map(\.description) == [])
        let drawing = try #require(pres.preservedParts.first { $0.name == "ppt/drawings/vmlDrawing1.vml" })
        pres.preservedParts.removeAll { $0.name == drawing.name }
        // 讀檔時記下的 relationship 還在，但圖形所在的 part 不見了：spid 對不上任何 part。
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.reason == .relationshipReference(part: .wholeElement, attributes: ["r:id"]))
        #expect(blocker.description.contains("_x0000_s1026"), "\(blocker.description)")
    }

    /// 刪掉 OLE 物件之後，VML 繪圖 part、它的預覽圖與內嵌物件都不寫出。
    @Test func `Deleting the legacy OLE object drops its VML drawing and preview image`() throws {
        var pres = try Probe.read(Probe.legacyOLE())
        pres.slides[0].elements.removeAll { element in
            if case .raw = element { return true }
            return false
        }
        #expect(pres.writeBlockers.map(\.description) == [])
        try TemporaryPPTX.written(pres, "rel16-legacy-ole-deleted") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try Probe.addedPartNames(in: package) == [])
            #expect(try Probe.mediaPartNames(in: package) == ["ppt/media/\(PictureProbePackage.mediaFileName)"])
        }
    }

    /// 真實檔案：`header.pptx`（PowerPoint 2007 的 OLE 寫法，三張投影片各有一個
    /// `p:oleObj spid`）。OLE 物件不再是 blocker；存得了檔時，每張投影片的 VML
    /// 繪圖 part 與內嵌物件都與來源位元組相同，投影片的 rels 仍然指著它們。
    @Test func `The OLE objects of header dot pptx are carried with their VML drawings`() throws {
        let fixture = try #require(RealFileTests.fixturePath("header.pptx"))
        let pres = try PptxReader.read(from: fixture)
        let relationshipBlockers = pres.writeBlockers.filter {
            if case .relationshipReference = $0.reason, case .embeddedObject(.oleObject)? = $0.element { return true }
            return false
        }
        #expect(relationshipBlockers.map(\.description) == [])

        let source = try PackageInspector(fixture)
        defer { source.cleanup() }
        let drawings = try source.partNames().filter { $0.hasPrefix("ppt/drawings/") && $0.hasSuffix(".vml") }
        let embeddings = try source.partNames().filter { $0.hasPrefix("ppt/embeddings/") }
        #expect(drawings.count == 3 && embeddings.count == 3, "fixture assumption: \(drawings) \(embeddings)")
        for name in drawings + embeddings {
            let kept = try #require(pres.preservedParts.first { $0.name == name }, "\(name) 沒有讀進 preservedParts")
            #expect(try kept.data == Data(contentsOf: source.root.appendingPathComponent(name)))
        }

        // 這個檔案若還有別種 blocker（與 #16 無關），就只檢查到這裡。
        guard pres.writeBlockers.isEmpty else { return }
        try TemporaryPPTX.written(pres, "rel16-header") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try Probe.integrityViolations(package) == [])
            for name in drawings + embeddings {
                #expect((try? Data(contentsOf: package.root.appendingPathComponent(name)))
                    == (try? Data(contentsOf: source.root.appendingPathComponent(name))), "\(name) 的內容")
                #expect(try package.contentType(of: name) == source.contentType(of: name), "\(name) 的 content type")
            }
            let writtenSlides = try package.partNames().filter { $0.hasPrefix("ppt/slides/slide") }
            let withDrawing = try writtenSlides.filter { slide in
                try package.relationships(of: slide).contains { $0.type == Probe.vmlDrawingType }
            }
            #expect(withDrawing.count == 3, "\(withDrawing)")
        }
    }

    /// 音訊／影片（#5）不受 #16 影響：仍然是 `unsupportedMedia`，仍然拒絕存檔。
    @Test func `A slide with audio is still refused as unsupported media`() throws {
        let fixture = try #require(RealFileTests.fixturePath("audio.pptx"))
        let pres = try PptxReader.read(from: fixture)
        #expect(pres.writeBlockers.contains { $0.reason == .unsupportedMedia })
        let url = TemporaryPPTX.url("rel16-audio")
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        if case .writeError(let message)? = error {
            #expect(message.contains("音訊"), "\(message)")
        } else {
            Issue.record("expected .writeError, got \(String(describing: error))")
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
