import Foundation

/// 圖形框架（對應 p:graphicFrame，用於表格、圖表等）
public struct GraphicFrame {
    public var id: Int
    public var name: String
    public var position: Position
    public var size: Size
    /// 旋轉角度（`p:xfrm` 的 `rot`，ECMA-376 `ST_Angle`：以 60,000 分之一度為單位的
    /// 整數，順時針為正）。`p:xfrm` 用的型別確實就是 `a:CT_Transform2D`——與形狀／
    /// 圖片的 `a:xfrm` 同一個 complex type，只是元素前綴依所在 schema
    /// （`CT_GraphicalObjectFrame`）而不同——`rot`／`flipH`／`flipV` 三個屬性合法
    /// 存在，寫出後是 schema-valid 的 XML（已用 datypic OOXML reference 與
    /// MS-OI29500 §20.1.7.6 交叉核對，非憑印象）。讀取時原樣保留；0（schema 預設）
    /// 表示未旋轉，寫出時省略 `rot` 屬性。正規化規則見 `PptxWriter`。
    ///
    /// **已知的跨應用程式落差（MS-OI29500 §20.1.7.6 明文的 deviation b）**：
    /// 「the standard allows attributes flipH, flipV and rot to be applied to
    /// a graphicFrame」但「In Office, attributes FlipH, flipV and rot are
    /// ignored when applied to a graphicFrame」——也就是說，這三個屬性合法、
    /// pptx-swift 正確地讀寫它們，但**真正的 Microsoft PowerPoint 開啟這個檔案時
    /// 會忽略它們**，表格視覺上不會旋轉／翻轉；LibreOffice 則不受此限，會照
    /// schema 字面套用（已用 headless `--convert-to pdf` 實測驗證：見 PR #7 報告
    /// 的「LibreOffice 驗證」段落）。pptx-swift 仍然正確地往返這三個屬性——若不
    /// 這樣做，一份原本就帶有 `rot` 的真實檔案（不論來源是哪個應用程式寫的）
    /// 讀進來再存出去會遺失這個值，正是這張 issue（#7）要修的那種靜默遺失。
    public var rotation: Int
    /// 是否沿垂直軸水平翻轉（`p:xfrm` 的 `flipH`）。同上，PowerPoint 忽略、
    /// LibreOffice 套用；讀寫本身正確，只是視覺結果因應用程式而異。
    public var flipHorizontal: Bool
    /// 是否沿水平軸垂直翻轉（`p:xfrm` 的 `flipV`）。同上。
    public var flipVertical: Bool
    public var table: DrawingTable?

    public init(
        id: Int = 0,
        name: String = "",
        position: Position = Position(),
        size: Size = Size(),
        rotation: Int = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        table: DrawingTable? = nil
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.size = size
        self.rotation = rotation
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.table = table
    }
}

// MARK: - Drawing Table

/// DrawingML 表格（對應 a:tbl）
///
/// 表格裡沒有 typed 模型的部分——`a:tblPr`、`a:tcPr`，以及 `a:gridCol`／`a:tr`／
/// `a:tc` 的 `a:extLst`——以原樣 XML 保存在它所屬的那個值上（`DrawingTable`／
/// `TableColumn`／`TableRow`／`TableCell`），不是另外一份依位置對應的清單
/// （PsychQuant/pptx-swift#17；做法同 #11 的 `Shape.styleXML`、#12 的
/// `Shape.effectXML` 等）。所以呼叫端增刪、搬動欄列或儲存格時，原樣片段跟著它的
/// 值走，不會錯接到別的儲存格；新建的 `TableCell`／`TableRow`／`TableColumn`
/// 沒有任何原樣片段。
///
/// **改變欄列結構時合併資訊不會自動重算。** `TableCell` 的 `gridSpan`／`rowSpan`／
/// `horizontalMerge`／`verticalMerge` 是各儲存格自己的值；刪掉一列、插入一欄之後，
/// 哪些儲存格仍然合併、跨幾格，由呼叫端自己維持一致（每一列的儲存格數等於
/// `columns.count`，被合併掉的位置仍要有一個標了 `horizontalMerge`／
/// `verticalMerge` 的儲存格）。pptx-swift 不檢查、也不修正合併是否一致。
public struct DrawingTable {
    public var columns: [TableColumn]
    public var rows: [TableRow]
    /// `<a:tblPr>`（`CT_TableProperties`：`firstRow`／`firstCol`／`lastRow`／
    /// `lastCol`／`bandRow`／`bandCol`／`rtl` 旗標、表格樣式 `a:tableStyleId` 或
    /// 內嵌的 `a:tableStyle`、表格層級的填色與效果、`a:extLst`）的原樣 XML，
    /// self-contained（見 `RawSlideElement.xml`／`PptxReader.selfContainedXMLString`）。
    /// `nil` 表示來源沒有 `a:tblPr`、或它是沒有屬性也沒有子元素的空標籤——兩者
    /// 意義相同，寫出時都是 `<a:tblPr/>`（與 #17 之前相同）。
    ///
    /// 片段若引用 relationship（表格層級的圖片填色 `a:blipFill r:embed`），那個
    /// relationship 要在這張投影片的 `Slide.preservedRelationships` 裡才帶得走
    /// （`PptxReader` 讀檔時會記錄，PsychQuant/pptx-swift#16）；帶不走時
    /// `PptxWriter` 拒絕存檔，見 `Presentation.writeBlockers`。
    public var tblPrXML: String?

    public init(columns: [TableColumn] = [], rows: [TableRow] = [], tblPrXML: String? = nil) {
        self.columns = columns
        self.rows = rows
        self.tblPrXML = tblPrXML
    }

    public var columnCount: Int { columns.count }
    public var rowCount: Int { rows.count }

    /// 取得表格純文字
    public func getText() -> String {
        rows.map { row in
            row.cells.map { $0.getText() }.joined(separator: "\t")
        }.joined(separator: "\n")
    }

    /// 取得儲存格文字
    public func getCellText(row: Int, col: Int) -> String? {
        guard row >= 0 && row < rows.count else { return nil }
        guard col >= 0 && col < rows[row].cells.count else { return nil }
        return rows[row].cells[col].getText()
    }

    /// 更新儲存格文字。只換掉該儲存格的 `textBody`；合併資訊、`tcPrXML` 等其餘
    /// 欄位與表格結構都不動。
    public mutating func updateCell(row: Int, col: Int, text: String) throws {
        guard row >= 0 && row < rows.count else {
            throw PPTXError.invalidIndex(row)
        }
        guard col >= 0 && col < rows[row].cells.count else {
            throw PPTXError.invalidIndex(col)
        }
        rows[row].cells[col].textBody = TextBody(paragraphs: [TextParagraph(text: text)])
    }
}

public struct TableColumn {
    public var width: Int  // EMU
    /// `a:gridCol` 的 `<a:extLst>` 原樣 XML（self-contained）；PowerPoint 2016 起
    /// 在這裡放每一欄的 `a16:colId`。`nil` 表示沒有（PsychQuant/pptx-swift#17）。
    public var extLstXML: String?

    public init(width: Int = 0, extLstXML: String? = nil) {
        self.width = width
        self.extLstXML = extLstXML
    }
}

public struct TableRow {
    public var height: Int   // EMU
    public var cells: [TableCell]
    /// `a:tr` 的 `<a:extLst>` 原樣 XML（self-contained）；PowerPoint 2016 起在這裡
    /// 放每一列的 `a16:rowId`。`nil` 表示沒有（PsychQuant/pptx-swift#17）。
    public var extLstXML: String?

    public init(height: Int = 0, cells: [TableCell] = [], extLstXML: String? = nil) {
        self.height = height
        self.cells = cells
        self.extLstXML = extLstXML
    }
}

/// 表格儲存格（對應 a:tc，ECMA-376 `CT_TableCell`）
///
/// 合併儲存格在 DrawingML 裡不是「少幾個 `a:tc`」：每一列永遠有與欄數相同個數的
/// `a:tc`，合併區塊左上角的儲存格帶 `gridSpan`／`rowSpan`，被它蓋住的其餘儲存格
/// 仍然存在，標成 `hMerge`（同一列、被左邊的儲存格橫向併入）或 `vMerge`（被上面
/// 的儲存格縱向併入）。這四個屬性在 #17 之前讀寫都被丟掉，合併儲存格往返後
/// 全部拆開。
public struct TableCell {
    public var textBody: TextBody
    /// `gridSpan`：這個儲存格橫跨的欄數。1（schema 預設值）表示不橫向合併，寫出時
    /// 省略屬性；小於 1 的值沒有意義，同樣不寫出。
    public var gridSpan: Int
    /// `rowSpan`：這個儲存格縱跨的列數。1（schema 預設值）表示不縱向合併，寫出時
    /// 省略屬性；小於 1 的值沒有意義，同樣不寫出。
    public var rowSpan: Int
    /// `hMerge`：這個儲存格被同一列左邊帶 `gridSpan` 的儲存格併入（不顯示）。
    public var horizontalMerge: Bool
    /// `vMerge`：這個儲存格被上方帶 `rowSpan` 的儲存格併入（不顯示）。
    public var verticalMerge: Bool
    /// `a:tc` 的 `id` 屬性（`xsd:string`）：無障礙用的儲存格識別碼，`a:tcPr` 的
    /// `a:headers` 以它指出某個儲存格的標題儲存格。原樣字串往返，`nil` 表示沒有。
    public var cellId: String?
    /// `<a:tcPr>`（`CT_TableCellProperties`：邊距 `marL`／`marR`／`marT`／`marB`、
    /// `anchor`／`anchorCtr`／`vert`／`horzOverflow`、六種框線 `a:lnL`／`a:lnR`／
    /// `a:lnT`／`a:lnB`／`a:lnTlToBr`／`a:lnBlToTr`、`a:cell3D`、填色、
    /// `a:headers`、`a:extLst`）的原樣 XML，self-contained。`nil` 表示來源沒有
    /// `a:tcPr`、或它是沒有屬性也沒有子元素的空標籤——兩者意義相同，寫出時都是
    /// `<a:tcPr/>`（與 #17 之前相同）。
    ///
    /// 片段若引用 relationship（儲存格的圖片填色 `a:blipFill r:embed`），那個
    /// relationship 要在這張投影片的 `Slide.preservedRelationships` 裡才帶得走
    /// （`PptxReader` 讀檔時會記錄，PsychQuant/pptx-swift#16）。帶不走時
    /// `PptxWriter` 拒絕存檔，見 `Presentation.writeBlockers`；把它設成 `nil`
    /// 或換成不含圖片的 `a:tcPr` 就能存檔。
    public var tcPrXML: String?
    /// `a:tc` 的 `<a:extLst>` 原樣 XML（self-contained），`nil` 表示沒有。
    public var extLstXML: String?

    public init(
        textBody: TextBody = TextBody(),
        gridSpan: Int = 1,
        rowSpan: Int = 1,
        horizontalMerge: Bool = false,
        verticalMerge: Bool = false,
        cellId: String? = nil,
        tcPrXML: String? = nil,
        extLstXML: String? = nil
    ) {
        self.textBody = textBody
        self.gridSpan = gridSpan
        self.rowSpan = rowSpan
        self.horizontalMerge = horizontalMerge
        self.verticalMerge = verticalMerge
        self.cellId = cellId
        self.tcPrXML = tcPrXML
        self.extLstXML = extLstXML
    }

    public init(text: String) {
        self.init(textBody: TextBody(paragraphs: [TextParagraph(text: text)]))
    }

    public func getText() -> String {
        textBody.getText()
    }
}
