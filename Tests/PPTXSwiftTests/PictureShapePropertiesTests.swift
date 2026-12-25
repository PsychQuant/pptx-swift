import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#14：`Picture` 從未替自己的 `p:spPr` 建模：讀取端只取
/// `a:xfrm` 與 `p:blipFill` 的 blip／`srcRect`，寫出端 `serializePicture` 無條件
/// 寫 `<a:prstGeom prst="rect">` 與 `<a:stretch><a:fillRect/></a:stretch>`。所以
/// 圖片的裁切形狀（非 `rect` 的 `prstGeom`、`custGeom`）、外框 `<a:ln>`、效果
/// （`a:effectLst`／`a:scene3d`／`a:sp3d`）、`<a:tile>` 填滿模式與 `p:style` 在
/// 讀取 → 寫出後全部消失，沒有任何錯誤訊息。
///
/// 這個檔案的測試只看「來源檔 → `PptxReader` → `PptxWriter` → 寫出的 XML」，
/// 不碰 `Picture` 的欄位，所以修正前後都能編譯：修正前每一個往返測試都失敗
/// （寫出的 `p:pic` 少了那一段），修正後通過。模型欄位與拒絕存檔的測試在
/// `PictureShapePropertiesModelTests`。
struct PictureShapePropertiesTests {
    typealias Probe = PictureProbePackage

    static let custGeom =
        "<a:custGeom><a:avLst/><a:gdLst/><a:ahLst/><a:cxnLst/><a:rect l=\"0\" t=\"0\" r=\"r\" b=\"b\"/>"
        + "<a:pathLst><a:path w=\"100\" h=\"100\"><a:moveTo><a:pt x=\"50\" y=\"0\"/></a:moveTo>"
        + "<a:lnTo><a:pt x=\"100\" y=\"100\"/></a:lnTo><a:lnTo><a:pt x=\"0\" y=\"100\"/></a:lnTo><a:close/></a:path></a:pathLst></a:custGeom>"
    static let line =
        "<a:ln w=\"38100\" cap=\"rnd\"><a:solidFill><a:schemeClr val=\"accent2\"><a:lumMod val=\"75000\"/></a:schemeClr></a:solidFill>"
        + "<a:prstDash val=\"dash\"/><a:round/></a:ln>"
    static let effectList =
        "<a:effectLst><a:outerShdw blurRad=\"50800\" dist=\"38100\" dir=\"2700000\" algn=\"tl\" rotWithShape=\"0\">"
        + "<a:prstClr val=\"black\"><a:alpha val=\"40000\"/></a:prstClr></a:outerShdw></a:effectLst>"
    static let scene3d = "<a:scene3d><a:camera prst=\"perspectiveRelaxed\"/><a:lightRig rig=\"threePt\" dir=\"t\"/></a:scene3d>"
    static let sp3d = "<a:sp3d prstMaterial=\"matte\"><a:bevelT w=\"63500\" h=\"25400\"/></a:sp3d>"
    static let extLst =
        "<a:extLst><a:ext uri=\"{53640926-AAD7-44D8-BBD7-CCE9431645EC}\">"
        + "<a14:shadowObscured xmlns:a14=\"http://schemas.microsoft.com/office/drawing/2010/main\"/></a:ext></a:extLst>"
    static let style =
        "<p:style><a:lnRef idx=\"2\"><a:schemeClr val=\"accent1\"/></a:lnRef><a:fillRef idx=\"0\"><a:schemeClr val=\"accent1\"/></a:fillRef>"
        + "<a:effectRef idx=\"2\"><a:schemeClr val=\"accent1\"/></a:effectRef><a:fontRef idx=\"minor\"><a:schemeClr val=\"tx1\"/></a:fontRef></p:style>"
    static let tile = "<a:tile tx=\"12700\" ty=\"-25400\" sx=\"50000\" sy=\"25000\" flip=\"xy\" algn=\"ctr\"/>"

    private func writtenSpPr(spPrInner: String, spPrAttributes: String = "",
                             _ check: (XMLElement) throws -> Void) throws {
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(spPrAttributes: spPrAttributes, spPrInner: spPrInner)) { package in
            let pic = try #require(try Probe.writtenPicture(in: package))
            try check(try #require(pic.probeChild("spPr")))
        }
    }

    // MARK: - 裁切形狀（EG_Geometry）

    /// 圓形頭像：`prst="ellipse"`。修正前寫回 `prst="rect"`。
    @Test func `A picture cropped to an ellipse keeps its preset geometry`() throws {
        try writtenSpPr(spPrInner: "<a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom>") { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom"])
            #expect(spPr.probeChild("prstGeom")?.probeAttribute("prst") == "ellipse")
        }
    }

    /// 圓角矩形連同調整值（圓角半徑）。
    @Test func `A rounded picture keeps its preset geometry and adjustment values`() throws {
        let geometry = "<a:prstGeom prst=\"roundRect\"><a:avLst><a:gd name=\"adj\" fmla=\"val 33333\"/></a:avLst></a:prstGeom>"
        try writtenSpPr(spPrInner: geometry) { spPr in
            let prstGeom = try #require(spPr.probeChild("prstGeom"))
            #expect(prstGeom.probeAttribute("prst") == "roundRect")
            let guides = prstGeom.probeChild("avLst")?.probeChildElements ?? []
            #expect(guides.map { $0.probeAttribute("name") } == ["adj"])
            #expect(guides.map { $0.probeAttribute("fmla") } == ["val 33333"])
        }
    }

    /// `ShapeGeometry` 沒列的 `prst`（`ST_ShapeType` 有近 190 種）也要原字串寫回。
    @Test func `A picture keeps a preset geometry that ShapeGeometry does not list`() throws {
        try writtenSpPr(spPrInner: "<a:prstGeom prst=\"snip2DiagRect\"><a:avLst/></a:prstGeom>") { spPr in
            #expect(spPr.probeChild("prstGeom")?.probeAttribute("prst") == "snip2DiagRect")
        }
    }

    /// 自訂路徑裁切（`custGeom`）。修正前整段消失、變回方形。
    @Test func `A picture cropped to a custom path keeps its custGeom`() throws {
        try writtenSpPr(spPrInner: Self.custGeom) { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "custGeom"], "custGeom and prstGeom are a schema choice — never both")
            let custGeom = try #require(spPr.probeChild("custGeom"))
            #expect(custGeom.uri == Probe.nsA)
            let path = try #require(custGeom.probeChild("pathLst")?.probeChild("path"))
            #expect(path.probeAttribute("w") == "100")
            #expect(path.probeChildNames == ["moveTo", "lnTo", "lnTo", "close"])
        }
    }

    // MARK: - 外框與填色

    /// 外框：線寬、`cap`、帶色彩變換的主題色、虛線、接合樣式都要原樣保留。
    @Test func `A picture keeps its outline`() throws {
        try writtenSpPr(spPrInner: Probe.rectGeometry + Self.line) { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "ln"])
            let ln = try #require(spPr.probeChild("ln"))
            #expect(ln.probeAttribute("w") == "38100")
            #expect(ln.probeAttribute("cap") == "rnd")
            #expect(ln.probeChildNames == ["solidFill", "prstDash", "round"])
            let color = try #require(ln.probeChild("solidFill")?.probeChild("schemeClr"))
            #expect(color.probeAttribute("val") == "accent2")
            #expect(color.probeChild("lumMod")?.probeAttribute("val") == "75000")
            #expect(ln.probeChild("prstDash")?.probeAttribute("val") == "dash")
        }
    }

    /// 明確的「無外框」（`<a:ln><a:noFill/></a:ln>`）會覆寫 `p:style` 的 `lnRef`，
    /// 少了它，主題外框就會冒出來。
    @Test func `A picture keeps an explicit no-outline line`() throws {
        try writtenSpPr(spPrInner: Probe.rectGeometry + "<a:ln><a:noFill/></a:ln>") { spPr in
            #expect(spPr.probeChild("ln")?.probeChildNames == ["noFill"])
        }
    }

    /// `spPr` 的填色（透明圖片底下的底色）與 `bwMode`。
    @Test(arguments: [
        ("<a:solidFill><a:srgbClr val=\"FFCC00\"/></a:solidFill>", "solidFill"),
        ("<a:noFill/>", "noFill"),
        ("<a:gradFill><a:gsLst><a:gs pos=\"0\"><a:srgbClr val=\"FF0000\"/></a:gs><a:gs pos=\"100000\"><a:srgbClr val=\"0000FF\"/></a:gs></a:gsLst><a:lin ang=\"0\" scaled=\"0\"/></a:gradFill>", "gradFill"),
    ])
    func `A picture keeps its spPr fill and bwMode`(fill: String, localName: String) throws {
        try writtenSpPr(spPrInner: Probe.rectGeometry + fill, spPrAttributes: " bwMode=\"auto\"") { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", localName])
            #expect(spPr.probeAttribute("bwMode") == "auto")
        }
    }

    // MARK: - 效果

    @Test func `A picture keeps its effect list`() throws {
        try writtenSpPr(spPrInner: Probe.rectGeometry + Self.effectList) { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "effectLst"])
            let shadow = try #require(spPr.probeChild("effectLst")?.probeChild("outerShdw"))
            #expect(shadow.probeAttribute("blurRad") == "50800")
            #expect(shadow.probeAttribute("dir") == "2700000")
            #expect(shadow.probeChild("prstClr")?.probeChild("alpha")?.probeAttribute("val") == "40000")
        }
    }

    @Test func `A picture keeps its scene3d and sp3d`() throws {
        try writtenSpPr(spPrInner: Probe.rectGeometry + Self.scene3d + Self.sp3d) { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "scene3d", "sp3d"])
            #expect(spPr.probeChild("scene3d")?.probeChild("camera")?.probeAttribute("prst") == "perspectiveRelaxed")
            #expect(spPr.probeChild("sp3d")?.probeAttribute("prstMaterial") == "matte")
            #expect(spPr.probeChild("sp3d")?.probeChild("bevelT")?.probeAttribute("w") == "63500")
        }
    }

    /// 全部一起：寫回的順序必須是 `CT_ShapeProperties` 的 sequence
    /// （xfrm、幾何、填色、ln、效果、scene3d、sp3d、extLst）。
    @Test func `Every spPr child of a picture is written back in schema order`() throws {
        let inner = "<a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom><a:noFill/>"
            + Self.line + Self.effectList + Self.scene3d + Self.sp3d + Self.extLst
        try writtenSpPr(spPrInner: inner) { spPr in
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "noFill", "ln", "effectLst", "scene3d", "sp3d", "extLst"])
            let ext = try #require(spPr.probeChild("extLst")?.probeChild("ext"))
            #expect(ext.probeChildElements.first?.uri == "http://schemas.microsoft.com/office/drawing/2010/main",
                    "a prefix declared only inside the fragment must still resolve")
        }
    }

    // MARK: - p:style

    /// `CT_Picture` 的 sequence：nvPicPr、blipFill、spPr、style。
    @Test func `A picture keeps its p colon style after spPr`() throws {
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(afterSpPr: Self.style)) { package in
            let pic = try #require(try Probe.writtenPicture(in: package))
            #expect(pic.probeChildNames == ["nvPicPr", "blipFill", "spPr", "style"])
            let style = try #require(pic.probeChild("style"))
            #expect(style.uri == Probe.nsP)
            #expect(style.probeChildNames == ["lnRef", "fillRef", "effectRef", "fontRef"])
            #expect(style.probeChild("lnRef")?.probeAttribute("idx") == "2")
            #expect(style.probeChild("lnRef")?.probeChild("schemeClr")?.uri == Probe.nsA)
            #expect(style.probeChild("effectRef")?.probeAttribute("idx") == "2")
        }
    }

    // MARK: - p:blipFill 的填滿模式

    /// `<a:tile>`。修正前寫回 `<a:stretch><a:fillRect/></a:stretch>`。
    @Test func `A tiled picture keeps its tile fill mode`() throws {
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(blipFillTail: Self.tile)) { package in
            let blipFill = try #require(try Probe.writtenPicture(in: package)?.probeChild("blipFill"))
            #expect(blipFill.probeChildNames == ["blip", "tile"], "tile and stretch are a schema choice — never both")
            let tile = try #require(blipFill.probeChild("tile"))
            #expect(tile.probeAttribute("tx") == "12700")
            #expect(tile.probeAttribute("ty") == "-25400")
            #expect(tile.probeAttribute("sx") == "50000")
            #expect(tile.probeAttribute("sy") == "25000")
            #expect(tile.probeAttribute("flip") == "xy")
            #expect(tile.probeAttribute("algn") == "ctr")
        }
    }

    /// 裁切（`srcRect`）之後才是填滿模式：`CT_BlipFillProperties` 的 sequence。
    @Test func `A tiled and cropped picture writes srcRect before tile`() throws {
        let tail = "<a:srcRect l=\"10000\" r=\"20000\"/>" + Self.tile
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(blipFillTail: tail)) { package in
            let blipFill = try #require(try Probe.writtenPicture(in: package)?.probeChild("blipFill"))
            #expect(blipFill.probeChildNames == ["blip", "srcRect", "tile"])
            #expect(blipFill.probeChild("srcRect")?.probeAttribute("l") == "10000")
        }
    }

    /// 內縮的 stretch（`fillRect` 帶邊界）不是預設的填滿整個框，也要保留。
    @Test func `A stretch fill mode with an inset fillRect is kept`() throws {
        let tail = "<a:stretch><a:fillRect l=\"10000\" t=\"5000\" r=\"10000\" b=\"5000\"/></a:stretch>"
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(blipFillTail: tail)) { package in
            let blipFill = try #require(try Probe.writtenPicture(in: package)?.probeChild("blipFill"))
            #expect(blipFill.probeChildNames == ["blip", "stretch"])
            let fillRect = try #require(blipFill.probeChild("stretch")?.probeChild("fillRect"))
            #expect(fillRect.probeAttribute("l") == "10000")
            #expect(fillRect.probeAttribute("b") == "5000")
        }
    }

    // MARK: - 群組內的圖片、第二代往返、真實檔案

    /// 群組裡的圖片走同一個 `parsePicture`／`serializePicture`。
    @Test func `A picture inside a group keeps its geometry outline effects tile and style`() throws {
        let pic = Probe.pictureXML(
            blipFillTail: Self.tile,
            spPrInner: "<a:prstGeom prst=\"ellipse\"><a:avLst/></a:prstGeom>" + Self.line + Self.effectList,
            afterSpPr: Self.style)
        let group = "<p:grpSp><p:nvGrpSpPr><p:cNvPr id=\"9\" name=\"Group\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
            + "<p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"3657600\" cy=\"3657600\"/>"
            + "<a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"3657600\" cy=\"3657600\"/></a:xfrm></p:grpSpPr>" + pic + "</p:grpSp>"
        try Probe.roundTrip(shapeTreeXML: group) { package in
            let written = try #require(try Probe.writtenPicture(in: package))
            #expect((written.parent as? XMLElement)?.localName == "grpSp")
            #expect(written.probeChildNames == ["nvPicPr", "blipFill", "spPr", "style"])
            #expect(written.probeChild("blipFill")?.probeChildNames == ["blip", "tile"])
            #expect(written.probeChild("spPr")?.probeChildNames == ["xfrm", "prstGeom", "ln", "effectLst"])
            #expect(written.probeChild("spPr")?.probeChild("prstGeom")?.probeAttribute("prst") == "ellipse")
        }
    }

    /// 寫出的檔案再讀再寫一次（第二代）仍然保留：原樣片段接進第二份輸出後
    /// 還是合法、可解析的 XML。
    @Test func `Everything survives a second generation round trip`() throws {
        let source = Probe.pictureXML(
            blipFillTail: Self.tile, spPrAttributes: " bwMode=\"auto\"",
            spPrInner: Self.custGeom + "<a:noFill/>" + Self.line + Self.effectList + Self.scene3d + Self.sp3d + Self.extLst,
            afterSpPr: Self.style)
        let first = try Probe.read(shapeTreeXML: source)
        try TemporaryPPTX.written(first, "pic-gen1") { url in
            let second = try PptxReader.read(from: url)
            try TemporaryPPTX.written(second, "pic-gen2") { url2 in
                let package = try PackageInspector(url2)
                defer { package.cleanup() }
                #expect(try package.integrityViolations() == [])
                let pic = try #require(try Probe.writtenPicture(in: package))
                #expect(pic.probeChildNames == ["nvPicPr", "blipFill", "spPr", "style"])
                #expect(pic.probeChild("blipFill")?.probeChildNames == ["blip", "tile"])
                let spPr = try #require(pic.probeChild("spPr"))
                #expect(spPr.probeAttribute("bwMode") == "auto")
                #expect(spPr.probeChildNames == ["xfrm", "custGeom", "noFill", "ln", "effectLst", "scene3d", "sp3d", "extLst"])
            }
        }
    }

    /// 真實檔案：`perf.pptx` 第 10 張投影片的「Picture 6」是
    /// `<p:spPr bwMode="auto">…<a:noFill/><a:ln w="9525"><a:noFill/><a:miter lim="800000"/>
    /// <a:headEnd/><a:tailEnd/></a:ln></p:spPr>`。把那張圖片連同媒體搬進一份新簡報
    /// 再寫出（不直接存整份 `perf.pptx`，它有別的元素會讓存檔被拒絕）。
    @Test func `A real picture from perf pptx keeps its bwMode fill and outline`() throws {
        let source = try #require(RealFileTests.fixturePath("perf.pptx"))
        let perf = try PptxReader.read(from: source)
        let found = perf.slides.lazy.flatMap(\.elements).compactMap { element -> Picture? in
            if case .picture(let picture) = element, picture.name == "Picture 6", picture.id == 33796 { return picture }
            return nil
        }.first
        let picture = try #require(found, "fixture assumption: perf.pptx has the picture id=33796 \"Picture 6\"")

        var pres = PptxWriter.createNew()
        pres.images = perf.images
        pres.slides[0].elements = [.picture(picture)]
        try TemporaryPPTX.written(pres, "pic-perf") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            let spPr = try #require(try Probe.writtenPicture(named: "Picture 6", in: package)?.probeChild("spPr"))
            #expect(spPr.probeAttribute("bwMode") == "auto")
            #expect(spPr.probeChildNames == ["xfrm", "prstGeom", "noFill", "ln"])
            let ln = try #require(spPr.probeChild("ln"))
            #expect(ln.probeAttribute("w") == "9525")
            #expect(ln.probeChildNames == ["noFill", "miter", "headEnd", "tailEnd"])
            #expect(ln.probeChild("miter")?.probeAttribute("lim") == "800000")
        }
    }

    // MARK: - 不能變的既有行為

    /// 程式建出來的圖片（沒有來源 XML）寫出的 `p:pic` 必須與修正前逐字相同：
    /// `rect` 幾何、stretch 填滿，沒有多出來的標籤或空行。
    @Test func `A picture built in code is written byte for byte as before`() throws {
        try TemporaryPPTX.written(try Probe.basePresentation(), "pic-default") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let expected = """
            <p:pic>
                    <p:nvPicPr>
                      <p:cNvPr id="5" name="Probe"/>
                      <p:cNvPicPr/>
                      <p:nvPr/>
                    </p:nvPicPr>
                    <p:blipFill>
                      <a:blip r:embed="rId2"/>
                      <a:stretch><a:fillRect/></a:stretch>
                    </p:blipFill>
                    <p:spPr>
                      <a:xfrm>
                        <a:off x="914400" y="914400"/>
                        <a:ext cx="1828800" cy="1828800"/>
                      </a:xfrm>
                      <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
                    </p:spPr>
                  </p:pic>
            """
            #expect(try Probe.writtenPictureText(in: package) == expected)
        }
    }

    /// 來源是最普通的圖片（`rect`、預設 stretch）時，讀取 → 寫出的 `p:pic` 也與
    /// 修正前逐字相同：新欄位在沒有東西可保留時不留下任何痕跡。`cropped.pptx`
    /// 的 `<a:stretch/>`（沒有 `fillRect`）與 `<a:stretch><a:fillRect/></a:stretch>`
    /// 等價，同樣寫成後者。
    @Test(arguments: [PictureProbePackage.stretch, "<a:stretch/>"])
    func `A plain picture read from a file is written byte for byte as before`(fillMode: String) throws {
        try Probe.roundTrip(shapeTreeXML: Probe.pictureXML(blipFillTail: fillMode)) { package in
            let text = try Probe.writtenPictureText(in: package)
            #expect(text.contains("<a:blip r:embed=\"rId2\"/>\n          <a:stretch><a:fillRect/></a:stretch>\n        </p:blipFill>"), "\(text)")
            #expect(text.hasSuffix("</a:xfrm>\n          <a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>\n        </p:spPr>\n      </p:pic>"), "\(text)")
        }
    }
}
