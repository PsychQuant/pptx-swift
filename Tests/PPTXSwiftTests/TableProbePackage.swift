import Foundation
@testable import PPTXSwift

/// PsychQuant/pptx-swift#17 的探測表格：一個 3×3、帶合併儲存格的 `p:graphicFrame`
/// （id 40，名稱 `MergedTable`），附加在 `SpPrProbePackage` 的底稿（`cropped.pptx`
/// 去掉圖片）投影片 1 的 `p:spTree` 尾端。每一段會在往返中遺失的 XML 都是獨立的
/// 常數，測試直接拿「寫出後的 XML」跟這些常數比對，不經過 `PptxReader`——reader
/// 與 writer 同時出錯時不會互相掩護。
///
/// | 位置 | `a:tc` 屬性 | `a:tcPr` |
/// |---|---|---|
/// | (0,0) | `gridSpan="2"` | `headerCellProperties`：邊距、`anchor`、四邊框線、填色 |
/// | (0,1) | `hMerge="1"` | 空的 |
/// | (0,2) | `rowSpan="2"` | `anchor="b"` |
/// | (1,0) | 無 | `anchorCtr`、`vert` 與 `a:noFill` |
/// | (1,1) | `id="cell-e"` | 空的；另有 `a:extLst` |
/// | (1,2) | `vMerge="1"` | 空的 |
/// | (2,0) | `rowSpan="1" gridSpan="3"` | 沒有 `a:tcPr` |
/// | (2,1)、(2,2) | `hMerge="true"` | 空的 |
enum TableProbePackage {
    static let nsA = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let nsR = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let nsA16 = "http://schemas.microsoft.com/office/drawing/2014/main"
    static let frameName = "MergedTable"
    static let frameId = 40

    static let tableProperties =
        "<a:tblPr firstRow=\"1\" bandRow=\"1\"><a:tableStyleId>{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}</a:tableStyleId></a:tblPr>"

    static let headerCellProperties =
        "<a:tcPr marL=\"91440\" marR=\"45720\" marT=\"18288\" marB=\"9144\" anchor=\"ctr\">"
        + "<a:lnL w=\"12700\" cap=\"flat\" cmpd=\"sng\" algn=\"ctr\"><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill><a:prstDash val=\"dash\"/></a:lnL>"
        + "<a:lnR w=\"25400\"><a:solidFill><a:schemeClr val=\"accent2\"/></a:solidFill></a:lnR>"
        + "<a:lnT w=\"38100\"><a:noFill/></a:lnT>"
        + "<a:lnB w=\"50800\"><a:solidFill><a:srgbClr val=\"0000FF\"/></a:solidFill></a:lnB>"
        + "<a:solidFill><a:srgbClr val=\"FFFF00\"><a:alpha val=\"50000\"/></a:srgbClr></a:solidFill></a:tcPr>"

    static let bottomAnchoredCellProperties = "<a:tcPr anchor=\"b\"/>"

    static let verticalTextCellProperties = "<a:tcPr vert=\"vert270\" anchorCtr=\"1\"><a:noFill/></a:tcPr>"

    static let cellExtensionList =
        "<a:extLst><a:ext uri=\"{PPTX-SWIFT-17-CELL}\"><a16:cellProbe xmlns:a16=\"\(nsA16)\" val=\"7\"/></a:ext></a:extLst>"

    static func columnExtensionList(_ value: Int) -> String {
        "<a:extLst><a:ext uri=\"{9D8B030D-6E8A-4147-A177-3AD203B41FA5}\"><a16:colId xmlns:a16=\"\(nsA16)\" val=\"\(value)\"/></a:ext></a:extLst>"
    }

    static func rowExtensionList(_ value: Int) -> String {
        "<a:extLst><a:ext uri=\"{0D108BD9-81ED-4DB2-BD59-A6C34878D82A}\"><a16:rowId xmlns:a16=\"\(nsA16)\" val=\"\(value)\"/></a:ext></a:extLst>"
    }

    static func cellXML(_ text: String, attributes: String = "", properties: String? = "<a:tcPr/>", extensionList: String = "") -> String {
        let paragraph = text.isEmpty
            ? "<a:p><a:endParaRPr lang=\"en-US\"/></a:p>"
            : "<a:p><a:r><a:rPr lang=\"en-US\"/><a:t>\(text)</a:t></a:r></a:p>"
        return "<a:tc\(attributes)><a:txBody><a:bodyPr/><a:lstStyle/>\(paragraph)</a:txBody>\(properties ?? "")\(extensionList)</a:tc>"
    }

    /// `(0,0)` 的 `a:tcPr` 與 `a:tblPr` 可以換掉，給 relationship 防護的測試用。
    static func frameXML(
        tableProperties: String = tableProperties,
        headerCellProperties: String = headerCellProperties
    ) -> String {
        "<p:graphicFrame><p:nvGraphicFramePr><p:cNvPr id=\"\(frameId)\" name=\"\(frameName)\"/>"
            + "<p:cNvGraphicFramePr><a:graphicFrameLocks noGrp=\"1\"/></p:cNvGraphicFramePr><p:nvPr/></p:nvGraphicFramePr>"
            + "<p:xfrm><a:off x=\"457200\" y=\"3657600\"/><a:ext cx=\"5486400\" cy=\"1371600\"/></p:xfrm>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/table\"><a:tbl>"
            + tableProperties
            + "<a:tblGrid>"
            + "<a:gridCol w=\"1828800\">\(columnExtensionList(1001))</a:gridCol>"
            + "<a:gridCol w=\"1828801\">\(columnExtensionList(1002))</a:gridCol>"
            + "<a:gridCol w=\"1828799\"/>"
            + "</a:tblGrid>"
            + "<a:tr h=\"457200\">"
            + cellXML("A", attributes: " gridSpan=\"2\"", properties: headerCellProperties)
            + cellXML("", attributes: " hMerge=\"1\"")
            + cellXML("C", attributes: " rowSpan=\"2\"", properties: bottomAnchoredCellProperties)
            + rowExtensionList(2001)
            + "</a:tr>"
            + "<a:tr h=\"457201\">"
            + cellXML("D", properties: verticalTextCellProperties)
            + cellXML("E", attributes: " id=\"cell-e\"", extensionList: cellExtensionList)
            + cellXML("", attributes: " vMerge=\"1\"")
            + rowExtensionList(2002)
            + "</a:tr>"
            + "<a:tr h=\"457199\">"
            + cellXML("F", attributes: " rowSpan=\"1\" gridSpan=\"3\"", properties: nil)
            + cellXML("", attributes: " hMerge=\"true\"")
            + cellXML("", attributes: " hMerge=\"true\"")
            + "</a:tr>"
            + "</a:tbl></a:graphicData></a:graphic></p:graphicFrame>"
    }

    /// 讀取探測簡報（讀完即刪除暫存檔）。底稿的 rels 仍有 `rId2`／`rId3` 兩個 image
    /// relationship，所以片段裡的 `r:embed="rId2"` 在來源檔案裡是有效的引用。
    static func read(frameXML: String = frameXML()) throws -> Presentation {
        try SpPrProbePackage.read(withPictures: false, extraShapeTreeXML: frameXML)
    }

    // MARK: - 檢視寫出的 XML

    /// 一個元素的正規化文字：限定名稱、依名稱排序的屬性、子元素與非空白文字。
    /// 命名空間宣告不算屬性，所以原樣片段多帶的 `xmlns:*` 不影響比對。
    static func canonical(_ element: XMLElement) -> String {
        let attributes = (element.attributes ?? [])
            .map { "\($0.name ?? "")=\"\($0.stringValue ?? "")\"" }
            .sorted()
            .map { " " + $0 }
            .joined()
        let children = (element.children ?? []).compactMap { node -> String? in
            if let child = node as? XMLElement { return canonical(child) }
            let text = (node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }.joined()
        return "<\(element.name ?? "")\(attributes)>\(children)</\(element.name ?? "")>"
    }

    /// 一段來源片段（上面的常數）的正規化文字。
    static func canonical(fragment: String) throws -> String {
        let document = try XMLDocument(
            xmlString: "<probe xmlns:a=\"\(nsA)\" xmlns:r=\"\(nsR)\">\(fragment)</probe>", options: [])
        return try withExtendedLifetime(document) {
            guard let root = document.rootElement()?.children?.compactMap({ $0 as? XMLElement }).first else {
                throw PPTXError.parseError("探測片段沒有根元素")
            }
            return canonical(root)
        }
    }

    static func elementChildren(_ element: XMLElement, named localName: String) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == localName }
    }

    /// 寫出的投影片 1 上，名稱為 `name` 的 graphicFrame 裡的 `a:tbl`。
    static func writtenTable(named name: String = frameName, in slide: XMLDocument) throws -> XMLElement? {
        try slide.nodes(
            forXPath: "//*[local-name()='cNvPr'][@name='\(name)']/../..//*[local-name()='tbl']").first as? XMLElement
    }

    /// `a:tbl` 的儲存格，`[列][欄]`。
    static func cells(of table: XMLElement) -> [[XMLElement]] {
        elementChildren(table, named: "tr").map { elementChildren($0, named: "tc") }
    }

    /// 元素的屬性（限定名稱 → 值）。
    static func attributes(of element: XMLElement) -> [String: String] {
        Dictionary((element.attributes ?? []).map { ($0.name ?? "", $0.stringValue ?? "") },
                   uniquingKeysWith: { first, _ in first })
    }
}

extension Slide {
    /// 測試用：頂層元素中名稱為 `name` 的表格 graphicFrame 的索引與值。
    func tableFrameIndex(named name: String) -> (Int, GraphicFrame)? {
        for (i, element) in elements.enumerated() {
            if case .graphicFrame(let frame) = element, frame.name == name { return (i, frame) }
        }
        return nil
    }
}
