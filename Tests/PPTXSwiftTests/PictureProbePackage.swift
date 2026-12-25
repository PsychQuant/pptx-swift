import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#14 的測試素材：一份只有一張投影片、投影片上只有指定
/// `p:pic` 的簡報。先用 `PptxWriter` 寫出一張帶圖片的投影片（writer 把圖片的
/// image relationship 配成 `rId2`，`ppt/media/` 與 `[Content_Types].xml` 都
/// 齊全），再把投影片裡 writer 寫的那個 `<p:pic>` 整段換成測試指定的 XML，
/// 這樣來源檔的 `p:pic` 內容完全由測試決定，不受 writer 目前會寫什麼限制。
enum PictureProbePackage {
    static let nsA = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let nsP = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let nsR = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static let mediaFileName = "probe.png"
    static let stretch = "<a:stretch><a:fillRect/></a:stretch>"
    static let rectGeometry = "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom>"

    /// 一個 `p:pic`。`blipFillTail` 是 `a:blip` 之後的內容（`srcRect`、填滿模式），
    /// `spPrInner` 是 `a:xfrm` 之後的內容，`afterSpPr` 是 `p:spPr` 之後的兄弟元素
    /// （`p:style`）。圖片一律 `r:embed="rId2"`。
    static func pictureXML(
        id: Int = 5, name: String = "Probe",
        blipFillTail: String = stretch,
        spPrAttributes: String = "",
        spPrInner: String = rectGeometry,
        afterSpPr: String = ""
    ) -> String {
        "<p:pic><p:nvPicPr><p:cNvPr id=\"\(id)\" name=\"\(name)\"/><p:cNvPicPr><a:picLocks noChangeAspect=\"1\"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>"
            + "<p:blipFill><a:blip r:embed=\"rId2\"/>\(blipFillTail)</p:blipFill>"
            + "<p:spPr\(spPrAttributes)><a:xfrm><a:off x=\"914400\" y=\"914400\"/><a:ext cx=\"1828800\" cy=\"1828800\"/></a:xfrm>"
            + spPrInner + "</p:spPr>" + afterSpPr + "</p:pic>"
    }

    /// 只含一張圖片（`Picture(id: 5, name: "Probe")`）的簡報，圖片是程式建出來的。
    static func basePresentation() throws -> Presentation {
        var pres = PptxWriter.createNew()
        pres.images = [MediaFile(id: mediaFileName, fileName: mediaFileName, data: try GeneratedImage.png(width: 8, height: 8))]
        pres.slides[0].elements = [.picture(Picture(
            id: 5, name: "Probe",
            position: Position(x: 914_400, y: 914_400), size: Size(width: 1_828_800, height: 1_828_800),
            mediaFileName: mediaFileName))]
        return pres
    }

    /// 建出來源檔，回傳暫存檔 URL（呼叫端負責刪除）。`shapeTreeXML` 取代 writer
    /// 寫的那個 `<p:pic>`，可以是一個 `p:pic`，也可以是包著它的 `p:grpSp` 等。
    static func build(shapeTreeXML: String, label: String = "pic-probe") throws -> URL {
        let url = TemporaryPPTX.url(label)
        try PptxWriter.write(try basePresentation(), to: url)

        let unpacked = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(unpacked) }
        let slidePath = unpacked.appendingPathComponent("ppt/slides/slide1.xml")
        var slide = try String(contentsOf: slidePath, encoding: .utf8)
        guard let start = slide.range(of: "<p:pic>"), let end = slide.range(of: "</p:pic>"),
              start.lowerBound < end.lowerBound else {
            throw PPTXError.parseError("fixture assumption: slide1.xml has exactly the writer's <p:pic>…</p:pic>")
        }
        slide.replaceSubrange(start.lowerBound..<end.upperBound, with: shapeTreeXML)
        try slide.write(to: slidePath, atomically: true, encoding: .utf8)

        try FileManager.default.removeItem(at: url)
        try ZipHelper.zip(unpacked, to: url)
        return url
    }

    /// 讀取來源檔（讀完即刪除暫存檔）。
    static func read(shapeTreeXML: String) throws -> Presentation {
        let url = try build(shapeTreeXML: shapeTreeXML)
        defer { try? FileManager.default.removeItem(at: url) }
        return try PptxReader.read(from: url)
    }

    /// 來源檔 → `PptxReader` → `PptxWriter`，把寫出的檔案交給 `body` 檢查。寫出的
    /// 套件先通過 `integrityViolations()`，再交出去。
    static func roundTrip<T>(shapeTreeXML: String, _ body: (PackageInspector) throws -> T) throws -> T {
        let pres = try read(shapeTreeXML: shapeTreeXML)
        return try TemporaryPPTX.written(pres, "pic-probe-rt") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let findings = try package.integrityViolations()
            guard findings.isEmpty else {
                throw PPTXError.writeError("written package is inconsistent: \(findings)")
            }
            return try body(package)
        }
    }

    /// 寫出的投影片 1 上名稱為 `name` 的 `p:pic`。
    static func writtenPicture(named name: String = "Probe", in package: PackageInspector) throws -> XMLElement? {
        let slide = try package.xml("ppt/slides/slide1.xml")
        return try slide.nodes(forXPath: "//*[local-name()='pic'][*[local-name()='nvPicPr']/*[local-name()='cNvPr'][@name='\(name)']]").first as? XMLElement
    }

    /// 寫出的投影片 1 的原始文字裡，第一個 `<p:pic>` 到 `</p:pic>`（含）的內容。
    static func writtenPictureText(in package: PackageInspector) throws -> String {
        let text = try String(contentsOf: package.root.appendingPathComponent("ppt/slides/slide1.xml"), encoding: .utf8)
        guard let start = text.range(of: "<p:pic>"), let end = text.range(of: "</p:pic>") else {
            throw PPTXError.parseError("no <p:pic> in the written slide")
        }
        return String(text[start.lowerBound..<end.upperBound])
    }
}

extension XMLElement {
    /// 測試用：直接子元素（只算元素節點）。
    var probeChildElements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }
    /// 測試用：直接子元素的 local name，依文件順序。
    var probeChildNames: [String] { probeChildElements.map { $0.localName ?? "" } }
    /// 測試用：第一個 local name 為 `name` 的直接子元素。
    func probeChild(_ name: String) -> XMLElement? { probeChildElements.first { $0.localName == name } }
    /// 測試用：沒有前綴的屬性值（走訪 `attributes`，不靠 XPath 的屬性節點）。
    func probeAttribute(_ name: String) -> String? { (attributes ?? []).first { $0.name == name }?.stringValue }
}
