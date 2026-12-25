import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#14 新增的 `Picture` 欄位（`geometryDefinition`／`geometry`、
/// `fill`、`outline`、`effectXML`／`scene3dXML`／`sp3dXML`／`extLstXML`、
/// `blackWhiteMode`、`styleXML`、`fillModeXML`）：讀進來的值、typed setter 是否
/// 生效，以及每一個原樣欄位都登記在 `Presentation.writeBlockers` 的掃描裡。
/// 引用 relationship 的原樣片段必須在存檔時被拒絕，不能寫出懸空或指錯 part 的 rId。
/// 往返後 XML 是否保留在 `PictureShapePropertiesTests`。
struct PictureShapePropertiesModelTests {
    typealias Probe = PictureProbePackage
    typealias RoundTrip = PictureShapePropertiesTests

    private func firstPicture(_ pres: Presentation) throws -> Picture {
        guard case .picture(let picture)? = pres.slides[0].elements.first else {
            throw PPTXError.parseError("expected the slide's first element to be a picture")
        }
        return picture
    }

    private func readPicture(_ xml: String) throws -> (Presentation, Picture) {
        let pres = try Probe.read(shapeTreeXML: xml)
        return (pres, try firstPicture(pres))
    }

    // MARK: - 讀進來的模型

    @Test func `A picture built in code has rect geometry and nothing else`() throws {
        let picture = Picture(id: 2, name: "p")
        #expect(picture.geometryDefinition == .preset("rect", adjustments: []))
        #expect(picture.geometry == .rect)
        #expect(picture.adjustments.isEmpty)
        #expect(picture.fill == nil && picture.outline == nil && picture.styleXML == nil)
        #expect(picture.effectXML == nil && picture.scene3dXML == nil && picture.sp3dXML == nil && picture.extLstXML == nil)
        #expect(picture.blackWhiteMode == nil && picture.fillModeXML == nil)
        #expect(Picture(geometry: .ellipse).geometryDefinition == .preset("ellipse", adjustments: []))
    }

    @Test func `The reader fills in every new field`() throws {
        let geometry = "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val 33333\"/></a:avLst></a:prstGeom>"
        let (_, picture) = try readPicture(Probe.pictureXML(
            blipFillTail: RoundTrip.tile, spPrAttributes: " bwMode=\"auto\"",
            spPrInner: geometry + "<a:solidFill><a:srgbClr val=\"FFCC00\"/></a:solidFill>"
                + "<a:ln w=\"25400\"><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill><a:prstDash val=\"dash\"/></a:ln>"
                + RoundTrip.effectList + RoundTrip.scene3d + RoundTrip.sp3d + RoundTrip.extLst,
            afterSpPr: RoundTrip.style))

        #expect(picture.geometry == .roundRect)
        #expect(picture.adjustments == [GeometryAdjustment(name: "adj", formula: "val 33333")])
        guard case .solid(let color)? = picture.fill else {
            Issue.record("expected a typed solid fill, got \(String(describing: picture.fill))")
            return
        }
        #expect(color == "FFCC00")
        #expect(picture.outline?.width == 25_400)
        #expect(picture.outline?.color == "FF0000")
        #expect(picture.outline?.sourceXML?.contains("prstDash") == true)
        #expect(picture.blackWhiteMode == "auto")
        #expect(picture.effectXML?.contains("outerShdw") == true)
        #expect(picture.scene3dXML?.contains("perspectiveRelaxed") == true)
        #expect(picture.sp3dXML?.contains("bevelT") == true)
        #expect(picture.extLstXML?.contains("shadowObscured") == true)
        #expect(picture.styleXML?.contains("lnRef") == true)
        #expect(picture.fillModeXML?.contains("tile") == true)
        // 位置、大小、圖片本身照舊。
        #expect(picture.position.x == 914_400 && picture.size.width == 1_828_800)
        #expect(picture.mediaFileName != nil)
    }

    @Test func `A custGeom picture reads as the custom sentinel and a preset outside ShapeGeometry as unknown`() throws {
        let (_, custom) = try readPicture(Probe.pictureXML(spPrInner: RoundTrip.custGeom))
        #expect(custom.geometry == .custom)
        guard case .custom(let xml) = custom.geometryDefinition else {
            Issue.record("expected .custom, got \(custom.geometryDefinition)")
            return
        }
        #expect(xml.contains("pathLst"))

        let (_, unlisted) = try readPicture(Probe.pictureXML(spPrInner: "<a:prstGeom prst=\"snip2DiagRect\"><a:avLst/></a:prstGeom>"))
        #expect(unlisted.geometry == .unknown)
        #expect(unlisted.geometryDefinition == .preset("snip2DiagRect", adjustments: []))
    }

    /// 預設的拉伸不留原樣片段：`fillModeXML` 是 nil，不是一段 `<a:stretch>` 字串。
    @Test(arguments: [PictureProbePackage.stretch, "<a:stretch/>", ""])
    func `A default or absent fill mode reads as nil`(fillMode: String) throws {
        let (_, picture) = try readPicture(Probe.pictureXML(blipFillTail: fillMode))
        #expect(picture.fillModeXML == nil)
    }

    /// `spPr` 只有 `a:xfrm`、沒有幾何（版面配置佔位符裡的圖片就是這樣）：維持
    /// `rect`，與修正前寫出的一樣。
    @Test func `A picture whose spPr has no geometry stays a rect`() throws {
        let (_, picture) = try readPicture(Probe.pictureXML(spPrInner: ""))
        #expect(picture.geometryDefinition == .preset("rect", adjustments: []))
    }

    // MARK: - typed setter 與清除

    private func written(_ picture: Picture, from pres: Presentation, _ check: (XMLElement) throws -> Void) throws {
        var pres = pres
        pres.slides[0].elements[0] = .picture(picture)
        try TemporaryPPTX.written(pres, "pic-edit") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            try check(try #require(try Probe.writtenPicture(in: package)))
        }
    }

    /// typed setter 一定勝過讀進來的自訂路徑（與 `Shape.geometry` 同一個語意）。
    @Test func `Setting a typed geometry on a custGeom picture replaces the custom path`() throws {
        let (pres, read) = try readPicture(Probe.pictureXML(spPrInner: RoundTrip.custGeom))
        var picture = read
        picture.geometry = .ellipse
        try written(picture, from: pres) { pic in
            let spPr = try #require(pic.probeChild("spPr"))
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom"])
            #expect(spPr.probeChild("prstGeom")?.probeAttribute("prst") == "ellipse")
        }
    }

    /// 設回目前的檢視不動任何東西：調整值留著。
    @Test func `Assigning the current geometry view back keeps the adjustments`() throws {
        let geometry = "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val 33333\"/></a:avLst></a:prstGeom>"
        var picture = try readPicture(Probe.pictureXML(spPrInner: geometry)).1
        picture.geometry = picture.geometry
        #expect(picture.adjustments == [GeometryAdjustment(name: "adj", formula: "val 33333")])
    }

    /// 每個欄位設成 nil 就不再寫出，圖片回到「方形、拉伸、無外框、無效果」。
    @Test func `Clearing every field writes a plain picture again`() throws {
        let (pres, read) = try readPicture(Probe.pictureXML(
            blipFillTail: RoundTrip.tile, spPrAttributes: " bwMode=\"auto\"",
            spPrInner: RoundTrip.custGeom + "<a:noFill/>" + RoundTrip.line + RoundTrip.effectList
                + RoundTrip.scene3d + RoundTrip.sp3d + RoundTrip.extLst,
            afterSpPr: RoundTrip.style))
        var picture = read
        picture.geometry = .rect
        picture.fill = nil
        picture.outline = nil
        picture.effectXML = nil
        picture.scene3dXML = nil
        picture.sp3dXML = nil
        picture.extLstXML = nil
        picture.blackWhiteMode = nil
        picture.styleXML = nil
        picture.fillModeXML = nil
        try written(picture, from: pres) { pic in
            #expect(pic.probeChildNames == ["nvPicPr", "blipFill", "spPr"])
            #expect(pic.probeChild("blipFill")?.probeChildNames == ["blip", "stretch"])
            let spPr = try #require(pic.probeChild("spPr"))
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom"])
            #expect(spPr.probeChild("prstGeom")?.probeAttribute("prst") == "rect")
            #expect((spPr.attributes ?? []).isEmpty)
        }
    }

    /// 讀進來的外框只改線寬：以原始 `<a:ln>` 為底改寫 `w`，虛線、`cap`、帶色彩
    /// 變換的主題色原封不動（`ShapeOutline` 的合併寫出，與形狀共用）。
    @Test func `Changing only the width of a picture's outline keeps the rest of the line`() throws {
        let (pres, read) = try readPicture(Probe.pictureXML(spPrInner: Probe.rectGeometry + RoundTrip.line))
        var picture = read
        #expect(picture.outline?.width == 38_100)
        #expect(picture.outline?.color == nil, "a theme color with a transform has no typed value")
        picture.outline?.width = 76_200
        try written(picture, from: pres) { pic in
            let ln = try #require(pic.probeChild("spPr")?.probeChild("ln"))
            #expect(ln.probeAttribute("w") == "76200")
            #expect(ln.probeAttribute("cap") == "rnd")
            #expect(ln.probeChildNames == ["solidFill", "prstDash", "round"])
            #expect(ln.probeChild("solidFill")?.probeChild("schemeClr")?.probeChild("lumMod")?.probeAttribute("val") == "75000")
        }
    }

    /// 程式建出來的外框（沒有原始 XML）由 typed 欄位組出，與 `Shape` 相同。
    @Test func `An outline built in code is written for a picture`() throws {
        let pres = try Probe.basePresentation()
        var picture = try firstPicture(pres)
        picture.outline = ShapeOutline(color: "00AA00", width: 19_050)
        picture.geometry = .ellipse
        try written(picture, from: pres) { pic in
            let spPr = try #require(pic.probeChild("spPr"))
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "ln"])
            #expect(spPr.probeChild("ln")?.probeAttribute("w") == "19050")
            #expect(spPr.probeChild("ln")?.probeChild("solidFill")?.probeChild("srgbClr")?.probeAttribute("val") == "00AA00")
        }
    }

    // MARK: - 原樣片段的 relationship 引用：拒絕存檔

    /// `Picture` 的每一個原樣欄位都登記在 `writeBlockers` 的掃描裡：手動放進一段帶
    /// relationships 命名空間屬性的片段（前綴故意用 `rel:` 而不是 `r:`，判斷看
    /// 命名空間，不看前綴字串），每一個都要被列為 blocker，`PptxWriter.write` 拒絕
    /// 存檔且不留下任何檔案。
    enum RawField: String, CaseIterable {
        case geometry, fill, outline, effects, scene3d, shape3d, extensionList, style, blipFillMode

        var part: WriteBlocker.PassthroughPart {
            switch self {
            case .geometry: return .geometry
            case .fill: return .fill
            case .outline: return .outline
            case .effects: return .effects
            case .scene3d: return .scene3d
            case .shape3d: return .shape3d
            case .extensionList: return .extensionList
            case .style: return .style
            case .blipFillMode: return .blipFillMode
            }
        }

        /// 一段根元素合乎該位置、裡面帶一個 `rel:embed` 的片段。
        var fragment: String {
            let nsA = PictureProbePackage.nsA, nsP = PictureProbePackage.nsP
            let blip = "<a:blip xmlns:rel=\"\(PictureProbePackage.nsR)\" rel:embed=\"rId7\"/>"
            let blipFill = "<a:blipFill>\(blip)</a:blipFill>"
            switch self {
            case .geometry: return "<a:custGeom xmlns:a=\"\(nsA)\"><a:pathLst/><a:extLst><a:ext uri=\"{X}\">\(blip)</a:ext></a:extLst></a:custGeom>"
            case .fill: return "<a:blipFill xmlns:a=\"\(nsA)\">\(blip)<a:stretch><a:fillRect/></a:stretch></a:blipFill>"
            case .outline: return "<a:ln xmlns:a=\"\(nsA)\"><a:extLst><a:ext uri=\"{X}\">\(blip)</a:ext></a:extLst></a:ln>"
            case .effects: return "<a:effectDag xmlns:a=\"\(nsA)\"><a:fillOverlay blend=\"over\">\(blipFill)</a:fillOverlay></a:effectDag>"
            case .scene3d: return "<a:scene3d xmlns:a=\"\(nsA)\"><a:camera prst=\"orthographicFront\"/><a:lightRig rig=\"threePt\" dir=\"t\"/><a:extLst><a:ext uri=\"{X}\">\(blip)</a:ext></a:extLst></a:scene3d>"
            case .shape3d: return "<a:sp3d xmlns:a=\"\(nsA)\"><a:extLst><a:ext uri=\"{X}\">\(blip)</a:ext></a:extLst></a:sp3d>"
            case .extensionList: return "<a:extLst xmlns:a=\"\(nsA)\"><a:ext uri=\"{X}\">\(blipFill)</a:ext></a:extLst>"
            case .style: return "<p:style xmlns:p=\"\(nsP)\" xmlns:a=\"\(nsA)\"><a:lnRef idx=\"1\"><a:schemeClr val=\"accent1\"/></a:lnRef><a:fillRef idx=\"0\">\(blip)</a:fillRef></p:style>"
            case .blipFillMode: return "<a:tile xmlns:a=\"\(nsA)\" xmlns:rel=\"\(PictureProbePackage.nsR)\" rel:id=\"rId7\"/>"
            }
        }

        var attributeName: String { self == .blipFillMode ? "rel:id" : "rel:embed" }

        func apply(to picture: inout Picture) {
            switch self {
            case .geometry: picture.geometryDefinition = .custom(fragment)
            case .fill: picture.fill = .raw(fragment)
            case .outline:
                // 外框的原始 XML 只有 `PptxReader` 會設定（`source` 不是公開欄位）。
                var outline = ShapeOutline()
                outline.source = ShapeOutline.Source(xml: fragment, color: nil, width: nil, headEnd: nil, tailEnd: nil)
                picture.outline = outline
            case .effects: picture.effectXML = fragment
            case .scene3d: picture.scene3dXML = fragment
            case .shape3d: picture.sp3dXML = fragment
            case .extensionList: picture.extLstXML = fragment
            case .style: picture.styleXML = fragment
            case .blipFillMode: picture.fillModeXML = fragment
            }
        }
    }

    @Test(arguments: RawField.allCases)
    func `A relationship reference in any raw field of a picture is refused at save`(field: RawField) throws {
        var pres = try Probe.basePresentation()
        var picture = try firstPicture(pres)
        field.apply(to: &picture)
        pres.slides[0].elements[0] = .picture(picture)

        #expect(pres.writeBlockers == [
            WriteBlocker(slideIndex: 0, element: .picture, elementId: 5, elementName: "Probe",
                         reason: .relationshipReference(part: field.part, attributes: [field.attributeName])),
        ])

        let url = TemporaryPPTX.url("pic-blocked-\(field.rawValue)")
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        guard case .writeError(let message)? = error else {
            Issue.record("expected .writeError, got \(String(describing: error))")
            return
        }
        #expect(message.contains("圖片 id=5「Probe」"), "the message must name the picture: \(message)")
        #expect(message.contains("relationship"), "\(message)")
        #expect(!FileManager.default.fileExists(atPath: url.path), "nothing may be written")
    }

    /// 來源檔裡真的會出現的情況：圖片的 `spPr` 自己帶圖片填色（`a:blipFill r:embed`）。
    /// #14 起這段原樣保留；當時引用 relationship 的片段一律拒絕存檔，
    /// PsychQuant/pptx-swift#16 之後填色的 `rId2` 連同它指到的圖一起保留。來源檔的
    /// `rId2` 正好是 writer 以前會配給這張圖片自己的 Id：現在填色留著 `rId2`，圖片
    /// 自己的 `a:blip` 改用別的 Id，兩者都指到原本那張圖。換成 typed 填色之後，圖片
    /// 自己的 `a:blip r:embed` 回到 `rId2`。
    @Test func `A picture read with a picture fill in its spPr keeps the fill's image, and the fill can be replaced`() throws {
        let spPrFill = "<a:blipFill><a:blip r:embed=\"rId2\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill>"
        var (pres, picture) = try readPicture(Probe.pictureXML(spPrInner: Probe.rectGeometry + spPrFill))
        #expect(pres.writeBlockers == [])
        let image = try #require(pres.images.first { $0.fileName == Probe.mediaFileName }?.data)
        try TemporaryPPTX.written(pres, "pic-sppr-blipfill") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try RelationshipProbePackage.integrityViolations(package) == [])
            let pic = try #require(try Probe.writtenPicture(in: package))
            let fillId = pic.probeChild("spPr")?.probeChild("blipFill")?.probeChild("blip")?
                .attribute(forLocalName: "embed", uri: Probe.nsR)?.stringValue
            let ownId = pic.probeChild("blipFill")?.probeChild("blip")?
                .attribute(forLocalName: "embed", uri: Probe.nsR)?.stringValue
            #expect(fillId == "rId2", "the fill fragment is written as it was read")
            #expect(ownId != nil && ownId != fillId, "the picture's own blip takes an Id the fill does not use")
            #expect(try RelationshipProbePackage.imageData(for: fillId, in: package) == image)
            #expect(try RelationshipProbePackage.imageData(for: ownId, in: package) == image)
        }

        picture.fill = .noFill
        pres.slides[0].elements[0] = .picture(picture)
        #expect(pres.writeBlockers == [])
        try written(picture, from: pres) { pic in
            #expect(pic.probeChild("spPr")?.probeChildNames == ["xfrm", "prstGeom", "noFill"])
            #expect(pic.probeChild("blipFill")?.probeChild("blip")?.attribute(forLocalName: "embed", uri: Probe.nsR)?.stringValue == "rId2")
        }
    }

    /// 群組裡的圖片：blocker 帶出所在群組，`topLevelElementId` 是最外層群組。
    @Test func `A blocked picture inside a group reports its enclosing group`() throws {
        var picture = Picture(id: 12, name: "deep")
        picture.effectXML = RawField.effects.fragment
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.group(GroupShape(id: 10, name: "outer", elements: [.picture(picture)]))]
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        #expect(blocker.element == .picture && blocker.elementId == 12)
        #expect(blocker.enclosingGroupIds == [10] && blocker.topLevelElementId == 10)
        #expect(blocker.description.contains("群組 id=10 內的圖片 id=12「deep」"), "\(blocker.description)")
    }

    // MARK: - 不合位置的片段、哨兵幾何

    /// 填滿模式的位置只能放 `<a:tile>`／`<a:stretch>`（DrawingML 命名空間）。
    @Test(arguments: [
        "<a:ln xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"/>",
        "<p:tile xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"/>",
        "<a:tile/><a:stretch/>",
    ])
    func `A fill mode fragment that does not fit its slot is refused`(fragment: String) throws {
        var pres = try Probe.basePresentation()
        var picture = try firstPicture(pres)
        picture.fillModeXML = fragment
        pres.slides[0].elements[0] = .picture(picture)
        let blocker = try #require(pres.writeBlockers.first)
        #expect(pres.writeBlockers.count == 1)
        guard case .malformedPassthroughXML(part: .blipFillMode, _) = blocker.reason else {
            Issue.record("expected malformedPassthroughXML for the fill mode, got \(blocker.reason)")
            return
        }
        #expect(blocker.description.contains("圖片 id=5「Probe」：blipFill 的填滿模式的原樣 XML"), "\(blocker.description)")
        let url = TemporaryPPTX.url("pic-bad-fillmode")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// 手動指定、依賴投影片根節點命名空間宣告的 `<a:tile>` 是合法的，照樣寫出。
    @Test func `A hand-written tile fill mode is written`() throws {
        var pres = try Probe.basePresentation()
        var picture = try firstPicture(pres)
        picture.fillModeXML = "<a:tile sx=\"50000\" sy=\"50000\" flip=\"none\" algn=\"tl\"/>"
        pres.slides[0].elements[0] = .picture(picture)
        #expect(pres.writeBlockers == [])
        try written(picture, from: pres) { pic in
            #expect(pic.probeChild("blipFill")?.probeChildNames == ["blip", "tile"])
            #expect(pic.probeChild("blipFill")?.probeChild("tile")?.probeAttribute("sx") == "50000")
        }
    }

    @Test(arguments: [ShapeGeometry.unknown, .custom])
    func `A sentinel preset geometry on a picture is refused`(geometry: ShapeGeometry) throws {
        var pres = try Probe.basePresentation()
        var picture = try firstPicture(pres)
        picture.geometry = geometry
        pres.slides[0].elements[0] = .picture(picture)
        #expect(pres.writeBlockers.map(\.reason) == [.invalidPresetGeometry(prst: geometry.rawValue)])
        #expect(pres.writeBlockers.first?.element == .picture)
        let url = TemporaryPPTX.url("pic-sentinel")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
    }
}
