import Testing
import Foundation
import OOXMLSwift
@testable import PPTXSwift

/// PsychQuant/pptx-swift#17：表格讀進來再寫出去，合併儲存格（`a:tc` 的
/// `gridSpan`／`rowSpan`／`hMerge`／`vMerge`）、儲存格屬性（`a:tcPr`）與表格屬性
/// （`a:tblPr`）全部遺失，而且沒有任何錯誤——writer 對每個儲存格都寫空的
/// `<a:tcPr/>`、對每張表格都寫空的 `<a:tblPr/>`。素材是 `TableProbePackage` 的
/// 3×3 合併表格與真實 fixture `table.pptx`。
///
/// 「往返」這一節的測試只用 #17 之前就有的 API，比對的是寫出後的 XML 與來源片段，
/// 所以修正前就能編譯、並且失敗。
@Suite(.serialized)
struct TableStructureFidelityTests {
    static let nsA = TableProbePackage.nsA

    /// 讀探測簡報、原封不動寫出，交出寫出後投影片 1 的 `a:tbl`。
    private func roundTrippedTable<T>(
        editing edit: (inout Presentation) throws -> Void = { _ in },
        _ body: (XMLElement, URL) throws -> T
    ) throws -> T {
        var pres = try TableProbePackage.read()
        try edit(&pres)
        return try TemporaryPPTX.written(pres, "table-17") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            let slide = try package.xml("ppt/slides/slide1.xml")
            return try withExtendedLifetime(slide) {
                let table = try #require(try TableProbePackage.writtenTable(in: slide))
                return try body(table, url)
            }
        }
    }

    // MARK: - 往返：合併儲存格

    @Test func `Merged cells keep gridSpan rowSpan hMerge and vMerge through a round trip`() throws {
        try roundTrippedTable { table, _ in
            let cells = TableProbePackage.cells(of: table)
            try #require(cells.map(\.count) == [3, 3, 3], "每一列仍要有三個 a:tc（被合併掉的儲存格也在）")
            func merge(_ row: Int, _ column: Int) -> [String: String] {
                TableProbePackage.attributes(of: cells[row][column]).filter { $0.key != "id" }
            }
            #expect(merge(0, 0) == ["gridSpan": "2"])
            #expect(merge(0, 1) == ["hMerge": "1"])
            #expect(merge(0, 2) == ["rowSpan": "2"])
            #expect(merge(1, 0) == [:])
            #expect(merge(1, 1) == [:])
            #expect(merge(1, 2) == ["vMerge": "1"])
            // `rowSpan="1"` 是 schema 預設值，省略不寫；`hMerge="true"` 正規化成 "1"。
            #expect(merge(2, 0) == ["gridSpan": "3"])
            #expect(merge(2, 1) == ["hMerge": "1"])
            #expect(merge(2, 2) == ["hMerge": "1"])
        }
    }

    @Test func `A cell id survives a round trip`() throws {
        try roundTrippedTable { table, _ in
            let cells = TableProbePackage.cells(of: table)
            #expect(TableProbePackage.attributes(of: cells[1][1])["id"] == "cell-e")
            #expect(cells.joined().filter { TableProbePackage.attributes(of: $0)["id"] != nil }.count == 1)
        }
    }

    // MARK: - 往返：a:tcPr

    @Test func `A cells tcPr keeps its borders fill margins and anchor through a round trip`() throws {
        try roundTrippedTable { table, _ in
            let cells = TableProbePackage.cells(of: table)
            func properties(_ row: Int, _ column: Int) throws -> XMLElement {
                let found = TableProbePackage.elementChildren(cells[row][column], named: "tcPr")
                try #require(found.count == 1, "(\(row),\(column)) 要恰好一個 a:tcPr")
                #expect(found[0].uri == Self.nsA)
                return found[0]
            }
            let expected = [
                [0, 0]: try TableProbePackage.canonical(fragment: TableProbePackage.headerCellProperties),
                [0, 2]: try TableProbePackage.canonical(fragment: TableProbePackage.bottomAnchoredCellProperties),
                [1, 0]: try TableProbePackage.canonical(fragment: TableProbePackage.verticalTextCellProperties),
            ]
            for row in 0..<3 {
                for column in 0..<3 {
                    let written = TableProbePackage.canonical(try properties(row, column))
                    // 來源是空的 <a:tcPr/> 或沒有 a:tcPr 的儲存格，寫出仍是空的 a:tcPr。
                    #expect(written == expected[[row, column]] ?? "<a:tcPr></a:tcPr>", "(\(row),\(column))")
                }
            }
        }
    }

    /// `CT_TableCell` 的順序是 `txBody`、`tcPr`、`extLst`。
    @Test func `A cells children are written in schema order`() throws {
        try roundTrippedTable { table, _ in
            for cell in TableProbePackage.cells(of: table).joined() {
                let names = (cell.children ?? []).compactMap { ($0 as? XMLElement)?.localName }
                #expect(names == ["txBody", "tcPr"] || names == ["txBody", "tcPr", "extLst"], "\(names)")
            }
        }
    }

    // MARK: - 往返：a:tblPr

    @Test func `tblPr keeps its style id and flags through a round trip`() throws {
        try roundTrippedTable { table, _ in
            let found = TableProbePackage.elementChildren(table, named: "tblPr")
            try #require(found.count == 1)
            #expect(found[0].uri == Self.nsA)
            #expect(TableProbePackage.attributes(of: found[0]) == ["firstRow": "1", "bandRow": "1"])
            let expected = try TableProbePackage.canonical(fragment: TableProbePackage.tableProperties)
            #expect(TableProbePackage.canonical(found[0]) == expected)
            // CT_Table 的順序：tblPr、tblGrid、tr…
            let names = (table.children ?? []).compactMap { ($0 as? XMLElement)?.localName }
            #expect(names == ["tblPr", "tblGrid", "tr", "tr", "tr"])
        }
    }

    // MARK: - 往返：a:tblGrid、a:tr、a:tc 的 extLst

    @Test func `Column row and cell extension lists survive a round trip`() throws {
        try roundTrippedTable { table, _ in
            let grid = try #require(TableProbePackage.elementChildren(table, named: "tblGrid").first)
            let columns = TableProbePackage.elementChildren(grid, named: "gridCol")
            #expect(columns.map { TableProbePackage.attributes(of: $0) }
                    == [["w": "1828800"], ["w": "1828801"], ["w": "1828799"]])
            let columnLists = columns.map { TableProbePackage.elementChildren($0, named: "extLst").map(TableProbePackage.canonical) }
            let expectedColumnLists = [
                [try TableProbePackage.canonical(fragment: TableProbePackage.columnExtensionList(1001))],
                [try TableProbePackage.canonical(fragment: TableProbePackage.columnExtensionList(1002))],
                [],
            ]
            #expect(columnLists == expectedColumnLists)

            let rows = TableProbePackage.elementChildren(table, named: "tr")
            #expect(rows.map { TableProbePackage.attributes(of: $0) } == [["h": "457200"], ["h": "457201"], ["h": "457199"]])
            let rowLists = rows.map { TableProbePackage.elementChildren($0, named: "extLst").map(TableProbePackage.canonical) }
            let expectedRowLists = [
                [try TableProbePackage.canonical(fragment: TableProbePackage.rowExtensionList(2001))],
                [try TableProbePackage.canonical(fragment: TableProbePackage.rowExtensionList(2002))],
                [],
            ]
            #expect(rowLists == expectedRowLists)
            // CT_TableRow 的順序：tc…、extLst。
            #expect((rows[0].children ?? []).compactMap { ($0 as? XMLElement)?.localName } == ["tc", "tc", "tc", "extLst"])

            let cells = TableProbePackage.cells(of: table)
            let expectedCellList = try TableProbePackage.canonical(fragment: TableProbePackage.cellExtensionList)
            #expect(TableProbePackage.elementChildren(cells[1][1], named: "extLst").map(TableProbePackage.canonical)
                    == [expectedCellList])
            #expect(cells.joined().filter { !TableProbePackage.elementChildren($0, named: "extLst").isEmpty }.count == 1)
        }
    }

    // MARK: - 往返：真實 fixture

    /// `table.pptx` 的表格帶 `firstRow`／`bandRow` 與 `tableStyleId`（中等樣式 2），
    /// 每一欄、每一列各有一個 `a16:colId`／`a16:rowId`。
    @Test func `table pptx keeps its table style and column and row ids`() throws {
        let source = try #require(RealFileTests.fixturePath("table.pptx"))
        let original = try PptxReader.read(from: source)
        try TemporaryPPTX.written(original, "table-17-fixture") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            let slide = try package.xml("ppt/slides/slide1.xml")
            try withExtendedLifetime(slide) {
                let table = try #require(try TableProbePackage.writtenTable(named: "Table 3", in: slide))
                let properties = try #require(TableProbePackage.elementChildren(table, named: "tblPr").first)
                #expect(TableProbePackage.canonical(properties)
                        == "<a:tblPr bandRow=\"1\" firstRow=\"1\"><a:tableStyleId>{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}</a:tableStyleId></a:tblPr>")
                let columnIds = try table.nodes(forXPath: ".//*[local-name()='gridCol']//*[local-name()='colId']")
                    .compactMap { ($0 as? XMLElement)?.attribute(forName: "val")?.stringValue }
                #expect(columnIds == ["3143191818", "2153118079", "3995254300"])
                let rows = TableProbePackage.elementChildren(table, named: "tr")
                let rowIds = try rows.map { row in
                    try row.nodes(forXPath: "*[local-name()='extLst']//*[local-name()='rowId']")
                        .compactMap { ($0 as? XMLElement)?.attribute(forName: "val")?.stringValue }
                }
                #expect(rowIds.count == rows.count)
                #expect(rowIds.allSatisfy { $0.count == 1 }, "每一列各一個 rowId：\(rowIds)")
                #expect(rowIds.first == ["624058682"])
            }
        }
    }

    // MARK: - 往返：只改儲存格文字

    /// 既有的 `DrawingTable.updateCell(row:col:text:)`（che-pptx-mcp 的 `update_cell`）
    /// 只換文字，表格的其餘結構要原封不動。
    @Test func `Editing a cells text through updateCell keeps the tables structure`() throws {
        try roundTrippedTable(editing: { pres in
            let (index, found) = try #require(pres.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
            var frame = found
            var table = try #require(frame.table)
            try table.updateCell(row: 0, col: 0, text: "Header")
            try table.updateCell(row: 1, col: 1, text: "Edited")
            frame.table = table
            pres.slides[0].elements[index] = .graphicFrame(frame)
        }) { table, url in
            let cells = TableProbePackage.cells(of: table)
            let texts = try [(0, 0), (1, 1), (0, 2)].map { row, column in
                try cells[row][column].nodes(forXPath: ".//*[local-name()='t']").first?.stringValue
            }
            #expect(texts == ["Header", "Edited", "C"])

            #expect(TableProbePackage.attributes(of: cells[0][0]) == ["gridSpan": "2"])
            #expect(TableProbePackage.attributes(of: cells[0][1]) == ["hMerge": "1"])
            #expect(TableProbePackage.attributes(of: cells[0][2]) == ["rowSpan": "2"])
            #expect(TableProbePackage.attributes(of: cells[1][1]) == ["id": "cell-e"])
            #expect(TableProbePackage.attributes(of: cells[1][2]) == ["vMerge": "1"])
            let expectedHeader = try TableProbePackage.canonical(fragment: TableProbePackage.headerCellProperties)
            let expectedCellList = try TableProbePackage.canonical(fragment: TableProbePackage.cellExtensionList)
            let expectedTableProperties = try TableProbePackage.canonical(fragment: TableProbePackage.tableProperties)
            #expect(TableProbePackage.elementChildren(cells[0][0], named: "tcPr").map(TableProbePackage.canonical)
                    == [expectedHeader])
            #expect(TableProbePackage.elementChildren(cells[1][1], named: "extLst").map(TableProbePackage.canonical)
                    == [expectedCellList])
            #expect(TableProbePackage.elementChildren(table, named: "tblPr").map(TableProbePackage.canonical)
                    == [expectedTableProperties])

            let reread = try PptxReader.read(from: url)
            let (_, frame) = try #require(reread.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
            #expect(frame.table?.getText() == "Header\t\tC\nD\tEdited\t\nF\t\t")
        }
    }

    // MARK: - 程式建立的表格：輸出不變

    /// 沒有來源 XML 的表格，寫出的 `p:graphicFrame` 必須與 #17 之前逐位元組相同
    /// （下面的字串取自修正前的 writer 輸出）。
    @Test func `A table built in code is written byte for byte as before`() throws {
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [
            .graphicFrame(GraphicFrame(
                id: 2, name: "Table 1",
                position: Position(x: 914400, y: 914400), size: Size(width: 1828800, height: 914400),
                table: DrawingTable(
                    columns: [TableColumn(width: 914400), TableColumn(width: 914401)],
                    rows: [
                        TableRow(height: 457200, cells: [TableCell(text: "A1"), TableCell(text: "B1")]),
                        TableRow(height: 457201, cells: [TableCell(), TableCell(textBody: TextBody())]),
                    ]
                )
            )),
        ]
        try TemporaryPPTX.written(pres, "table-17-code") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let xml = try String(contentsOf: package.root.appendingPathComponent("ppt/slides/slide1.xml"), encoding: .utf8)
            let start = try #require(xml.range(of: "      <p:graphicFrame>"))
            let end = try #require(xml.range(of: "</p:graphicFrame>\n"))
            #expect(String(xml[start.lowerBound..<end.upperBound]) == Self.codeBuiltFrameXML)
        }
    }

    // MARK: - 模型：合併資訊是 typed 欄位，其餘是掛在所屬值上的原樣片段

    @Test func `The reader exposes merge information and the preserved fragments on the model`() throws {
        let pres = try TableProbePackage.read()
        let (_, frame) = try #require(pres.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
        let table = try #require(frame.table)
        try #require(table.rows.map(\.cells.count) == [3, 3, 3])

        #expect(table.rows.map { $0.cells.map(\.gridSpan) } == [[2, 1, 1], [1, 1, 1], [3, 1, 1]])
        #expect(table.rows.map { $0.cells.map(\.rowSpan) } == [[1, 1, 2], [1, 1, 1], [1, 1, 1]])
        #expect(table.rows.map { $0.cells.map(\.horizontalMerge) }
                == [[false, true, false], [false, false, false], [false, true, true]])
        #expect(table.rows.map { $0.cells.map(\.verticalMerge) }
                == [[false, false, false], [false, false, true], [false, false, false]])
        #expect(table.rows.map { $0.cells.map(\.cellId) } == [[nil, nil, nil], [nil, "cell-e", nil], [nil, nil, nil]])

        // 空的 <a:tcPr/> 與沒有 a:tcPr 都讀成 nil；有內容的才保存原樣 XML。
        #expect(table.rows.map { $0.cells.map { $0.tcPrXML != nil } }
                == [[true, false, true], [true, false, false], [false, false, false]])
        #expect(table.rows[0].cells[0].tcPrXML?.contains("<a:prstDash val=\"dash\"") == true)
        #expect(table.rows.map { $0.cells.map { $0.extLstXML != nil } }
                == [[false, false, false], [false, true, false], [false, false, false]])
        #expect(table.tblPrXML?.contains("{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}") == true)
        #expect(table.columns.map { $0.extLstXML != nil } == [true, true, false])
        #expect(table.rows.map { $0.extLstXML != nil } == [true, true, false])

        // 原樣片段是 self-contained 的：自己宣告了用到的 a: 前綴，單獨解析得了。
        for fragment in table.passthroughFragments {
            #expect(fragment.xml.contains("xmlns:a=\"\(Self.nsA)\""), "\(fragment.xml)")
            #expect((try? XMLDocument(xmlString: fragment.xml, options: [])) != nil, "\(fragment.xml)")
        }
        #expect(pres.writeBlockers == [])
    }

    /// 空的 `<a:tblPr/>` 讀成 nil，寫出仍是空標籤。
    @Test func `An empty tblPr reads as nil and is written back empty`() throws {
        let pres = try TableProbePackage.read(frameXML: TableProbePackage.frameXML(tableProperties: "<a:tblPr/>"))
        let (_, frame) = try #require(pres.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
        #expect(frame.table?.tblPrXML == nil)
        try TemporaryPPTX.written(pres, "table-17-empty-tblpr") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            let slide = try package.xml("ppt/slides/slide1.xml")
            try withExtendedLifetime(slide) {
                let table = try #require(try TableProbePackage.writtenTable(in: slide))
                #expect(TableProbePackage.elementChildren(table, named: "tblPr").map(TableProbePackage.canonical)
                        == ["<a:tblPr></a:tblPr>"])
            }
        }
    }

    /// 程式建立的合併表格：合併資訊用 typed 欄位指定，`tcPrXML`／`tblPrXML` 可以是
    /// 依賴投影片根節點 `a:` 宣告的片段（不必 self-contained）。
    @Test func `A merged table built in code writes its spans and properties and reads them back`() throws {
        let fill = "<a:tcPr anchor=\"ctr\"><a:solidFill><a:srgbClr val=\"00FF00\"/></a:solidFill></a:tcPr>"
        let style = "<a:tblPr firstRow=\"1\"><a:tableStyleId>{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}</a:tableStyleId></a:tblPr>"
        var zero = PPTXSwift.TableCell(text: "zero")  // OOXMLSwift 也有 TableCell
        zero.gridSpan = 0     // 小於 1 的值沒有意義，不寫出
        zero.rowSpan = -3
        let table = DrawingTable(
            columns: [TableColumn(width: 914400), TableColumn(width: 914400)],
            rows: [
                TableRow(height: 457200, cells: [
                    TableCell(textBody: TextBody(paragraphs: [TextParagraph(text: "wide")]), gridSpan: 2, tcPrXML: fill),
                    TableCell(horizontalMerge: true),
                ]),
                TableRow(height: 457200, cells: [
                    TableCell(textBody: TextBody(paragraphs: [TextParagraph(text: "tall")]), rowSpan: 2, cellId: "a&b"),
                    zero,
                ]),
                TableRow(height: 457200, cells: [TableCell(verticalMerge: true), TableCell(text: "x")]),
            ],
            tblPrXML: style)
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.graphicFrame(GraphicFrame(id: 2, name: "Built", size: Size(width: 1828800, height: 1371600), table: table))]
        #expect(pres.writeBlockers == [])

        try TemporaryPPTX.written(pres, "table-17-built") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            let slide = try package.xml("ppt/slides/slide1.xml")
            let expectedFill = try TableProbePackage.canonical(fragment: fill)
            let expectedStyle = try TableProbePackage.canonical(fragment: style)
            try withExtendedLifetime(slide) {
                let written = try #require(try TableProbePackage.writtenTable(named: "Built", in: slide))
                let cells = TableProbePackage.cells(of: written)
                #expect(cells.map { $0.map(TableProbePackage.attributes) } == [
                    [["gridSpan": "2"], ["hMerge": "1"]],
                    [["rowSpan": "2", "id": "a&b"], [:]],
                    [["vMerge": "1"], [:]],
                ])
                #expect(TableProbePackage.elementChildren(cells[0][0], named: "tcPr").map(TableProbePackage.canonical) == [expectedFill])
                #expect(TableProbePackage.elementChildren(written, named: "tblPr").map(TableProbePackage.canonical) == [expectedStyle])
            }

            let reread = try PptxReader.read(from: url)
            let (_, frame) = try #require(reread.slides[0].tableFrameIndex(named: "Built"))
            let rereadTable = try #require(frame.table)
            #expect(rereadTable.rows.map { $0.cells.map(\.gridSpan) } == [[2, 1], [1, 1], [1, 1]])
            #expect(rereadTable.rows.map { $0.cells.map(\.rowSpan) } == [[1, 1], [2, 1], [1, 1]])
            #expect(rereadTable.rows.map { $0.cells.map(\.horizontalMerge) } == [[false, true], [false, false], [false, false]])
            #expect(rereadTable.rows.map { $0.cells.map(\.verticalMerge) } == [[false, false], [false, false], [true, false]])
            #expect(rereadTable.rows[1].cells[0].cellId == "a&b")
            #expect(rereadTable.getText() == "wide\t\ntall\tzero\n\tx")
        }
    }

    // MARK: - 改變欄列結構：原樣片段跟著所屬的值走

    /// 原樣片段存在它所屬的 `TableCell`／`TableRow`／`TableColumn` 上，不是依位置
    /// 對應的另一份清單，所以刪列、插列、刪欄、搬動儲存格之後，每一段仍然只會出現
    /// 在它原本的那個值上，新建的值沒有任何片段。合併資訊同樣跟著儲存格走，
    /// **不會**自動重算（見 `DrawingTable` 的說明）——這裡搬走的儲存格仍帶著它的
    /// `gridSpan`。
    @Test func `Preserved fragments travel with their cell row and column when the table is restructured`() throws {
        try roundTrippedTable(editing: { pres in
            let (index, found) = try #require(pres.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
            var frame = found
            var table = try #require(frame.table)
            // 刪掉第 2 列（D、E、vMerge），在最前面插一列新的，
            table.rows.remove(at: 1)
            table.rows.insert(TableRow(height: 111111, cells: [TableCell(text: "n0"), TableCell(text: "n1"), TableCell(text: "n2")]), at: 0)
            // 把原本第 1 列（現在的第 2 列）的 A 與 C 對調，
            table.rows[1].cells.swapAt(0, 2)
            // 再刪掉第 1 欄（連同每一列的第 1 個儲存格），補一欄新的在最後。
            table.columns.remove(at: 0)
            table.columns.append(TableColumn(width: 222222))
            for row in table.rows.indices {
                table.rows[row].cells.remove(at: 0)
                table.rows[row].cells.append(TableCell(text: "new"))
            }
            frame.table = table
            pres.slides[0].elements[index] = .graphicFrame(frame)
        }) { table, _ in
            let expectedHeader = try TableProbePackage.canonical(fragment: TableProbePackage.headerCellProperties)
            let expectedColumnList = try TableProbePackage.canonical(fragment: TableProbePackage.columnExtensionList(1002))
            let expectedRowList = try TableProbePackage.canonical(fragment: TableProbePackage.rowExtensionList(2001))
            func properties(_ cell: XMLElement) -> [String] {
                TableProbePackage.elementChildren(cell, named: "tcPr").map(TableProbePackage.canonical)
            }
            func texts(_ cells: [XMLElement]) throws -> [String] {
                try cells.map { try $0.nodes(forXPath: ".//*[local-name()='t']").first?.stringValue ?? "" }
            }

            // 欄：1002 的 colId 跟著它的欄到了第 1 欄；原本沒有 extLst 的欄與新欄都沒有。
            let grid = try #require(TableProbePackage.elementChildren(table, named: "tblGrid").first)
            let columns = TableProbePackage.elementChildren(grid, named: "gridCol")
            #expect(columns.map { TableProbePackage.attributes(of: $0)["w"] } == ["1828801", "1828799", "222222"])
            #expect(columns.map { TableProbePackage.elementChildren($0, named: "extLst").map(TableProbePackage.canonical) }
                    == [[expectedColumnList], [], []])

            // 列：2001 的 rowId 跟著它的列到了第 2 列；新列與原本沒有 extLst 的列都沒有，
            // 被刪掉的那一列的 2002 不見了。
            let rows = TableProbePackage.elementChildren(table, named: "tr")
            #expect(rows.map { TableProbePackage.attributes(of: $0)["h"] } == ["111111", "457200", "457199"])
            #expect(rows.map { TableProbePackage.elementChildren($0, named: "extLst").map(TableProbePackage.canonical) }
                    == [[], [expectedRowList], []])

            let cells = TableProbePackage.cells(of: table)
            try #require(cells.map(\.count) == [3, 3, 3])
            let writtenTexts = try cells.map(texts)
            #expect(writtenTexts == [["n1", "n2", "new"], ["", "A", "new"], ["", "", "new"]])

            // 新列、新欄的儲存格：沒有屬性、空的 tcPr。
            for cell in cells[0] + [cells[1][2], cells[2][2]] {
                #expect(TableProbePackage.attributes(of: cell) == [:])
                #expect(properties(cell) == ["<a:tcPr></a:tcPr>"])
            }
            // A 帶著它的 tcPr 與 gridSpan 到了 (1,1)；其他儲存格都沒拿到它的 tcPr。
            #expect(TableProbePackage.attributes(of: cells[1][1]) == ["gridSpan": "2"])
            #expect(properties(cells[1][1]) == [expectedHeader])
            #expect(cells.joined().filter { properties($0) == [expectedHeader] }.count == 1)
            #expect(TableProbePackage.attributes(of: cells[1][0]) == ["hMerge": "1"])
            #expect(properties(cells[1][0]) == ["<a:tcPr></a:tcPr>"])
            // 被刪掉的儲存格的片段（C 的 anchor="b"、D 的直書、E 的 id 與 extLst）都不在輸出裡。
            #expect(cells.joined().allSatisfy { TableProbePackage.attributes(of: $0)["id"] == nil })
            #expect(cells.joined().allSatisfy { TableProbePackage.elementChildren($0, named: "extLst").isEmpty })
            #expect(cells.joined().allSatisfy { cell in
                TableProbePackage.elementChildren(cell, named: "tcPr").allSatisfy { properties in
                    let attributes = TableProbePackage.attributes(of: properties)
                    return attributes["anchor"] != "b" && attributes["vert"] == nil
                }
            })
        }
    }

    // MARK: - 原樣片段的 relationship 引用

    static let pictureFillCellProperties =
        "<a:tcPr><a:blipFill><a:blip r:embed=\"rId2\"/><a:stretch><a:fillRect/></a:stretch></a:blipFill></a:tcPr>"

    /// 寫出的投影片 1 的 `xpath` 那些 `a:blip` 的 `r:embed`，以及各自指到的圖。
    static func writtenBlips(_ xpath: String, in package: PackageInspector) throws -> [(id: String?, image: Data?)] {
        let slide = try package.xml("ppt/slides/slide1.xml")
        return try withExtendedLifetime(slide) {
            try slide.nodes(forXPath: xpath).map { node in
                let id = (node as? XMLElement)?.attribute(forLocalName: "embed", uri: TableProbePackage.nsR)?.stringValue
                return (id, try RelationshipProbePackage.imageData(for: id, in: package))
            }
        }
    }

    /// `a:tcPr` 的填色可以是圖片（`a:blipFill r:embed`）。#17 當時這樣的儲存格拒絕
    /// 存檔（原樣寫回的 Id 在 writer 重新配置的 rels 裡不是懸空就是指到別的 part）；
    /// PsychQuant/pptx-swift#16 之後，它引用的 relationship 連同那張圖一起保留，以
    /// 原本的 Id 寫回。拿掉投影片上那一筆保留的 relationship 就又帶不走了，blocker
    /// 指出是哪一格；把那一格的 `tcPrXML` 換掉之後又能存檔。
    @Test func `A cell picture fill read from a file is saved with its image, and blocks only when its relationship is gone`() throws {
        var pres = try TableProbePackage.read(
            frameXML: TableProbePackage.frameXML(headerCellProperties: Self.pictureFillCellProperties))
        #expect(pres.writeBlockers == [])
        let fillImage = try #require(pres.images.first { $0.fileName == "image2.png" }?.data,
                                     "probe assumption: rId2 is image2.png")
        try TemporaryPPTX.written(pres, "table-17-tcpr-blip") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try RelationshipProbePackage.integrityViolations(package) == [])
            let blips = try Self.writtenBlips("//*[local-name()='tcPr']/*[local-name()='blipFill']/*[local-name()='blip']", in: package)
            #expect(blips.map(\.id) == ["rId2"], "the fragment is written as it was read")
            #expect(blips.first?.image == fillImage, "the cell's fill must still be its own image")
        }

        pres.slides[0].preservedRelationships = []
        #expect(pres.writeBlockers == [
            WriteBlocker(slideIndex: 0, element: .graphicFrame, elementId: TableProbePackage.frameId,
                         elementName: TableProbePackage.frameName,
                         reason: .relationshipReference(part: .tableCellProperties(row: 0, column: 0), attributes: ["r:embed"])),
        ])
        let description = try #require(pres.writeBlockers.first?.description)
        #expect(description.hasPrefix(
            "投影片 1 的 graphicFrame id=40「MergedTable」：第 1 列第 1 欄儲存格的 tcPr 引用了 relationship（r:embed），"
                + "但 pptx-swift 無法帶著它存檔：投影片的 preservedRelationships 沒有 Id 為「rId2」的項目"), "\(description)")
        #expect(description.hasSuffix("，拒絕存檔"))

        let url = TemporaryPPTX.url("table-17-tcpr-blip-uncarried")
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        guard case .writeError(let message)? = error else {
            Issue.record("expected .writeError, got \(String(describing: error))")
            return
        }
        #expect(message.contains("MergedTable") && message.contains("第 1 列第 1 欄儲存格的 tcPr"), "\(message)")
        #expect(!FileManager.default.fileExists(atPath: url.path), "nothing may be written")

        // 依「目前」狀態判斷：換掉那一格的 tcPr 之後就能存檔，其餘結構不受影響。
        let (index, found) = try #require(pres.slides[0].tableFrameIndex(named: TableProbePackage.frameName))
        var frame = found
        frame.table?.rows[0].cells[0].tcPrXML = nil
        pres.slides[0].elements[index] = .graphicFrame(frame)
        #expect(pres.writeBlockers == [])
        try TemporaryPPTX.written(pres, "table-17-tcpr-cleared") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try package.integrityViolations() == [])
            #expect(try package.relationshipReferences(in: "ppt/slides/slide1.xml") == [])
            let slide = try package.xml("ppt/slides/slide1.xml")
            try withExtendedLifetime(slide) {
                let table = try #require(try TableProbePackage.writtenTable(in: slide))
                let cells = TableProbePackage.cells(of: table)
                #expect(TableProbePackage.attributes(of: cells[0][0]) == ["gridSpan": "2"])
                #expect(TableProbePackage.elementChildren(cells[0][0], named: "tcPr").map(TableProbePackage.canonical)
                        == ["<a:tcPr></a:tcPr>"])
            }
        }
    }

    /// 表格層級的圖片填色（`a:tblPr`）同樣帶著它的圖寫出（#16）；拿掉保留的
    /// relationship 之後才拒絕。
    @Test func `A table level picture fill in tblPr read from a file is saved with its image, and blocks only when its relationship is gone`() throws {
        let properties = "<a:tblPr firstRow=\"1\"><a:blipFill><a:blip r:embed=\"rId2\"/><a:tile/></a:blipFill></a:tblPr>"
        var pres = try TableProbePackage.read(frameXML: TableProbePackage.frameXML(tableProperties: properties))
        #expect(pres.writeBlockers == [])
        let fillImage = try #require(pres.images.first { $0.fileName == "image2.png" }?.data,
                                     "probe assumption: rId2 is image2.png")
        try TemporaryPPTX.written(pres, "table-17-tblpr-blip") { url in
            let package = try PackageInspector(url)
            defer { package.cleanup() }
            #expect(try RelationshipProbePackage.integrityViolations(package) == [])
            let blips = try Self.writtenBlips("//*[local-name()='tblPr']/*[local-name()='blipFill']/*[local-name()='blip']", in: package)
            #expect(blips.map(\.id) == ["rId2"])
            #expect(blips.first?.image == fillImage)
        }

        pres.slides[0].preservedRelationships = []
        #expect(pres.writeBlockers.map(\.reason) == [.relationshipReference(part: .tableProperties, attributes: ["r:embed"])])
        #expect(pres.writeBlockers.first?.reasonDescription.hasPrefix("表格的 tblPr 引用了 relationship（r:embed）") == true)
        let url = TemporaryPPTX.url("table-17-tblpr-blip-uncarried")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// 每一個原樣欄位都登記在 `DrawingTable.passthroughFragments`：`a:tblPr`、
    /// `a:tcPr`，以及欄、列、儲存格的 `a:extLst`。前綴用 `rel:` 而不是 `r:`——判斷看
    /// 命名空間；表格放在群組裡時 blocker 帶出所屬群組。
    @Test func `Relationship references in every table passthrough field are found and refused`() throws {
        let nsR = TableProbePackage.nsR
        func extensionList(_ id: String) -> String {
            "<a:extLst xmlns:a=\"\(Self.nsA)\"><a:ext uri=\"{X}\"><x:link xmlns:x=\"urn:x\" xmlns:rel=\"\(nsR)\" rel:id=\"\(id)\"/></a:ext></a:extLst>"
        }
        let table = DrawingTable(
            columns: [TableColumn(width: 914400), TableColumn(width: 914400, extLstXML: extensionList("rId5"))],
            rows: [
                TableRow(height: 457200, cells: [TableCell(text: "a"), TableCell(text: "b")]),
                TableRow(height: 457200, cells: [
                    TableCell(text: "c"),
                    TableCell(textBody: TextBody(),
                              tcPrXML: "<a:tcPr><a:blipFill><a:blip xmlns:rel=\"\(nsR)\" rel:embed=\"rId6\" rel:link=\"rId7\"/></a:blipFill></a:tcPr>",
                              extLstXML: extensionList("rId8")),
                ], extLstXML: extensionList("rId9")),
            ],
            tblPrXML: "<a:tblPr><a:effectDag><a:fillOverlay blend=\"over\"><a:blipFill><a:blip r:embed=\"rId4\"/></a:blipFill></a:fillOverlay></a:effectDag></a:tblPr>")
        let frame = GraphicFrame(id: 7, name: "T", table: table)
        var pres = PptxWriter.createNew()
        pres.slides[0].elements = [.group(GroupShape(id: 90, name: "g", elements: [.graphicFrame(frame)]))]

        let blockers = pres.writeBlockers
        #expect(blockers.map(\.reason) == [
            .relationshipReference(part: .tableProperties, attributes: ["r:embed"]),
            .relationshipReference(part: .tableExtensionList(row: nil, column: 1), attributes: ["rel:id"]),
            .relationshipReference(part: .tableCellProperties(row: 1, column: 1), attributes: ["rel:embed", "rel:link"]),
            .relationshipReference(part: .tableExtensionList(row: 1, column: 1), attributes: ["rel:id"]),
            .relationshipReference(part: .tableExtensionList(row: 1, column: nil), attributes: ["rel:id"]),
        ])
        #expect(blockers.allSatisfy { $0.element == .graphicFrame && $0.elementId == 7 && $0.enclosingGroupIds == [90] })
        #expect(blockers.map(\.reasonDescription).map { String($0.prefix(while: { $0 != "引" })) } == [
            "表格的 tblPr ", "第 2 欄（a:gridCol）的 extLst ", "第 2 列第 2 欄儲存格的 tcPr ",
            "第 2 列第 2 欄儲存格的 extLst ", "第 2 列（a:tr）的 extLst ",
        ])

        let url = TemporaryPPTX.url("table-17-all-fields")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // 逐一只留一個欄位帶引用，其餘清掉：每一個都單獨擋得住存檔。
        for keep in 0..<5 {
            var single = table
            if keep != 0 { single.tblPrXML = nil }
            if keep != 1 { single.columns[1].extLstXML = nil }
            if keep != 2 { single.rows[1].cells[1].tcPrXML = nil }
            if keep != 3 { single.rows[1].cells[1].extLstXML = nil }
            if keep != 4 { single.rows[1].extLstXML = nil }
            var one = PptxWriter.createNew()
            one.slides[0].elements = [.graphicFrame(GraphicFrame(id: 7, name: "T", table: single))]
            #expect(one.writeBlockers.count == 1, "field \(keep): \(one.writeBlockers)")
            let singleURL = TemporaryPPTX.url("table-17-field-\(keep)")
            defer { try? FileManager.default.removeItem(at: singleURL) }
            #expect(throws: PPTXError.self, "field \(keep)") { try PptxWriter.write(one, to: singleURL) }
            #expect(!FileManager.default.fileExists(atPath: singleURL.path), "field \(keep)")
        }
    }

    /// 手動指定的片段必須恰好是該位置的那一個元素（`a:tblPr`／`a:tcPr`／`a:extLst`，
    /// DrawingML 命名空間），否則寫出的表格不合 schema。
    @Test func `A table fragment whose root does not fit its slot is refused`() throws {
        func blockers(_ edit: (inout DrawingTable) -> Void) -> [WriteBlocker.Reason] {
            var table = DrawingTable(
                columns: [TableColumn(width: 914400)],
                rows: [TableRow(height: 457200, cells: [TableCell(text: "a")])])
            edit(&table)
            var pres = PptxWriter.createNew()
            pres.slides[0].elements = [.graphicFrame(GraphicFrame(id: 2, name: "T", table: table))]
            let url = TemporaryPPTX.url("table-17-malformed")
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(throws: PPTXError.self) { try PptxWriter.write(pres, to: url) }
            #expect(!FileManager.default.fileExists(atPath: url.path))
            return pres.writeBlockers.map(\.reason)
        }
        #expect(blockers { $0.rows[0].cells[0].tcPrXML = "<a:tblPr/>" } == [
            .malformedPassthroughXML(part: .tableCellProperties(row: 0, column: 0),
                                     detail: "的根元素 <a:tblPr> 不能放在這個位置（應為 <tcPr>）"),
        ])
        #expect(blockers { $0.tblPrXML = "<a:tcPr/>" } == [
            .malformedPassthroughXML(part: .tableProperties, detail: "的根元素 <a:tcPr> 不能放在這個位置（應為 <tblPr>）"),
        ])
        #expect(blockers { $0.rows[0].cells[0].tcPrXML = "<a:tcPr/><a:tcPr/>" } == [
            .malformedPassthroughXML(part: .tableCellProperties(row: 0, column: 0), detail: "不是恰好一個根元素（有 2 個）"),
        ])
        #expect(blockers { $0.columns[0].extLstXML = "<a:tcPr/>" } == [
            .malformedPassthroughXML(part: .tableExtensionList(row: nil, column: 0),
                                     detail: "的根元素 <a:tcPr> 不能放在這個位置（應為 <extLst>）"),
        ])
        #expect(blockers { $0.rows[0].extLstXML = "<p:extLst/>" } == [
            .malformedPassthroughXML(part: .tableExtensionList(row: 0, column: nil),
                                     detail: "的根元素 <p:extLst> 的命名空間不對（是 http://schemas.openxmlformats.org/presentationml/2006/main）"),
        ])
    }

    static let codeBuiltFrameXML = """
              <p:graphicFrame>
                <p:nvGraphicFramePr>
                  <p:cNvPr id="2" name="Table 1"/>
                  <p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr>
                  <p:nvPr/>
                </p:nvGraphicFramePr>
                <p:xfrm>
                  <a:off x="914400" y="914400"/>
                  <a:ext cx="1828800" cy="914400"/>
                </p:xfrm>
                <a:graphic>
                  <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
                    <a:tbl>
                      <a:tblPr/>
                      <a:tblGrid>
                  <a:gridCol w="914400"/>
                  <a:gridCol w="914401"/>
                      </a:tblGrid>
                  <a:tr h="457200">
                    <a:tc>
                      <a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" dirty="0"/><a:t>A1</a:t></a:r></a:p></a:txBody>
                      <a:tcPr/>
                    </a:tc>
                    <a:tc>
                      <a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr lang="en-US" dirty="0"/><a:t>B1</a:t></a:r></a:p></a:txBody>
                      <a:tcPr/>
                    </a:tc>
                  </a:tr>
                  <a:tr h="457201">
                    <a:tc>
                      <a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></a:txBody>
                      <a:tcPr/>
                    </a:tc>
                    <a:tc>
                      <a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="en-US"/></a:p></a:txBody>
                      <a:tcPr/>
                    </a:tc>
                  </a:tr>
                    </a:tbl>
                  </a:graphicData>
                </a:graphic>
              </p:graphicFrame>

        """
}
