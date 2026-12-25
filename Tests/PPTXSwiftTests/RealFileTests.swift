import Testing
import Foundation
@testable import PPTXSwift

/// 用 Apache POI 公開測試檔案驗證 pptx-swift（本地 Fixtures）
/// 來源: https://github.com/apache/poi/tree/trunk/test-data/slideshow (Apache License 2.0)
struct RealFileTests {

    static let testFiles: [(name: String, file: String, description: String)] = [
        ("SampleShow",     "sample1.pptx",   "基本簡報：文字、形狀"),
        ("table_test",     "table.pptx",     "表格測試"),
        ("shapes",         "shapes.pptx",    "多種形狀"),
        ("Header",         "header.pptx",    "含頁首頁尾"),
        ("Comment",        "comment.pptx",   "含備註"),
        ("CroppedBitmap",  "cropped.pptx",   "含裁切圖片"),
        ("EmbeddedAudio",  "audio.pptx",     "含嵌入音訊"),
        ("Performance",    "perf.pptx",      "大簡報（效能測試）"),
    ]

    /// 已知含 `a:audioFile`／`a:videoFile` 等的 fixture 檔名，獨立於
    /// `Slide.containsUnsupportedMedia` 宣告——round trip 測試據此決定要不要
    /// 預期寫出失敗，而不是直接讀該欄位當分支條件。兩者不一致時測試會明確報錯
    /// （見 `roundTrip`），這樣 reader 誤判（不論方向）都會被抓到，不會因為
    /// 分支條件跟被測的欄位是同一份資料而悄悄通過（Codex R1 MEDIUM）。
    static let expectedUnsupportedMediaFiles: Set<String> = ["audio.pptx"]

    /// 已知含「引用的 relationship 帶不走」的未建模元素、因此整份無法存檔的 fixture，
    /// 以及該元素的 `cNvPr/@id`。與 `expectedUnsupportedMediaFiles` 同理，分支條件用
    /// 獨立宣告的清單，並斷言與 `Presentation.writeBlockers` 完全一致。
    ///
    /// 目前是空的。`header.pptx`／`comment.pptx` 在投影片 1、8、11 各有一個內嵌 OLE
    /// 物件（`p:graphicFrame` → `p:oleObj spid r:id`，id 584709、681987、676869）：
    /// PsychQuant/pptx-swift#15 之前它被讀成沒有表格的 typed graphicFrame，存檔時
    /// 被靜默刪除；#15 之後讀成 `.raw`，撞上 relationship 防護而拒絕存檔；#16 之後
    /// 它引用的 relationship、內嵌物件與 `spid` 指的 VML 繪圖 part 一起保留，這兩個
    /// 檔案可以整份存檔，下面的 round trip 測試連 OLE 物件一起驗證。
    static let expectedRelationshipBlockedFiles: [String: Set<Int>] = [:]

    /// 寫出後帶著保留的 relationship（`r:` 引用不只在圖片自己的 blip 上）的 fixture：
    /// 上面說的兩個 OLE 檔案。檢查寫出的套件時，只有這些檔案放寬
    /// `PackageInspector.integrityViolations` 的規則 8；其他 fixture 照舊從嚴。
    static let filesWithPreservedReferences: Set<String> = ["header.pptx", "comment.pptx"]

    /// 核對 `pres` 的 relationship 類拒絕原因與 `expectedRelationshipBlockedFiles`
    /// 一致、`PptxWriter.write` 確實拒絕，然後回傳移除這些元素後的簡報，讓
    /// round trip 測試照常驗證其餘內容。
    static func removingExpectedRelationshipBlockers(_ pres: Presentation, file: String) throws -> Presentation {
        let blockedIds = Set(pres.writeBlockers.compactMap { blocker -> Int? in
            if case .relationshipReference = blocker.reason { return blocker.elementId }
            return nil
        })
        let expected = expectedRelationshipBlockedFiles[file] ?? []
        #expect(blockedIds == expected, "\(file)：relationship 類拒絕原因的元素 id 是 \(blockedIds)，預期 \(expected)")
        guard !expected.isEmpty else { return pres }

        let refusedURL = TemporaryPPTX.url("refused-\(file)")
        defer { try? FileManager.default.removeItem(at: refusedURL) }
        let error = #expect(throws: PPTXError.self, "\(file) 含引用 relationship 的 OLE 物件，寫出應拒絕") {
            try PptxWriter.write(pres, to: refusedURL)
        }
        if case .writeError(let message)? = error {
            #expect(message.contains("OLE 內嵌物件"), "\(file)：\(message)")
        }
        #expect(!FileManager.default.fileExists(atPath: refusedURL.path))

        var writable = pres
        for index in writable.slides.indices {
            writable.slides[index].elements.removeAll { element in
                if case .raw(let raw) = element { return !expected.isDisjoint(with: raw.elementIds) }
                return false
            }
        }
        return writable
    }

    /// 從 Tests/Fixtures/ 取得 fixture 路徑
    static func fixturePath(_ file: String) -> URL? {
        // #file = Tests/PPTXSwiftTests/RealFileTests.swift → 往上一層到 Tests/，再進 Fixtures/
        let testsDir = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()  // PPTXSwiftTests/
        // Fixtures 可能在 PPTXSwiftTests/ 旁邊（resource copy）或在 Tests/ 下
        let candidates = [
            testsDir.appendingPathComponent("Fixtures/\(file)"),
            testsDir.deletingLastPathComponent().appendingPathComponent("Fixtures/\(file)"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    @Test("讀取公開 PPTX — 基本結構", arguments: testFiles)
    func readBasicStructure(file: (name: String, file: String, description: String)) throws {
        guard let url = Self.fixturePath(file.file) else {
            print("⏭ 跳過 \(file.name)：fixture 不存在")
            return
        }

        let pres = try PptxReader.read(from: url)

        print("📊 \(file.name) (\(file.description)):")
        print("   投影片: \(pres.slideCount), 圖片: \(pres.images.count), 母片: \(pres.slideMasters.count)")
        print("   尺寸: \(pres.slideSize.widthInches)×\(pres.slideSize.heightInches) inches")
        if let theme = pres.theme {
            print("   主題: \(theme.name), 字型: \(theme.fontScheme.majorFont)/\(theme.fontScheme.minorFont)")
        }

        #expect(pres.slideCount > 0, "\(file.name) 應該有投影片")
    }

    @Test("讀取公開 PPTX — 文字提取", arguments: testFiles)
    func readTextContent(file: (name: String, file: String, description: String)) throws {
        guard let url = Self.fixturePath(file.file) else { return }
        let pres = try PptxReader.read(from: url)
        let fullText = pres.getText()
        print("   \(file.name): \(fullText.count) chars, \(pres.slides.flatMap(\.shapes).count) shapes total")
    }

    @Test("讀取公開 PPTX — 主題色彩", arguments: testFiles)
    func readTheme(file: (name: String, file: String, description: String)) throws {
        guard let url = Self.fixturePath(file.file) else { return }
        let pres = try PptxReader.read(from: url)
        if let theme = pres.theme {
            let colors = theme.colorScheme.allColors
            #expect(colors.count == 12, "\(file.name) 色彩配置應有 12 色")
            for (name, hex) in colors {
                #expect(!hex.isEmpty, "\(file.name) 的 \(name) 顏色不應為空")
            }
        }
    }

    @Test("讀取公開 PPTX — Round-trip", arguments: testFiles)
    func roundTrip(file: (name: String, file: String, description: String)) throws {
        guard let url = Self.fixturePath(file.file) else { return }
        let pres = try PptxReader.read(from: url)

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pptx-rt-\(UUID().uuidString).pptx")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // audio.pptx 含嵌入音訊（a:audioFile + p:timing 播放觸發）：pptx-swift 不建模這層，
        // PptxWriter 拒絕寫出而不是默默遺失（PsychQuant/pptx-swift#5），round trip 因此預期失敗。
        let flagged = pres.slides.contains(where: { $0.containsUnsupportedMedia })
        let expectsUnsupported = Self.expectedUnsupportedMediaFiles.contains(file.file)
        #expect(flagged == expectsUnsupported,
                "\(file.name)：containsUnsupportedMedia=\(flagged)，但預期\(expectsUnsupported ? "" : "不")應被標記")
        guard expectsUnsupported else {
            let pres = try Self.removingExpectedRelationshipBlockers(pres, file: file.file)
            try PptxWriter.write(pres, to: tempURL)
            let fileSize = try FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int ?? 0
            #expect(fileSize > 0, "\(file.name) round-trip 輸出不應為空")
            let reread = try PptxReader.read(from: tempURL)
            #expect(reread.slideCount == pres.slideCount,
                    "\(file.name) round-trip slides: \(reread.slideCount) vs \(pres.slideCount)")
            print("   \(file.name): \(pres.slideCount) slides → \(fileSize) bytes → \(reread.slideCount) slides ✓")
            return
        }

        #expect(throws: PPTXError.self, "\(file.name) 含不支援的音訊／影片，寫出應拒絕") {
            try PptxWriter.write(pres, to: tempURL)
        }
        #expect(!FileManager.default.fileExists(atPath: tempURL.path), "\(file.name) 寫出失敗不應留下檔案")
        print("   \(file.name): 含音訊／影片，寫出如預期被拒絕")
    }

    @Test("表格解析 — table.pptx")
    func tableSpecific() throws {
        guard let url = Self.fixturePath("table.pptx") else {
            print("⏭ 跳過 table 測試")
            return
        }
        let pres = try PptxReader.read(from: url)
        var tableCount = 0
        for (si, slide) in pres.slides.enumerated() {
            for frame in slide.tables {
                if let table = frame.table {
                    tableCount += 1
                    print("   Slide \(si+1) Table: \(table.columnCount)×\(table.rowCount)")
                }
            }
        }
        print("   共 \(tableCount) 個表格")
    }

    @Test("形狀多樣性 — shapes.pptx")
    func shapesSpecific() throws {
        guard let url = Self.fixturePath("shapes.pptx") else {
            print("⏭ 跳過 shapes 測試")
            return
        }
        let pres = try PptxReader.read(from: url)
        var geometries: Set<String> = []
        for slide in pres.slides {
            for element in slide.elements {
                if case .shape(let shape) = element {
                    geometries.insert(shape.geometry.rawValue)
                }
            }
        }
        print("   幾何形狀: \(geometries.sorted().joined(separator: ", "))")
        #expect(!geometries.isEmpty, "shapes.pptx 應該有形狀")
    }

    @Test("大檔案效能 — perf.pptx")
    func performanceTest() throws {
        guard let url = Self.fixturePath("perf.pptx") else {
            print("⏭ 跳過效能測試")
            return
        }
        let start = Date()
        let pres = try PptxReader.read(from: url)
        let readTime = Date().timeIntervalSince(start)
        print("   讀取 \(pres.slideCount) slides + \(pres.images.count) images in \(String(format: "%.2f", readTime))s")
        #expect(readTime < 10.0, "大簡報讀取應在 10 秒內完成")
    }
}
