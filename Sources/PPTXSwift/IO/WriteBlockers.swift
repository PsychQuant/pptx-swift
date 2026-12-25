import Foundation

/// `PptxWriter.write` 會拒絕存檔的一個原因。除了 `unsupportedMedia`（見該 case
/// 的例外說明），都依**呼叫當下**的模型狀態判斷，不是依「讀進來的檔案」：呼叫端
/// 把造成問題的內容換掉（例如用 typed 填色取代圖片填色、刪掉圖表）之後，同一份
/// 簡報就能存檔。
///
/// `Reason` 只有下列五類，封閉列舉——新增拒絕理由時要在這裡加 case，不要讓
/// writer 在別處另外丟出使用者事先查不到的錯誤。
///
/// 兩個 `WriteBlocker` 相等，指的是同一個位置、同一個原因；`detail`（補充說明的
/// 文字）不參與比較。
public struct WriteBlocker: Equatable, CustomStringConvertible {
    public enum Reason: Equatable {
        /// 投影片含音訊、影片或換場音效：播放觸發、時間軸（`p:timing`）與換場
        /// 音效都沒有建模，寫出會遺失播放能力（PsychQuant/pptx-swift#5）。
        ///
        /// **例外：不依目前狀態判斷。** 依據是 `PptxReader` 讀檔時設定的旗標
        /// `Slide.containsUnsupportedMedia`；刪掉投影片上的媒體元素**不會**清除它，
        /// 只有呼叫端自己把旗標設成 `false`（表示接受遺失播放能力）才會解除。
        case unsupportedMedia
        /// 原樣保存的 XML 裡有 relationships 命名空間的屬性（`r:embed`／`r:link`／
        /// `r:id`……），而它引用的 relationship **帶不走**。
        ///
        /// 原樣片段一個字都不改，所以它引用的 Id 必須原封不動地出現在寫出的 rels
        /// 裡。`PptxReader` 把投影片的片段引用的 relationship 連同目標 part 記在
        /// `Slide.preservedRelationships`／`Presentation.preservedParts`，writer 照
        /// 原本的 Id 寫回，自己配的 Id 避開它們（PsychQuant/pptx-swift#16）——這樣的
        /// 引用不是 blocker。只有下列情況才是：
        ///
        /// - 投影片的 `preservedRelationships` 沒有那個 Id 的項目（手動放進去的
        ///   片段；從別張投影片搬來、沒有把項目一起帶過來的元素；來源檔裡指向
        ///   另一張投影片、版面配置等 pptx-swift 會重新產生的 part，或根本找不到
        ///   目標的 relationship，`PptxReader` 不記錄這些），或同一個 Id 有兩筆；
        /// - 項目指到的 media 不在 `Presentation.images`、指到的 part 不在
        ///   `Presentation.preservedParts`（沿著 part 自己的 relationship 一路查
        ///   下去）；
        /// - 保留的 part 名稱不能安全寫出，或與 pptx-swift 自己寫的 part 相同；
        /// - 片段裡有帶 `spid` 屬性的元素（舊式 OLE／控制項：它指的是 VML 繪圖
        ///   part 裡 `id` 相同的圖形，投影片與那個 part 之間的 relationship 沒有
        ///   任何屬性寫出 Id），而這張投影片保留的 vmlDrawing relationship 裡
        ///   沒有一個指到含有那個圖形的 part，或那個 relationship 帶不走。
        ///
        /// `attributes` 是帶不走的那些引用的屬性名稱；是哪一個 Id、為什麼帶不走，
        /// 在 `WriteBlocker.detail`。
        case relationshipReference(part: PassthroughPart, attributes: [String])
        /// 原樣 XML 寫出後會是不合法的投影片：無法解析、不是恰好一個根元素、根元素
        /// 外有文字，或根元素不能放在這個位置（例如 `ShapeFill.raw` 的根不是
        /// `EG_FillProperties` 的選項）。只可能出自呼叫端手動指定的字串——
        /// `PptxReader` 產生的片段都合格。`detail` 是具體問題。
        case malformedPassthroughXML(part: PassthroughPart, detail: String)
        /// 預設幾何的 `prst` 是 `ShapeGeometry` 的哨兵值（`unknown`／`custom`）或
        /// 空字串，不是 `ST_ShapeType` 的值，寫出後 PowerPoint 會要求修復。
        case invalidPresetGeometry(prst: String)
        /// typed 的 `GraphicFrame` 沒有表格（`table == nil`）。writer 只會寫表格類
        /// 的 graphicFrame，這種值寫出時會整個消失（#12 審查 R2 L-3；
        /// `PptxReader` 不會產生它，非表格的 graphicFrame 讀成 `.raw`，見 #15）。
        case graphicFrameWithoutTable
    }

    /// 被擋下的元素是什麼。
    public enum Element: Equatable {
        case shape
        case connector
        case group
        /// 圖片（`p:pic`）：`spPr`／`p:style`／填滿模式的原樣片段，或哨兵幾何
        /// （PsychQuant/pptx-swift#14）。
        case picture
        /// typed 的 `GraphicFrame`（見 `Reason.graphicFrameWithoutTable`）。
        case graphicFrame
        /// 讀成 `.raw` 的內嵌物件（非表格的 graphicFrame，或包著它的
        /// `mc:AlternateContent`）。
        case embeddedObject(EmbeddedObjectKind)
        /// 其他讀成 `.raw` 的未建模元素；`localName` 是它的 XML local name。
        case unmodeled(localName: String)

        /// 給人看的名稱。
        public var displayName: String {
            switch self {
            case .shape: return "形狀"
            case .connector: return "連接線"
            case .group: return "群組"
            case .picture: return "圖片"
            case .graphicFrame: return "graphicFrame"
            case .embeddedObject(let kind): return kind.displayName
            case .unmodeled(let localName): return "未建模元素 <\(localName)>"
            }
        }
    }

    /// 原樣片段在元素上的位置。
    public enum PassthroughPart: Equatable {
        /// 自訂幾何（`<a:custGeom>`）。
        case geometry
        /// 填色（`EG_FillProperties`）。
        case fill
        /// 外框（`<a:ln>`）的原始 XML。
        case outline
        /// 效果（`<a:effectLst>`／`<a:effectDag>`）。
        case effects
        case scene3d
        case shape3d
        case extensionList
        /// `p:style`。
        case style
        /// 圖片 `p:blipFill` 的填滿模式（`<a:tile>`／`<a:stretch>`，
        /// `Picture.fillModeXML`，PsychQuant/pptx-swift#14）。
        case blipFillMode
        /// 整個未建模元素本身（`.raw`）。
        case wholeElement
        /// 表格的 `<a:tblPr>`（`DrawingTable.tblPrXML`，PsychQuant/pptx-swift#17）。
        case tableProperties
        /// 表格儲存格的 `<a:tcPr>`（`TableCell.tcPrXML`，#17）。`row`／`column` 是
        /// 儲存格在 `DrawingTable.rows`／`TableRow.cells` 裡的索引（0 起算）。
        case tableCellProperties(row: Int, column: Int)
        /// 表格裡的 `<a:extLst>`（#17），索引 0 起算：只有 `column` 是那一欄
        /// `a:gridCol` 的（`TableColumn.extLstXML`），只有 `row` 是那一列 `a:tr` 的
        /// （`TableRow.extLstXML`），兩者都有是那個儲存格 `a:tc` 的
        /// （`TableCell.extLstXML`）。
        case tableExtensionList(row: Int?, column: Int?)

        /// 這個位置的根元素必須屬於的命名空間（Transitional 與 Strict）；`nil` 表示
        /// 不限（#12 審查 R3 L-3'：只比對 local name 的話，`<p:noFill/>` 這種名字對、
        /// 命名空間錯的片段會放行）。
        var allowedRootNamespaces: Set<String>? {
            switch self {
            case .style:
                return ["http://schemas.openxmlformats.org/presentationml/2006/main",
                        "http://purl.oclc.org/ooxml/presentationml/main"]
            case .wholeElement:
                return nil
            case .geometry, .fill, .outline, .effects, .scene3d, .shape3d, .extensionList, .blipFillMode:
                return ["http://schemas.openxmlformats.org/drawingml/2006/main",
                        "http://purl.oclc.org/ooxml/drawingml/main"]
            case .tableProperties, .tableCellProperties, .tableExtensionList:
                // 表格的片段同樣是 DrawingML（#17）。
                return PassthroughPart.geometry.allowedRootNamespaces
            }
        }

        /// 這個位置可以放的根元素 local name；`nil` 表示任何單一元素都可以。
        var allowedRootNames: Set<String>? {
            switch self {
            case .geometry: return ["custGeom"]
            case .fill: return PptxReader.fillLocalNames
            case .outline: return ["ln"]
            case .effects: return ["effectLst", "effectDag"]
            case .scene3d: return ["scene3d"]
            case .shape3d: return ["sp3d"]
            case .extensionList: return ["extLst"]
            case .style: return ["style"]
            case .blipFillMode: return ["tile", "stretch"]
            case .wholeElement: return nil
            case .tableProperties: return ["tblPr"]
            case .tableCellProperties: return ["tcPr"]
            case .tableExtensionList: return ["extLst"]
            }
        }

        func label(in element: Element?) -> String {
            let container = element == .group ? "grpSpPr" : "spPr"
            switch self {
            case .geometry: return "\(container) 的自訂幾何"
            case .fill: return "\(container) 的填色"
            case .outline: return "\(container) 的外框"
            case .effects: return "\(container) 的效果"
            case .scene3d: return "\(container) 的 scene3d"
            case .shape3d: return "\(container) 的 sp3d"
            case .extensionList: return "\(container) 的 extLst"
            case .style: return "p:style"
            case .blipFillMode: return "blipFill 的填滿模式"
            case .wholeElement: return "原樣 XML"
            case .tableProperties: return "表格的 tblPr"
            case .tableCellProperties(let row, let column):
                return "第 \(row + 1) 列第 \(column + 1) 欄儲存格的 tcPr"
            case .tableExtensionList(let row?, let column?):
                return "第 \(row + 1) 列第 \(column + 1) 欄儲存格的 extLst"
            case .tableExtensionList(let row?, nil):
                return "第 \(row + 1) 列（a:tr）的 extLst"
            case .tableExtensionList(nil, let column?):
                return "第 \(column + 1) 欄（a:gridCol）的 extLst"
            case .tableExtensionList(nil, nil):
                return "表格的 extLst"
            }
        }
    }

    /// 投影片索引（0 起算）。
    public let slideIndex: Int
    /// 被擋下的元素；投影片層級的原因（`unsupportedMedia`）為 `nil`。
    public let element: Element?
    public let elementId: Int?
    public let elementName: String?
    /// 元素所在的群組 id，由外而內（頂層元素為空陣列）。呼叫端若只能操作頂層
    /// 元素（例如 che-pptx-mcp 的 `set_shape_fill`／`delete_shape`），要改的是
    /// `topLevelElementId`（#12 審查 R2 M-1）。
    public let enclosingGroupIds: [Int]
    public let reason: Reason
    /// 原因的補充說明，目前只有 `relationshipReference` 會給：帶不走的是哪一個
    /// Id、為什麼（PsychQuant/pptx-swift#16）。`reasonDescription` 與 `description`
    /// 會把它寫進訊息；`nil` 時用通用的說法。不參與 `==`。
    public let detail: String?

    public init(
        slideIndex: Int,
        element: Element?,
        elementId: Int?,
        elementName: String?,
        enclosingGroupIds: [Int] = [],
        reason: Reason,
        detail: String? = nil
    ) {
        self.slideIndex = slideIndex
        self.element = element
        self.elementId = elementId
        self.elementName = elementName
        self.enclosingGroupIds = enclosingGroupIds
        self.reason = reason
        self.detail = detail
    }

    public static func == (lhs: WriteBlocker, rhs: WriteBlocker) -> Bool {
        lhs.slideIndex == rhs.slideIndex && lhs.element == rhs.element && lhs.elementId == rhs.elementId
            && lhs.elementName == rhs.elementName && lhs.enclosingGroupIds == rhs.enclosingGroupIds
            && lhs.reason == rhs.reason
    }

    /// 投影片頂層（`p:spTree` 的直接子元素）中包含這個元素的那一個的 id：元素在
    /// 群組內時是最外層群組的 id，否則是元素自己的 id。
    public var topLevelElementId: Int? { enclosingGroupIds.first ?? elementId }

    /// 元素的中文名稱（`形狀`、`圖表`、`未建模元素 <mc:AlternateContent>`……）；
    /// 投影片層級的原因為 `nil`。
    public var elementKind: String? { element?.displayName }

    /// 「群組 id=90 內的形狀 id=20「名稱」」這樣的描述；投影片層級的原因為空字串。
    public var elementDescription: String {
        guard let element else { return "" }
        var text = enclosingGroupIds.isEmpty
            ? ""
            : enclosingGroupIds.map { "群組 id=\($0)" }.joined(separator: " > ") + " 內的"
        text = cjkJoined(text, element.displayName)
        if let elementId { text += " id=\(elementId)" }
        if let elementName, !elementName.isEmpty { text += "「\(elementName)」" }
        return text
    }

    /// 為什麼被擋下（不含投影片與元素的描述）。
    public var reasonDescription: String {
        switch reason {
        case .unsupportedMedia:
            return "含音訊、影片或換場音效：pptx-swift 尚未建模播放觸發、時間軸（p:timing）與換場音效，寫出會遺失播放能力"
        case .relationshipReference(.wholeElement, let attributes) where storesContentInAnotherPart:
            return "內容存放在檔案的另一個 part，透過 relationship（\(attributes.joined(separator: "、"))）引用，"
                + "但 pptx-swift 無法帶著它存檔：" + (detail ?? Self.uncarriedRelationship)
        case .relationshipReference(let part, let attributes):
            return "\(spaced(part.label(in: element)))引用了 relationship（\(attributes.joined(separator: "、"))），"
                + "但 pptx-swift 無法帶著它存檔：" + (detail ?? Self.uncarriedRelationship)
        case .malformedPassthroughXML(.wholeElement, let detail):
            return "原樣 XML \(detail)，寫出會產生不合法的投影片"
        case .malformedPassthroughXML(let part, let detail):
            return "\(spaced(part.label(in: element)))的原樣 XML \(detail)，寫出會產生不合法的投影片"
        case .invalidPresetGeometry(let prst):
            return "預設幾何 prst=\"\(prst)\" 不是 ST_ShapeType 的值，寫出後檔案需要修復（請改設一個實際的幾何形狀）"
        case .graphicFrameWithoutTable:
            return "沒有表格內容；pptx-swift 只能寫出表格類的 graphicFrame，寫出時它會整個消失"
        }
    }

    public var description: String {
        let slide = "投影片 \(slideIndex + 1)"
        guard element != nil else { return "\(slide) \(reasonDescription)，拒絕存檔" }
        return cjkJoined("\(slide) 的", elementDescription) + "：\(reasonDescription)，拒絕存檔"
    }

    /// 接起兩段文字，交界處一邊是漢字、另一邊是英數字時補一個空格（「的 OLE」
    /// 「內的 SmartArt」），其他情況（全形標點、已有空格）原樣相接（#12 審查 R3 L-4'）。
    /// 公開給把 `elementDescription`、`EmbeddedObjectKind.displayName` 接進自己訊息的
    /// 呼叫端（例如 che-pptx-mcp），讓兩邊的用語排版一致。
    public static func cjkJoined(_ left: String, _ right: String) -> String {
        guard let last = left.unicodeScalars.last, let first = right.unicodeScalars.first else { return left + right }
        func isHan(_ scalar: Unicode.Scalar) -> Bool {
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
        func isLatin(_ scalar: Unicode.Scalar) -> Bool {
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))
        }
        let needsSpace = (isHan(last) && isLatin(first)) || (isLatin(last) && isHan(first))
        return needsSpace ? left + " " + right : left + right
    }

    private func cjkJoined(_ left: String, _ right: String) -> String { Self.cjkJoined(left, right) }

    /// 以 ASCII 結尾的標籤（`p:style`、`原樣 XML`）後面接中文前補一個空格。
    private func spaced(_ label: String) -> String {
        label.last?.isASCII == true ? label + " " : label
    }

    /// `relationshipReference` 沒有 `detail` 時的通用說法。
    private static let uncarriedRelationship =
        "投影片的 preservedRelationships 沒有對應的項目，或該項目指向的 part／media 不在簡報裡，或它指向 pptx-swift 會重新產生的 part"

    private var storesContentInAnotherPart: Bool {
        if case .embeddedObject(let kind)? = element { return kind.storesContentInAnotherPart }
        return false
    }
}

public extension Presentation {
    /// 目前狀態下會讓 `PptxWriter.write` 拒絕存檔的全部原因，依投影片、文件順序
    /// 排列（空陣列表示可以存檔）。`PptxWriter.write` 遇到第一個就丟出
    /// `PPTXError.writeError(blocker.description)`；呼叫端（例如 che-pptx-mcp 的
    /// `open_presentation`）可以在開檔時就列出來，不必等到存檔才發現。
    ///
    /// 例外：`unsupportedMedia` 依讀檔時設定的 `Slide.containsUnsupportedMedia`
    /// 旗標判斷，刪掉媒體元素不會解除它（見 `WriteBlocker.Reason.unsupportedMedia`）。
    ///
    /// 原樣片段引用的 relationship 只要帶得走就不是 blocker（#16，見
    /// `WriteBlocker.Reason.relationshipReference`）。
    var writeBlockers: [WriteBlocker] {
        writeBlockers(preserved: PreservedContentPlan(self))
    }
}

extension Presentation {
    /// `writeBlockers`，保留內容的配置已經算好時用（`PptxWriter.write` 只算一次）。
    func writeBlockers(preserved: PreservedContentPlan) -> [WriteBlocker] {
        slides.enumerated().flatMap { index, slide in
            (slide.containsUnsupportedMedia
                ? [WriteBlocker(slideIndex: index, element: nil, elementId: nil, elementName: nil, reason: .unsupportedMedia)]
                : [])
            + slide.elements.flatMap {
                WriteBlockerScan.blockers(in: $0, slideIndex: index, enclosingGroupIds: [],
                                          relationships: preserved.slides[index])
            }
        }
    }
}

/// 一段會被原樣（或以原樣為底合併）寫進投影片的 XML，以及它在元素上的位置。
struct PassthroughFragment {
    let part: WriteBlocker.PassthroughPart
    let xml: String
}

extension Shape {
    /// 會被原樣寫出的全部片段。`PptxWriter` 寫出的原樣內容都要列在這裡——
    /// `writeBlockers` 只掃這份清單，漏列的片段不會被檢查（writer 另有對整張
    /// 投影片輸出的最後防線，見 `PptxWriter.strayRelationshipReferences`）。
    var passthroughFragments: [PassthroughFragment] {
        spPrPassthroughFragments(geometry: geometryDefinition, fill: fill, outline: outline,
                                 effectXML: effectXML, scene3dXML: scene3dXML, sp3dXML: sp3dXML,
                                 extLstXML: extLstXML, styleXML: styleXML)
    }
}

extension Connector {
    var passthroughFragments: [PassthroughFragment] {
        spPrPassthroughFragments(geometry: geometryDefinition, fill: fill, outline: outline,
                                 effectXML: effectXML, scene3dXML: scene3dXML, sp3dXML: sp3dXML,
                                 extLstXML: extLstXML, styleXML: styleXML)
    }
}

extension Picture {
    /// `p:blipFill` 的填滿模式在前（文件順序），接著是與 `Shape` 相同的 `spPr`
    /// 片段與 `p:style`（PsychQuant/pptx-swift#14）。圖片自己的 `a:blip` 不在這裡：
    /// 它的 `r:embed`／`r:link` 由 writer 配置，不是原樣片段。
    var passthroughFragments: [PassthroughFragment] {
        (fillModeXML.map { [PassthroughFragment(part: .blipFillMode, xml: $0)] } ?? [])
            + spPrPassthroughFragments(geometry: geometryDefinition, fill: fill, outline: outline,
                                       effectXML: effectXML, scene3dXML: scene3dXML, sp3dXML: sp3dXML,
                                       extLstXML: extLstXML, styleXML: styleXML)
    }
}

extension GroupShape {
    var passthroughFragments: [PassthroughFragment] {
        var fragments: [PassthroughFragment] = []
        if case .raw(let xml)? = fill { fragments.append(PassthroughFragment(part: .fill, xml: xml)) }
        if let effectXML { fragments.append(PassthroughFragment(part: .effects, xml: effectXML)) }
        if let scene3dXML { fragments.append(PassthroughFragment(part: .scene3d, xml: scene3dXML)) }
        if let extLstXML { fragments.append(PassthroughFragment(part: .extensionList, xml: extLstXML)) }
        return fragments
    }
}

extension DrawingTable {
    /// 表格會被原樣寫出的全部片段，依文件順序（PsychQuant/pptx-swift#17）：
    /// `a:tblPr`、各欄 `a:gridCol` 的 `a:extLst`，然後每一列裡各儲存格的 `a:tcPr`
    /// 與 `a:extLst`、最後是該列自己的 `a:extLst`。`PptxWriter.serializeGraphicFrame`
    /// 寫出的原樣內容都要列在這裡（理由同 `Shape.passthroughFragments`）。
    var passthroughFragments: [PassthroughFragment] {
        var fragments: [PassthroughFragment] = []
        if let tblPrXML { fragments.append(PassthroughFragment(part: .tableProperties, xml: tblPrXML)) }
        for (columnIndex, column) in columns.enumerated() {
            if let xml = column.extLstXML {
                fragments.append(PassthroughFragment(part: .tableExtensionList(row: nil, column: columnIndex), xml: xml))
            }
        }
        for (rowIndex, row) in rows.enumerated() {
            for (columnIndex, cell) in row.cells.enumerated() {
                if let xml = cell.tcPrXML {
                    fragments.append(PassthroughFragment(part: .tableCellProperties(row: rowIndex, column: columnIndex), xml: xml))
                }
                if let xml = cell.extLstXML {
                    fragments.append(PassthroughFragment(part: .tableExtensionList(row: rowIndex, column: columnIndex), xml: xml))
                }
            }
            if let xml = row.extLstXML {
                fragments.append(PassthroughFragment(part: .tableExtensionList(row: rowIndex, column: nil), xml: xml))
            }
        }
        return fragments
    }
}

extension SlideElement {
    /// 這個元素（群組則連同裡面的元素）會被原樣寫出的全部片段，依文件順序。
    /// `.raw` 元素整個就是一段。保留的 relationship 是否「還被引用」就看這份清單
    /// （`PreservedContentPlan`，#16）。
    var passthroughFragments: [PassthroughFragment] {
        switch self {
        case .shape(let shape): return shape.passthroughFragments
        case .connector(let connector): return connector.passthroughFragments
        case .picture(let picture): return picture.passthroughFragments
        case .group(let group): return group.passthroughFragments + group.elements.flatMap(\.passthroughFragments)
        case .graphicFrame(let frame): return frame.table?.passthroughFragments ?? []
        case .raw(let raw): return [PassthroughFragment(part: .wholeElement, xml: raw.xml)]
        }
    }
}

private func spPrPassthroughFragments(
    geometry: GeometryDefinition, fill: ShapeFill?, outline: ShapeOutline?,
    effectXML: String?, scene3dXML: String?, sp3dXML: String?, extLstXML: String?, styleXML: String?
) -> [PassthroughFragment] {
    var fragments: [PassthroughFragment] = []
    if case .custom(let xml) = geometry { fragments.append(PassthroughFragment(part: .geometry, xml: xml)) }
    if case .raw(let xml)? = fill { fragments.append(PassthroughFragment(part: .fill, xml: xml)) }
    // 外框被 typed 欄位改動過時，寫出的是以原始 XML 為底的合併結果：只改寫
    // w／線條填色／headEnd／tailEnd（這幾樣本身不會帶 relationship），其餘原封
    // 不動——所以檢查原始 XML 就涵蓋了實際寫出的內容。
    if let xml = outline?.source?.xml { fragments.append(PassthroughFragment(part: .outline, xml: xml)) }
    if let effectXML { fragments.append(PassthroughFragment(part: .effects, xml: effectXML)) }
    if let scene3dXML { fragments.append(PassthroughFragment(part: .scene3d, xml: scene3dXML)) }
    if let sp3dXML { fragments.append(PassthroughFragment(part: .shape3d, xml: sp3dXML)) }
    if let extLstXML { fragments.append(PassthroughFragment(part: .extensionList, xml: extLstXML)) }
    if let styleXML { fragments.append(PassthroughFragment(part: .style, xml: styleXML)) }
    return fragments
}

enum WriteBlockerScan {
    /// relationships 命名空間：Transitional 與 Strict 兩種寫法。判斷一律看屬性
    /// 的命名空間 URI，不看前綴字串（前綴可以是任意名字）。
    static let relationshipNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships",
        "http://purl.oclc.org/ooxml/officeDocument/relationships",
    ]

    /// `relationships` 是這張投影片保留的 relationship（哪些引用帶得走）；預設是
    /// 「什麼都沒有保留」，任何引用都帶不走。
    static func blockers(
        in element: SlideElement, slideIndex: Int, enclosingGroupIds: [Int],
        relationships: PreservedContentPlan.SlideRelationships = .init()
    ) -> [WriteBlocker] {
        func make(_ kind: WriteBlocker.Element, _ id: Int?, _ name: String?, _ reason: WriteBlocker.Reason,
                  _ detail: String? = nil) -> WriteBlocker {
            WriteBlocker(slideIndex: slideIndex, element: kind, elementId: id, elementName: name,
                         enclosingGroupIds: enclosingGroupIds, reason: reason, detail: detail)
        }
        func scan(_ kind: WriteBlocker.Element, _ id: Int, _ name: String, _ geometry: GeometryDefinition?,
                  _ fragments: [PassthroughFragment]) -> [WriteBlocker] {
            var result: [WriteBlocker] = []
            if case .preset(let prst, _)? = geometry, !isWritablePreset(prst) {
                result.append(make(kind, id, name, .invalidPresetGeometry(prst: prst)))
            }
            for fragment in fragments {
                if let found = reason(for: fragment, relationships: relationships) {
                    result.append(make(kind, id, name, found.reason, found.detail))
                }
            }
            return result
        }

        switch element {
        case .shape(let shape):
            return scan(.shape, shape.id, shape.name, shape.geometryDefinition, shape.passthroughFragments)
        case .connector(let connector):
            return scan(.connector, connector.id, connector.name, connector.geometryDefinition, connector.passthroughFragments)
        case .group(let group):
            return scan(.group, group.id, group.name, nil, group.passthroughFragments)
                + group.elements.flatMap {
                    blockers(in: $0, slideIndex: slideIndex, enclosingGroupIds: enclosingGroupIds + [group.id],
                             relationships: relationships)
                }
        case .raw(let raw):
            let kind: WriteBlocker.Element = raw.embeddedObjectKind.map { .embeddedObject($0) }
                ?? .unmodeled(localName: raw.localName)
            let fragment = PassthroughFragment(part: .wholeElement, xml: raw.xml)
            let name = firstElementName(in: raw.xml)
            // 旗標說有引用、XML 裡卻找不到（或 XML 無法解析）：不知道引用的是哪一個
            // relationship，無從保留，照舊拒絕。
            if raw.referencesRelationship, (try? inspect(fragment))?.isEmpty ?? true {
                return [make(kind, raw.elementIds.first, name, .relationshipReference(part: .wholeElement, attributes: ["r:*"]),
                             "元素標示為引用了 relationship（referencesRelationship），但它的 XML 裡找不到是哪一個")]
            }
            return reason(for: fragment, relationships: relationships)
                .map { [make(kind, raw.elementIds.first, name, $0.reason, $0.detail)] } ?? []
        case .graphicFrame(let frame):
            if let table = frame.table {
                // 表格的原樣片段（a:tblPr、a:tcPr、各層的 a:extLst，#17）。
                return scan(.graphicFrame, frame.id, frame.name, nil, table.passthroughFragments)
            }
            return frame.table == nil ? [make(.graphicFrame, frame.id, frame.name, .graphicFrameWithoutTable)] : []
        case .picture(let picture):
            // Picture 的 a:blip 由 writer 自己配置 relationship，不在掃描範圍；`spPr`、
            // `p:style` 與填滿模式的原樣片段跟形狀一樣要掃（#14）。
            return scan(.picture, picture.id, picture.name, picture.geometryDefinition, picture.passthroughFragments)
        }
    }

    static func isWritablePreset(_ prst: String) -> Bool {
        !prst.isEmpty && prst != ShapeGeometry.unknown.rawValue && prst != ShapeGeometry.custom.rawValue
    }

    /// 片段擋下存檔的原因：格式不對，或它引用的 relationship 有帶不走的（原因在
    /// `detail`）。引用全部帶得走的片段不是 blocker（#16）。
    private static func reason(
        for fragment: PassthroughFragment, relationships: PreservedContentPlan.SlideRelationships
    ) -> (reason: WriteBlocker.Reason, detail: String?)? {
        do {
            let found = try examine(fragment)
            guard !found.relationshipAttributes.isEmpty || !found.legacyShapeIds.isEmpty else { return nil }
            var names: [String] = []
            var problems: [String] = []
            // 舊式 OLE／控制項：`spid` 指的是 VML 繪圖 part 裡的圖形。那個 part 與
            // 投影片之間的 relationship 帶得走時（見 `PreservedLegacyDrawing`），
            // 片段照一般的引用處理；帶不走時整段都帶不走。
            let shapeProblems = found.legacyShapeIds.compactMap { relationships.problem(ofLegacyShapeId: $0) }
            if !shapeProblems.isEmpty {
                names = found.relationshipAttributes.map(\.name)
                if names.isEmpty { names = ["spid"] }
                for problem in shapeProblems where !problems.contains(problem) { problems.append(problem) }
            } else {
                for attribute in found.relationshipAttributes {
                    guard let problem = relationships.problem(ofReferenceTo: attribute.value) else { continue }
                    names.append(attribute.name)
                    if !problems.contains(problem) { problems.append(problem) }
                }
            }
            guard !names.isEmpty else { return nil }
            // 同一個屬性名稱只列一次（R3 M-1'：一個表格的 16 個 r:embed 不必逐一列出）。
            var seen = Set<String>()
            names = names.filter { seen.insert($0).inserted }
            let detail = problems.prefix(3).joined(separator: "；")
                + (problems.count > 3 ? "（另有 \(problems.count - 3) 個引用也帶不走）" : "")
            return (.relationshipReference(part: fragment.part, attributes: names), detail)
        } catch let problem as FragmentProblem {
            return (.malformedPassthroughXML(part: fragment.part, detail: problem.detail), nil)
        } catch {
            return (.malformedPassthroughXML(part: fragment.part, detail: FragmentProblem.unparsable.detail), nil)
        }
    }

    enum FragmentProblem: Error, Equatable {
        case unparsable
        case rootCount(Int)
        case textOutsideRoot
        case unexpectedRoot(found: String, allowed: [String])
        case unexpectedNamespace(found: String, uri: String?)

        var detail: String {
            switch self {
            case .unparsable: return "無法解析"
            case .rootCount(let count): return "不是恰好一個根元素（有 \(count) 個）"
            case .textOutsideRoot: return "在根元素之外還有文字"
            case .unexpectedRoot(let found, let allowed):
                return "的根元素 <\(found)> 不能放在這個位置（應為 \(allowed.map { "<\($0)>" }.joined(separator: "／"))）"
            case .unexpectedNamespace(let found, let uri):
                return "的根元素 <\(found)> 的命名空間不對（是 \(uri ?? "無命名空間")）"
            }
        }
    }

    /// 核對一段原樣片段寫出後是否合法，回傳其中每一個 relationships 命名空間屬性
    /// 的名稱（元素依文件順序，同一個元素的屬性依名稱）。片段放在與寫出的投影片根節點相同的命名空間環境裡解析
    /// （`a`／`r`／`p` 已綁定）——`PptxReader` 讀到的片段都是 self-contained，
    /// 但呼叫端手動指定的片段可以依賴投影片根節點的宣告，寫出後同樣合法；未綁定
    /// 的其他前綴則視為無法解析。
    ///
    /// 片段必須恰好是一個元素（前後只能有空白），而且根元素要合乎它所在的位置
    /// （`PassthroughPart.allowedRootNames`）：`ShapeFill.raw` 是 `EG_FillProperties`
    /// 的一個選項，兩個根元素或 `<a:ln>` 放進填色位置都會寫出不合 schema 的投影片
    /// （#12 審查 R2 L-2）。在存檔時檢查而不是在建構時拒絕：`ShapeFill.raw` 等是
    /// enum 的 associated value，建構時沒有地方丟錯，而 `writeBlockers` 本來就是
    /// 「事先列出、存檔時拒絕」的單一機制。
    static func inspect(_ fragment: PassthroughFragment) throws -> [String] {
        var seen = Set<String>()
        return try examine(fragment).relationshipAttributes.map(\.name).filter { seen.insert($0).inserted }
    }

    /// 一段片段裡與 relationship 有關的內容。
    struct FragmentReferences {
        /// 每一個 relationships 命名空間的屬性：名稱與值（引用的 Id）。元素依文件
        /// 順序，同一個元素的屬性依名稱。
        var relationshipAttributes: [(name: String, value: String)] = []
        /// 片段裡每一個 `spid` 屬性（沒有命名空間）的值，依文件順序、不重複：
        /// `p:oleObj`／`p:control` 的舊式寫法，指向 VML 繪圖 part 裡 `id` 相同的
        /// 圖形。
        var legacyShapeIds: [String] = []
    }

    /// `inspect` 的完整版：同樣的核對，回傳每個 relationship 屬性的名稱與值，以及
    /// 片段裡的 `spid`（#16）。
    static func examine(_ fragment: PassthroughFragment) throws -> FragmentReferences {
        let wrapped = "<pptx-swift-fragment"
            + " xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\""
            + " xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\""
            + " xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
            + fragment.xml + "</pptx-swift-fragment>"
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: wrapped, options: [])
        } catch {
            throw FragmentProblem.unparsable
        }
        return try withExtendedLifetime(document) {
            guard let wrapper = document.rootElement() else { throw FragmentProblem.unparsable }
            let children = wrapper.children ?? []
            let roots = children.compactMap { $0 as? XMLElement }
            guard roots.count == 1, let root = roots.first else { throw FragmentProblem.rootCount(roots.count) }
            let strayText = children.contains { node in
                node.kind == .text && !(node.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            guard !strayText else { throw FragmentProblem.textOutsideRoot }
            if let allowed = fragment.part.allowedRootNames, !allowed.contains(root.localName ?? "") {
                throw FragmentProblem.unexpectedRoot(found: root.name ?? root.localName ?? "?", allowed: allowed.sorted())
            }
            if let namespaces = fragment.part.allowedRootNamespaces, !namespaces.contains(root.uri ?? "") {
                throw FragmentProblem.unexpectedNamespace(found: root.name ?? root.localName ?? "?", uri: root.uri)
            }
            var found = FragmentReferences()
            for element in try document.nodes(forXPath: "//*[@*]") {
                let attributes = try element.nodes(forXPath: "@*")
                for attribute in attributes where attribute.name == "spid" {
                    let shapeId = attribute.stringValue ?? ""
                    if !found.legacyShapeIds.contains(shapeId) { found.legacyShapeIds.append(shapeId) }
                }
                // 同一個元素的屬性沒有固定順序，各次解析可能不同；排序讓訊息每次都一樣。
                found.relationshipAttributes += attributes
                    .filter { relationshipNamespaces.contains($0.uri ?? "") }
                    .map { (name: $0.name ?? $0.localName ?? "?", value: $0.stringValue ?? "") }
                    .sorted { $0.name < $1.name }
            }
            return found
        }
    }

    /// 未建模元素子樹裡第一個 `cNvPr/@name`（給人看的名稱；找不到或無法解析時為 nil）。
    private static func firstElementName(in xml: String) -> String? {
        guard let document = try? XMLDocument(xmlString: xml, options: []) else { return nil }
        return withExtendedLifetime(document) {
            (try? document.nodes(forXPath: "//*[local-name()='cNvPr']/@name"))?.first?.stringValue
        }
    }
}
