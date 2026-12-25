import Foundation
import Testing
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#16 的測試素材：一張投影片，上面有一張 typed 圖片
/// （`Picture(id: 5, name: "Probe")`），後面接著測試指定的元素；投影片的 rels、
/// 其他 part（圖表、SmartArt 的各個 part、內嵌活頁簿……）、`ppt/media/` 裡的檔案
/// 與 `[Content_Types].xml` 的項目都由測試決定。
///
/// 底稿用 `PptxWriter` 寫出（所以母片、版面配置、佈景主題都齊全），再改寫投影片
/// 與它的 rels。來源檔刻意不用 writer 會配的 Id：版面配置是 `rId9`、typed 圖片
/// 是 `rId7`，把 `rId1`、`rId2` 留給原樣片段——writer 若照舊從 `rId1`／`rId2`
/// 配起而不避開保留的 Id，就會與它們撞號。
enum RelationshipProbePackage {
    static let nsA = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let nsP = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let nsR = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let nsMC = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    static let nsC = "http://schemas.openxmlformats.org/drawingml/2006/chart"
    static let nsDgm = "http://schemas.openxmlformats.org/drawingml/2006/diagram"
    static let nsDsp = "http://schemas.microsoft.com/office/drawing/2008/diagram"

    static let imageType = nsR + "/image"
    static let layoutType = nsR + "/slideLayout"
    static let chartType = nsR + "/chart"
    static let hyperlinkType = nsR + "/hyperlink"
    static let diagramDrawingType = "http://schemas.microsoft.com/office/2007/relationships/diagramDrawing"

    static let slidePart = "ppt/slides/slide1.xml"
    /// 來源檔裡 typed 圖片與版面配置的 relationship Id。
    static let sourcePictureId = "rId7"
    static let sourceLayoutId = "rId9"

    struct Relationship: Equatable {
        var id: String
        var type: String
        var target: String
        var external = false
    }

    struct Part {
        var name: String
        var data: Data
        /// `Override` 的 content type；`nil` 表示靠 `Source.defaults` 的副檔名項目。
        var contentType: String?
        var relationships: [Relationship] = []
    }

    /// 來源檔在底稿之外多出來的內容。
    struct Source {
        /// 接在 typed 圖片之後的 `p:spTree` 子元素。
        var shapeTreeXML = ""
        /// 投影片 rels 裡，版面配置與 typed 圖片以外的 relationship。
        var relationships: [Relationship] = []
        var parts: [Part] = []
        /// `ppt/media/` 裡多出來的檔案（檔名 → 內容）。
        var media: [String: Data] = [:]
        /// `[Content_Types].xml` 多出來的 `Default`（副檔名 → content type）。
        var defaults: [String: String] = [:]

        static func + (lhs: Source, rhs: Source) -> Source {
            Source(shapeTreeXML: lhs.shapeTreeXML + rhs.shapeTreeXML,
                   relationships: lhs.relationships + rhs.relationships,
                   parts: lhs.parts + rhs.parts,
                   media: lhs.media.merging(rhs.media) { first, _ in first },
                   defaults: lhs.defaults.merging(rhs.defaults) { first, _ in first })
        }
    }

    // MARK: - 情境

    /// typed 圖片自己的圖。來源檔與檢查都用這一份，不假設兩次產生的位元組相同。
    static let probeImage: Data = png(8)

    static func png(_ side: Int) -> Data {
        // 邊長不同，位元組就不同：每個 media 檔都能用內容認出來。
        (try? GeneratedImage.png(width: side, height: side)) ?? Data("png-\(side)".utf8)
    }

    static func xml(_ body: String) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + body).utf8)
    }

    static func pictureFill(_ id: String) -> String {
        "<a:blipFill><a:blip r:embed=\"\(id)\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>"
    }

    /// 兩個以圖片填色的形狀，用的正是 writer 以前會配給版面配置與第一張圖片的
    /// `rId1`、`rId2`。
    static var pictureFilledShapes: Source {
        Source(
            shapeTreeXML: SpPrProbePackage.shapeXML(
                id: 20, name: "FillA", spPrInner: SpPrProbePackage.rectGeometry + pictureFill("rId2"), style: false)
                + SpPrProbePackage.shapeXML(
                    id: 21, name: "FillB", spPrInner: SpPrProbePackage.rectGeometry + pictureFill("rId1"), style: false),
            relationships: [
                Relationship(id: "rId2", type: imageType, target: "../media/fill-a.png"),
                Relationship(id: "rId1", type: imageType, target: "../media/fill-b.png"),
            ],
            media: ["fill-a.png": png(10), "fill-b.png": png(11)])
    }

    static func picture(id: Int, name: String, blipAttributes: String) -> String {
        PictureProbePackage.pictureXML(id: id, name: name)
            .replacingOccurrences(of: "<a:blip r:embed=\"rId2\"/>", with: "<a:blip \(blipAttributes)/>")
    }

    /// `mc:AlternateContent`，Choice 與 Fallback 各一張圖片。
    static var alternateContentPicture: Source {
        Source(
            shapeTreeXML: "<mc:AlternateContent xmlns:mc=\"\(nsMC)\">"
                + "<mc:Choice xmlns:a14=\"http://schemas.microsoft.com/office/drawing/2010/main\" Requires=\"a14\">"
                + picture(id: 30, name: "ChoicePic", blipAttributes: "r:embed=\"rId3\"") + "</mc:Choice>"
                + "<mc:Fallback>" + picture(id: 31, name: "FallbackPic", blipAttributes: "r:embed=\"rId4\"") + "</mc:Fallback>"
                + "</mc:AlternateContent>",
            relationships: [
                Relationship(id: "rId3", type: imageType, target: "../media/choice.png"),
                Relationship(id: "rId4", type: imageType, target: "../media/fallback.png"),
            ],
            media: ["choice.png": png(12), "fallback.png": png(13)])
    }

    static func graphicFrame(id: Int, name: String, uri: String, body: String) -> String {
        WriteBlockerReportingTests.graphicFrame(id: id, name: name, uri: uri, body: body)
    }

    static let chartContentType = "application/vnd.openxmlformats-officedocument.drawingml.chart+xml"
    static let workbookContentType = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    /// 圖表：`c:chart r:id` 指向圖表 part，圖表 part 有自己的 content type 與
    /// relationship——內嵌活頁簿、外部連結、樣式 part（同目錄的相對路徑）、色彩 part
    /// （從封裝根目錄寫起的路徑）與一張圖片。
    static var chart: Source {
        let chartXML = "<c:chartSpace xmlns:c=\"\(nsC)\" xmlns:a=\"\(nsA)\" xmlns:r=\"\(nsR)\">"
            + "<c:chart><c:plotArea><c:layout/></c:plotArea></c:chart>"
            + "<c:spPr><a:blipFill><a:blip r:embed=\"rId4\"/></a:blipFill></c:spPr>"
            + "<c:externalData r:id=\"rId1\"><c:autoUpdate val=\"0\"/></c:externalData></c:chartSpace>"
        return Source(
            shapeTreeXML: graphicFrame(id: 45, name: "Chart 1", uri: nsC, body: "<c:chart xmlns:c=\"\(nsC)\" r:id=\"rId5\"/>"),
            relationships: [Relationship(id: "rId5", type: chartType, target: "../charts/chart1.xml")],
            parts: [
                Part(name: "ppt/charts/chart1.xml", data: xml(chartXML), contentType: chartContentType, relationships: [
                    Relationship(id: "rId1", type: nsR + "/package", target: "../embeddings/Microsoft_Excel_Sheet1.xlsx"),
                    Relationship(id: "rId2", type: nsR + "/oleObject", target: "file:///C:\\Data\\book%20one.xlsx", external: true),
                    Relationship(id: "rId3", type: "http://schemas.microsoft.com/office/2011/relationships/chartStyle", target: "style1.xml"),
                    Relationship(id: "rId4", type: imageType, target: "../media/chart-fill.png"),
                    Relationship(id: "rId5", type: "http://schemas.microsoft.com/office/2011/relationships/chartColorStyle",
                                 target: "/ppt/charts/colors1.xml"),
                ]),
                Part(name: "ppt/embeddings/Microsoft_Excel_Sheet1.xlsx", data: Data((0..<300).map { UInt8($0 % 251) }), contentType: nil),
                Part(name: "ppt/charts/style1.xml", data: xml("<cs:chartStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\" id=\"201\"/>"),
                     contentType: "application/vnd.ms-office.chartstyle+xml"),
                Part(name: "ppt/charts/colors1.xml", data: xml("<cs:colorStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\" meth=\"cycle\" id=\"10\"/>"),
                     contentType: "application/vnd.ms-office.chartcolorstyle+xml"),
            ],
            media: ["chart-fill.png": png(14)],
            defaults: ["xlsx": workbookContentType])
    }

    static let vmlDrawingType = nsR + "/vmlDrawing"
    static let oleObjectContentType = "application/vnd.openxmlformats-officedocument.oleObject"
    static let vmlContentType = "application/vnd.openxmlformats-officedocument.vmlDrawing"

    /// VML 繪圖 part：一個 `id` 為 `shapeId` 的圖形，預覽圖是它自己的 `rId1`。
    static func vmlDrawing(shapeId: String) -> Data {
        Data(("<xml xmlns:v=\"urn:schemas-microsoft-com:vml\" xmlns:o=\"urn:schemas-microsoft-com:office:office\">"
            + "<o:shapelayout v:ext=\"edit\"><o:idmap v:ext=\"edit\" data=\"1\"/></o:shapelayout>"
            + "<v:shape id=\"\(shapeId)\" type=\"#_x0000_t75\" style='position:absolute;left:10pt;top:10pt'>"
            + "<v:imagedata o:relid=\"rId1\" o:title=\"\"/></v:shape></xml>").utf8)
    }

    /// 舊式 OLE 物件（PowerPoint 2007 的寫法，`header.pptx` 就是這樣）：
    /// `p:oleObj spid` 指向 VML 繪圖 part 裡的圖形。投影片的 vmlDrawing relationship
    /// （`rId21`）沒有任何屬性引用；VML part 有自己的 relationship 指向預覽圖。
    /// `drawingShapeId` 是 VML 裡那個圖形的 `id`，預設與 `spid` 相同。
    static func legacyOLE(drawingShapeId: String = "_x0000_s1026", withDrawing: Bool = true) -> Source {
        let ole = graphicFrame(
            id: 32, name: "Object 1", uri: "http://schemas.openxmlformats.org/presentationml/2006/ole",
            body: "<p:oleObj spid=\"_x0000_s1026\" name=\"Worksheet\" r:id=\"rId14\" imgW=\"100\" imgH=\"100\" progId=\"Excel.Sheet.12\"><p:embed/></p:oleObj>")
        var source = Source(
            shapeTreeXML: ole,
            relationships: [Relationship(id: "rId14", type: nsR + "/oleObject", target: "../embeddings/oleObject1.bin")],
            parts: [Part(name: "ppt/embeddings/oleObject1.bin", data: Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1]), contentType: nil)],
            defaults: ["bin": oleObjectContentType, "vml": vmlContentType])
        if withDrawing {
            source.relationships.append(Relationship(id: "rId21", type: vmlDrawingType, target: "../drawings/vmlDrawing1.vml"))
            source.parts.append(Part(name: "ppt/drawings/vmlDrawing1.vml", data: vmlDrawing(shapeId: drawingShapeId), contentType: nil,
                                     relationships: [Relationship(id: "rId1", type: imageType, target: "../media/ole-preview.png")]))
            source.media["ole-preview.png"] = png(11)
        }
        return source
    }

    /// SmartArt：`dgm:relIds` 的四個 Id，加上資料 part 以 `dataModelExt relId` 指名的
    /// drawing relationship（`drawingId`）——投影片 XML 裡沒有任何屬性引用它。
    static func smartArt(drawingId: String = "rId6") -> Source {
        let diagramML = "application/vnd.openxmlformats-officedocument.drawingml"
        let dataXML = "<dgm:dataModel xmlns:dgm=\"\(nsDgm)\" xmlns:a=\"\(nsA)\" xmlns:r=\"\(nsR)\">"
            + "<dgm:ptLst><dgm:pt modelId=\"1\"><dgm:spPr><a:blipFill><a:blip r:embed=\"rId1\"/></a:blipFill></dgm:spPr></dgm:pt></dgm:ptLst>"
            + "<dgm:extLst><a:ext uri=\"\(nsDsp)\">"
            + "<dsp:dataModelExt xmlns:dsp=\"\(nsDsp)\" relId=\"\(drawingId)\" minVer=\"\(nsDgm)\"/>"
            + "</a:ext></dgm:extLst></dgm:dataModel>"
        return Source(
            shapeTreeXML: graphicFrame(
                id: 50, name: "Diagram 1", uri: nsDgm,
                body: "<dgm:relIds xmlns:dgm=\"\(nsDgm)\" r:dm=\"rId10\" r:lo=\"rId11\" r:qs=\"rId12\" r:cs=\"rId13\"/>"),
            relationships: [
                Relationship(id: "rId10", type: nsR + "/diagramData", target: "../diagrams/data1.xml"),
                Relationship(id: "rId11", type: nsR + "/diagramLayout", target: "../diagrams/layout1.xml"),
                Relationship(id: "rId12", type: nsR + "/diagramQuickStyle", target: "../diagrams/quickStyle1.xml"),
                Relationship(id: "rId13", type: nsR + "/diagramColors", target: "../diagrams/colors1.xml"),
                Relationship(id: drawingId, type: diagramDrawingType, target: "../diagrams/drawing1.xml"),
            ],
            parts: [
                Part(name: "ppt/diagrams/data1.xml", data: xml(dataXML), contentType: "\(diagramML).diagramData+xml", relationships: [
                    Relationship(id: "rId1", type: imageType, target: "../media/diagram.png"),
                ]),
                Part(name: "ppt/diagrams/layout1.xml", data: xml("<dgm:layoutDef xmlns:dgm=\"\(nsDgm)\" uniqueId=\"probe\"/>"),
                     contentType: "\(diagramML).diagramLayout+xml"),
                Part(name: "ppt/diagrams/quickStyle1.xml", data: xml("<dgm:styleDef xmlns:dgm=\"\(nsDgm)\" uniqueId=\"probe-style\"/>"),
                     contentType: "\(diagramML).diagramStyle+xml"),
                Part(name: "ppt/diagrams/colors1.xml", data: xml("<dgm:colorsDef xmlns:dgm=\"\(nsDgm)\" uniqueId=\"probe-colors\"/>"),
                     contentType: "\(diagramML).diagramColors+xml"),
                Part(name: "ppt/diagrams/drawing1.xml",
                     data: xml("<dsp:drawing xmlns:dsp=\"\(nsDsp)\" xmlns:a=\"\(nsA)\" xmlns:r=\"\(nsR)\"><dsp:spTree><dsp:sp modelId=\"1\"><dsp:spPr><a:blipFill><a:blip r:embed=\"rId1\"/></a:blipFill></dsp:spPr></dsp:sp></dsp:spTree></dsp:drawing>"),
                     contentType: "application/vnd.ms-office.drawingml.diagramDrawing+xml", relationships: [
                        Relationship(id: "rId1", type: imageType, target: "../media/diagram.png"),
                     ]),
            ],
            media: ["diagram.png": png(15)])
    }

    /// 原樣片段引用外部 relationship：未建模元素裡的超連結與連結圖片（`r:link`）。
    static var externalReferences: Source {
        let linkedShape = "<p:sp><p:nvSpPr><p:cNvPr id=\"60\" name=\"Linked\"><a:hlinkClick r:id=\"rId14\"/></p:cNvPr><p:cNvSpPr/><p:nvPr/></p:nvSpPr>"
            + "<p:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"914400\" cy=\"914400\"/></a:xfrm>\(SpPrProbePackage.rectGeometry)</p:spPr></p:sp>"
        return Source(
            shapeTreeXML: "<mc:AlternateContent xmlns:mc=\"\(nsMC)\"><mc:Choice xmlns:p14=\"http://schemas.microsoft.com/office/powerpoint/2010/main\" Requires=\"p14\">"
                + linkedShape + picture(id: 61, name: "LinkedPic", blipAttributes: "r:link=\"rId15\"")
                + "</mc:Choice><mc:Fallback/></mc:AlternateContent>",
            relationships: [
                Relationship(id: "rId14", type: hyperlinkType, target: "https://example.com/a?b=1&c=2", external: true),
                Relationship(id: "rId15", type: imageType, target: "file:///C:/pics/linked%20one.png", external: true),
            ])
    }

    /// 表格儲存格的圖片填色（`a:tcPr` 的 `a:blipFill`，#17 起登記為原樣片段）。
    static var tableCellPictureFill: Source {
        Source(
            shapeTreeXML: TableProbePackage.frameXML(headerCellProperties: "<a:tcPr>" + pictureFill("rId16") + "</a:tcPr>"),
            relationships: [Relationship(id: "rId16", type: imageType, target: "../media/cell.png")],
            media: ["cell.png": png(16)])
    }

    /// 以上全部放在同一張投影片。
    static var everything: Source {
        pictureFilledShapes + alternateContentPicture + chart + smartArt() + externalReferences + tableCellPictureFill
    }

    // MARK: - 建立來源檔

    static func relationshipsXML(_ relationships: [Relationship]) -> String {
        let entries = relationships.map { rel in
            "<Relationship Id=\"\(rel.id)\" Type=\"\(rel.type)\" Target=\"\(PptxWriter.escapeXML(rel.target))\""
                + (rel.external ? " TargetMode=\"External\"" : "") + "/>"
        }.joined()
        return "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
            + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(entries)</Relationships>"
    }

    static func relationshipsPartName(of partName: String) -> String {
        let name = partName as NSString
        return "\(name.deletingLastPathComponent)/_rels/\(name.lastPathComponent).rels"
    }

    /// 建出來源檔，回傳暫存檔 URL（呼叫端負責刪除）。
    static func build(_ source: Source, label: String = "rel-probe") throws -> URL {
        let url = TemporaryPPTX.url(label)
        try PptxWriter.write(try PictureProbePackage.basePresentation(), to: url)
        let unpacked = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(unpacked) }

        func write(_ data: Data, to partName: String) throws {
            let file = unpacked.appendingPathComponent(partName)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }

        let slideURL = unpacked.appendingPathComponent(slidePart)
        var slide = try String(contentsOf: slideURL, encoding: .utf8)
        guard let treeEnd = slide.range(of: "</p:spTree>") else {
            throw PPTXError.parseError("fixture assumption: the writer's slide has a literal </p:spTree>")
        }
        slide.replaceSubrange(treeEnd, with: source.shapeTreeXML + "</p:spTree>")
        guard let ownBlip = slide.range(of: "r:embed=\"rId2\"") else {
            throw PPTXError.parseError("fixture assumption: the writer gave the picture r:embed=\"rId2\"")
        }
        // 第一個出現的是 typed 圖片自己的（它排在附加的元素之前）。
        slide.replaceSubrange(ownBlip, with: "r:embed=\"\(sourcePictureId)\"")
        try slide.write(to: slideURL, atomically: true, encoding: .utf8)

        let own = [
            Relationship(id: sourceLayoutId, type: layoutType, target: "../slideLayouts/slideLayout1.xml"),
            Relationship(id: sourcePictureId, type: imageType, target: "../media/\(PictureProbePackage.mediaFileName)"),
        ]
        try write(Data(relationshipsXML(own + source.relationships).utf8), to: relationshipsPartName(of: slidePart))

        for part in source.parts {
            try write(part.data, to: part.name)
            if !part.relationships.isEmpty {
                try write(Data(relationshipsXML(part.relationships).utf8), to: relationshipsPartName(of: part.name))
            }
        }
        for (name, data) in source.media {
            try write(data, to: "ppt/media/\(name)")
        }
        try write(probeImage, to: "ppt/media/\(PictureProbePackage.mediaFileName)")

        let typesURL = unpacked.appendingPathComponent("[Content_Types].xml")
        var types = try String(contentsOf: typesURL, encoding: .utf8)
        guard let typesEnd = types.range(of: "</Types>") else {
            throw PPTXError.parseError("fixture assumption: [Content_Types].xml has a literal </Types>")
        }
        let entries = source.defaults.sorted { $0.key < $1.key }
            .map { "<Default Extension=\"\($0.key)\" ContentType=\"\($0.value)\"/>" }.joined()
            + source.parts.compactMap { part in
                part.contentType.map { "<Override PartName=\"/\(part.name)\" ContentType=\"\($0)\"/>" }
            }.joined()
        types.replaceSubrange(typesEnd, with: entries + "</Types>")
        try types.write(to: typesURL, atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: url)
        try ZipHelper.zip(unpacked, to: url)
        return url
    }

    /// 讀取來源檔（讀完即刪除暫存檔）。
    static func read(_ source: Source) throws -> Presentation {
        let url = try build(source)
        defer { try? FileManager.default.removeItem(at: url) }
        return try PptxReader.read(from: url)
    }

    // MARK: - 檢查寫出的套件

    /// 來源檔裡 `target`（相對於 `sourcePart`）指到的 part 的內容。
    static func sourceBytes(target: String, from sourcePart: String, in source: Source) -> Data? {
        guard let name = PptxReader.resolvePartPath(target: target, relativeTo: sourcePart) else { return nil }
        if let part = source.parts.first(where: { $0.name == name }) { return part.data }
        if name == "ppt/media/\(PictureProbePackage.mediaFileName)" { return probeImage }
        if name.hasPrefix("ppt/media/") { return source.media[String(name.dropFirst("ppt/media/".count))] }
        return nil
    }

    /// 來源片段裡所有 `r:` 屬性的值，依文件順序。
    static func referencedIds(in fragmentXML: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"\sr:[A-Za-z]+="([^"]*)""#)
        let text = fragmentXML as NSString
        return pattern.matches(in: fragmentXML, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range(at: 1)) }
    }

    /// `PackageInspector.integrityViolations`，不含規則 8（「`r:` 屬性只能出現在圖片
    /// 自己的 blip 上」）：#16 之後，原樣片段帶著自己的 relationship 一起寫出，這些
    /// 引用是否有效改由 `verify` 逐一核對。其餘規則（每個 part 都有 content type、
    /// rels 沒有重複的 Id、內部 relationship 的目標存在、投影片裡每個 `r:` 引用都有
    /// 定義、blip 的 `r:embed` 是 image relationship）照舊。
    static func integrityViolations(_ package: PackageInspector) throws -> [String] {
        try package.integrityViolations(allowingPreservedReferences: true)
    }

    /// 核對 `relationships`（來源檔 `sourcePart` 的 relationship）都原封不動地出現在
    /// 寫出的 `writtenPart` 的 rels 裡：同一個 Id、同一個 Type、同樣是內部或外部，
    /// 外部的 Target 一字不差，內部的 Target 解析到的 part 內容與來源相同。
    static func expectCarried(
        _ relationships: [Relationship], of sourcePart: String, in source: Source, package: PackageInspector
    ) throws {
        let written = try package.relationships(of: sourcePart)
        for expected in relationships {
            let matches = written.filter { $0.id == expected.id }
            guard matches.count == 1, let found = matches.first else {
                Issue.record("\(sourcePart)：Id \(expected.id) 在寫出的 rels 裡出現 \(matches.count) 次，應為 1 次")
                continue
            }
            #expect(found.type == expected.type, "\(sourcePart) \(expected.id) 的 Type")
            #expect(found.isExternal == expected.external, "\(sourcePart) \(expected.id) 的 TargetMode")
            if expected.external {
                #expect(found.target == expected.target, "\(sourcePart) \(expected.id) 的外部 Target")
            } else {
                let name = try #require(package.resolve(found, from: sourcePart), "\(sourcePart) \(expected.id) 的 Target 解析不到 part")
                let writtenBytes = try? Data(contentsOf: package.root.appendingPathComponent(name))
                let original = sourceBytes(target: expected.target, from: sourcePart, in: source)
                #expect(original != nil, "probe assumption: \(expected.target) is a part of the source")
                #expect(writtenBytes == original, "\(sourcePart) \(expected.id) → \(name) 的內容與來源的 \(expected.target) 不同")
            }
        }
    }

    /// 寫出的套件是否帶著 `source` 的全部內容（見各段的說明）。`extraSlideRelationships`
    /// 是投影片 rels 裡 writer 自己另外會寫的 relationship 個數（備忘稿頁）。
    static func verify(_ package: PackageInspector, carries source: Source, extraSlideRelationships: Int = 0) throws {
        #expect(try integrityViolations(package) == [])

        // 1. 投影片的 rels：保留的 relationship 原封不動；沒有重複的 Id；除了它們
        //    只多出版面配置與 typed 圖片（各自的 Id 不與保留的相同）。
        let slideRels = try package.relationships(of: slidePart)
        try expectCarried(source.relationships, of: slidePart, in: source, package: package)
        #expect(Set(slideRels.map(\.id)).count == slideRels.count, "投影片 rels 有重複的 Id：\(slideRels.map(\.id))")
        #expect(slideRels.count == source.relationships.count + 2 + extraSlideRelationships,
                "投影片 rels：\(slideRels.map { "\($0.id)=\($0.target)" })")
        let preservedIds = Set(source.relationships.map(\.id))
        let layouts = slideRels.filter { $0.type == layoutType }
        #expect(layouts.count == 1 && layouts.allSatisfy { !preservedIds.contains($0.id) })

        // 2. typed 圖片仍然顯示自己的那張圖。
        let slide = try package.xml(slidePart)
        try withExtendedLifetime(slide) {
            let pic = try #require(try slide.nodes(
                forXPath: "/*/*[local-name()='cSld']/*[local-name()='spTree']/*[local-name()='pic']").first as? XMLElement)
            let embed = try #require(pic.probeChild("blipFill")?.probeChild("blip")?
                .attribute(forLocalName: "embed", uri: nsR)?.stringValue)
            #expect(!preservedIds.contains(embed), "typed 圖片的 Id \(embed) 與保留的 relationship 相同")
            let rel = try #require(slideRels.first { $0.id == embed })
            #expect(rel.type == imageType && !rel.isExternal)
            let name = try #require(package.resolve(rel, from: slidePart))
            #expect(try Data(contentsOf: package.root.appendingPathComponent(name)) == probeImage,
                    "typed 圖片指到的不是它自己的圖")

            // 3. 片段裡的引用一個不少、值沒有變。
            //    （同一個元素的屬性沒有固定順序，所以排序後比對。）
            let references = try package.relationshipReferences(in: slidePart)
            #expect(references.sorted() == ([embed] + referencedIds(in: source.shapeTreeXML)).sorted())

            // 4. 片段的 XML 沒有被改寫。
            try expectFragmentsUnchanged(in: slide, source: source)
        }

        // 5. 保留的 part：內容、content type、自己的 rels 都與來源相同。
        for part in source.parts {
            let file = package.root.appendingPathComponent(part.name)
            #expect((try? Data(contentsOf: file)) == part.data, "\(part.name) 的內容")
            let ext = MediaPartPlan.extensionOf((part.name as NSString).lastPathComponent)
            #expect(try package.contentType(of: part.name) == (part.contentType ?? source.defaults[ext]), "\(part.name) 的 content type")
            let written = try package.relationships(of: part.name)
            #expect(written.count == part.relationships.count, "\(part.name) 的 rels：\(written.map(\.id))")
            #expect(Set(written.map(\.id)).count == written.count)
            try expectCarried(part.relationships, of: part.name, in: source, package: package)
        }

        // 6. 套件裡沒有多出別的 part。
        let expectedParts = Set(source.parts.flatMap { part in
            part.relationships.isEmpty ? [part.name] : [part.name, relationshipsPartName(of: part.name)]
        })
        #expect(try addedPartNames(in: package).subtracting(mediaPartNames(in: package)) == expectedParts)
        #expect(try mediaPartNames(in: package).count == source.media.count + 1)
    }

    /// 寫出的套件裡，底稿（一張只有 typed 圖片的投影片）本來沒有的 part；writer 自己
    /// 另外會寫的（其他投影片、備忘稿頁與它的母片、佈景主題）不算。
    static func addedPartNames(in package: PackageInspector) throws -> Set<String> {
        let base = try TemporaryPPTX.written(try PictureProbePackage.basePresentation(), "rel-probe-base") { url in
            let inspector = try PackageInspector(url)
            defer { inspector.cleanup() }
            return Set(try inspector.partNames())
        }
        return Set(try package.partNames()).subtracting(base)
            .filter { name in
                !["ppt/slides/", "ppt/notesSlides/", "ppt/notesMasters/"].contains { name.hasPrefix($0) }
                    && name != "ppt/theme/theme2.xml"
            }
    }

    static func mediaPartNames(in package: PackageInspector) throws -> Set<String> {
        Set(try package.partNames().filter { $0.hasPrefix("ppt/media/") })
    }

    /// 來源的每個頂層元素對照寫出的 `p:spTree` 裡同一個位置的元素（typed 圖片之後）：
    /// 讀成 `.raw` 的元素整個比對；typed 元素（形狀、表格）由 writer 重新組裝，只比對
    /// 它帶著引用的原樣片段（`a:blipFill`、`a:tcPr`）。
    static func expectFragmentsUnchanged(in slide: XMLDocument, source: Source) throws {
        let wrapper = try XMLDocument(
            xmlString: "<probe xmlns:a=\"\(nsA)\" xmlns:r=\"\(nsR)\" xmlns:p=\"\(nsP)\">\(source.shapeTreeXML)</probe>", options: [])
        try withExtendedLifetime(wrapper) {
            let expected = wrapper.rootElement()?.probeChildElements ?? []
            let tree = try #require(try slide.nodes(
                forXPath: "/*/*[local-name()='cSld']/*[local-name()='spTree']").first as? XMLElement)
            let written = Array(tree.probeChildElements.drop { $0.localName != "pic" }.dropFirst())
            try #require(written.count == expected.count,
                         "寫出的 spTree 在 typed 圖片之後有 \(written.count) 個元素，來源有 \(expected.count) 個")
            for (before, after) in zip(expected, written) {
                #expect(before.localName == after.localName)
                func descendants(_ element: XMLElement, _ localName: String) throws -> [String] {
                    try element.nodes(forXPath: ".//*[local-name()='\(localName)']")
                        .compactMap { $0 as? XMLElement }.map(TableProbePackage.canonical)
                }
                let isTable = try !before.nodes(forXPath: ".//*[local-name()='tbl']").isEmpty
                switch (before.localName, isTable) {
                case ("sp", _):
                    #expect(try descendants(after, "blipFill") == descendants(before, "blipFill"))
                case ("graphicFrame", true):
                    #expect(try descendants(after, "tcPr").first == descendants(before, "tcPr").first)
                default:
                    #expect(TableProbePackage.canonical(after) == TableProbePackage.canonical(before))
                }
            }
        }
    }

    /// `part` 的 rels 裡 Id 為 `id` 的 image relationship 指到的 part 的內容；沒有這個
    /// Id、不是內部的 image relationship、或目標不存在時為 `nil`。
    static func imageData(for id: String?, in package: PackageInspector, part: String = slidePart) throws -> Data? {
        let matches = try package.relationships(of: part).filter { $0.id == id }
        guard matches.count == 1, let rel = matches.first, rel.type == imageType,
              let name = package.resolve(rel, from: part) else { return nil }
        return try? Data(contentsOf: package.root.appendingPathComponent(name))
    }

    /// 寫出的投影片整份的正規化文字（比較兩次寫出是否一致用）。
    static func canonicalSlide(_ package: PackageInspector, part: String = slidePart) throws -> String {
        let slide = try package.xml(part)
        return try withExtendedLifetime(slide) {
            TableProbePackage.canonical(try #require(slide.rootElement()))
        }
    }

    static func relationshipSummary(_ package: PackageInspector, of part: String = slidePart) throws -> [String] {
        try package.relationships(of: part)
            .map { "\($0.id) \($0.type) \($0.target)\($0.isExternal ? " External" : "")" }.sorted()
    }
}
