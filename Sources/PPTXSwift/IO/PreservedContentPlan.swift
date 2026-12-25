import Foundation

/// 原樣保留的 relationship 與 part 之中，**目前還被引用**、因此要寫出的那些，
/// 以及寫不出去的原因（PsychQuant/pptx-swift#16）。`Presentation.writeBlockers` 與
/// `PptxWriter` 用同一份結果：一個查「帶不帶得走」，一個照著寫。
///
/// 「還被引用」完全依模型判斷，不看讀檔當時的狀態：
///
/// 1. 一張投影片引用的 Id，是它的元素上所有登記在案的原樣片段
///    （`SlideElement.passthroughFragments`）裡 relationships 命名空間屬性的值。
/// 2. 引用到 SmartArt 資料 part（`diagramData` relationship）時，資料 part 以
///    `dataModelExt relId` 指名的那個 Id 也算被引用——投影片 XML 裡沒有任何屬性
///    提到它，但少了它 SmartArt 的 drawing 快取就斷了。
/// 3. 片段裡有帶 `spid` 的元素（舊式 OLE 物件）時，這張投影片保留的 vmlDrawing
///    relationship 之中，指到的 VML 繪圖 part 含有那個圖形的也算被引用——同樣
///    沒有任何屬性提到它的 Id（`PreservedLegacyDrawing`）。
/// 4. 要寫出的 part 是從這些 relationship 出發、沿著各 part 自己的 relationship
///    走得到的全部；要寫出的 media 是沿途指到的全部。
///
/// 元素被刪掉之後，它引用的 relationship、part 與 media 都不在這份結果裡，也就
/// 不會留在寫出的檔案中。
struct PreservedContentPlan {
    struct SlideRelationships {
        /// 要寫進這張投影片 rels 的保留 relationship，Id 不變。
        var relationships: [PreservedRelationship] = []
        /// writer 替版面配置、typed 圖片與備忘稿頁配 Id 時要避開的 Id（小寫）：
        /// 上面那些，加上 SmartArt 資料 part 指名、但投影片沒有對應項目的 Id
        /// （配給別的東西會讓資料 part 指到不相干的 relationship）。
        var avoidedIds: Set<String> = []
        /// 每個被引用、但帶不走的 Id，以及原因。
        fileprivate(set) var problems: [String: String] = [:]
        /// 片段裡每個 `spid` 指的 VML 圖形帶不走的原因（以 `spid` 的值為鍵）。
        fileprivate(set) var legacyShapeProblems: [String: String] = [:]

        /// `id` 這個引用為什麼帶不走；帶得走時為 `nil`。
        func problem(ofReferenceTo id: String) -> String? {
            if id.isEmpty { return "relationship 屬性的值是空的" }
            return problems[id]
        }

        /// 片段裡 `spid="…"` 指的 VML 圖形為什麼帶不走；帶得走時為 `nil`。預設
        /// （什麼都沒有保留）是帶不走。
        func problem(ofLegacyShapeId shapeId: String) -> String? {
            if let problem = legacyShapeProblems[shapeId] { return problem }
            return carriedLegacyShapeIds.contains(shapeId) ? nil : PreservedLegacyDrawing.missingShapeProblem(shapeId)
        }
        /// 找得到 VML 繪圖 part、而且那個 relationship 帶得走的 `spid`。
        fileprivate(set) var carriedLegacyShapeIds: Set<String> = []
    }

    /// 每張投影片一筆，順序與 `Presentation.slides` 相同。
    let slides: [SlideRelationships]
    /// 要寫出的保留 part，依第一次被引用到的順序；名稱不重複。
    let parts: [PreservedPart]
    /// `parts` 的名稱。
    let partNames: Set<String>
    /// 保留的 relationship 指到的 media（`MediaFile.fileName`）。
    let mediaFileNames: Set<String>

    init(_ presentation: Presentation) {
        // 同名的 part 只認第一個；有重複時 `problems` 會擋下存檔。
        var partsByName: [String: PreservedPart] = [:]
        var countByName: [String: Int] = [:]
        for part in presentation.preservedParts {
            countByName[part.name, default: 0] += 1
            if partsByName[part.name] == nil { partsByName[part.name] = part }
        }
        let imageNames = Set(presentation.images.map(\.fileName))

        // 1. 每張投影片引用的 Id 與要寫的 relationship。
        var slides: [SlideRelationships] = []
        var referencedIdsBySlide: [[String]] = []
        // 每張投影片：片段裡的 spid → 指到含有那個圖形的 VML 繪圖 part 的 relationship Id。
        var legacyDrawingIdsBySlide: [[String: [String]]] = []
        for slide in presentation.slides {
            var referenced: [String] = []
            var seen = Set<String>()
            var legacyShapeIds: [String] = []
            for fragment in slide.elements.flatMap(\.passthroughFragments) {
                guard let found = try? WriteBlockerScan.examine(fragment) else { continue }
                for attribute in found.relationshipAttributes where seen.insert(attribute.value).inserted {
                    referenced.append(attribute.value)
                }
                for shapeId in found.legacyShapeIds where !legacyShapeIds.contains(shapeId) {
                    legacyShapeIds.append(shapeId)
                }
            }
            var avoided = Set(referenced.map { $0.lowercased() })
            // SmartArt：資料 part 指名的 drawing relationship。
            var companions: [String] = []
            for entry in slide.preservedRelationships
            where seen.contains(entry.id) && PreservedDiagram.isDataRelationship(type: entry.type) {
                guard case .part(let name) = entry.target, let part = partsByName[name],
                      let drawingId = PreservedDiagram.drawingRelationshipId(inDataPart: part.data) else { continue }
                avoided.insert(drawingId.lowercased())
                if !seen.contains(drawingId), !companions.contains(drawingId),
                   slide.preservedRelationships.contains(where: { $0.id == drawingId }) {
                    companions.append(drawingId)
                }
            }
            // 舊式 OLE：spid 指的圖形所在的 VML 繪圖 part。
            var legacyDrawingIds: [String: [String]] = [:]
            for shapeId in legacyShapeIds {
                let ids = slide.preservedRelationships.filter { entry in
                    guard PreservedLegacyDrawing.isDrawingRelationship(type: entry.type),
                          case .part(let name) = entry.target, let part = partsByName[name] else { return false }
                    return PreservedLegacyDrawing.contains(shapeId: shapeId, inDrawingPart: part.data)
                }.map(\.id)
                legacyDrawingIds[shapeId] = ids
                for id in ids {
                    avoided.insert(id.lowercased())
                    if !seen.contains(id), !companions.contains(id) { companions.append(id) }
                }
            }
            legacyDrawingIdsBySlide.append(legacyDrawingIds)
            let inUse = seen.union(companions)
            var written = Set<String>()
            let relationships = slide.preservedRelationships.filter { inUse.contains($0.id) && written.insert($0.id).inserted }
            slides.append(SlideRelationships(relationships: relationships, avoidedIds: avoided))
            referencedIdsBySlide.append(referenced + companions)
        }

        // 2. 走得到的 part（依名稱）與 media。
        var reachable: [String] = []
        var reached = Set<String>()
        var media = Set<String>()
        var queue: [PreservedRelationship] = slides.flatMap(\.relationships)
        var next = 0
        while next < queue.count {
            let relationship = queue[next]
            next += 1
            switch relationship.target {
            case .external:
                break
            case .media(let fileName):
                media.insert(fileName)
            case .part(let name):
                guard reached.insert(name).inserted else { break }
                reachable.append(name)
                queue.append(contentsOf: partsByName[name]?.relationships ?? [])
            }
        }
        self.parts = reachable.compactMap { partsByName[$0] }
        self.partNames = Set(parts.map(\.name))
        self.mediaFileNames = media

        // 3. 每個走得到的 part 自己的問題（名稱、是否存在、自己的 rels）。
        var namesByKey: [String: [String]] = [:]
        for name in reachable { namesByKey[PreservedPartName.comparisonKey(name), default: []].append(name) }
        let keys = Set(namesByKey.keys)
        var localProblems: [String: String] = [:]
        for name in reachable {
            if let problem = PreservedPartName.problem(name) {
                localProblems[name] = "part 名稱「\(name)」\(problem)"
                continue
            }
            guard let part = partsByName[name] else {
                localProblems[name] = "part「\(name)」不在 Presentation.preservedParts 裡"
                continue
            }
            if let count = countByName[name], count > 1 {
                localProblems[name] = "part「\(name)」不只一個：Presentation.preservedParts 有 \(count) 個名稱是「\(name)」的 part"
                continue
            }
            let key = PreservedPartName.comparisonKey(name)
            if let twin = namesByKey[key]?.first(where: { $0 != name }) {
                localProblems[name] = "part「\(name)」與「\(twin)」的名稱只有大小寫或字元組合方式不同，寫出後是同一個檔案"
                continue
            }
            if let inside = keys.first(where: { $0.hasPrefix(key + "/") }) {
                localProblems[name] = "part「\(name)」的名稱同時是另一個保留 part（\(namesByKey[inside]?.first ?? inside)）所在的資料夾"
                continue
            }
            var ids = Set<String>()
            for relationship in part.relationships {
                if relationship.id.isEmpty {
                    localProblems[name] = "part「\(name)」有一個沒有 Id 的 relationship"
                } else if !ids.insert(relationship.id).inserted {
                    localProblems[name] = "part「\(name)」有不只一個 Id 為「\(relationship.id)」的 relationship"
                } else if case .media(let fileName) = relationship.target, !imageNames.contains(fileName) {
                    localProblems[name] = "part「\(name)」的 relationship「\(relationship.id)」指向的 media「\(fileName)」不在 Presentation.images 裡"
                } else {
                    continue
                }
                break
            }
        }

        /// 從 `name` 出發走得到的 part 裡，第一個有問題的：`name` 自己的問題原樣
        /// 回傳，再往下的 part 的問題前面說明是經由 `name` 走到的。
        func problem(ofPartNamed name: String) -> String? {
            var visited: Set<String> = [name]
            var pending = [name]
            var index = 0
            while index < pending.count {
                let current = pending[index]
                index += 1
                if let problem = localProblems[current] {
                    return current == name ? problem : "part「\(name)」再引用的 \(problem)"
                }
                for relationship in partsByName[current]?.relationships ?? [] {
                    if case .part(let target) = relationship.target, visited.insert(target).inserted { pending.append(target) }
                }
            }
            return nil
        }

        func problem(of relationship: PreservedRelationship) -> String? {
            switch relationship.target {
            case .external:
                return nil
            case .media(let fileName):
                return imageNames.contains(fileName)
                    ? nil : "「\(relationship.id)」指向的 media「\(fileName)」不在 Presentation.images 裡"
            case .part(let name):
                return problem(ofPartNamed: name).map { "「\(relationship.id)」指向的 \($0)" }
            }
        }

        // 4. 每張投影片上帶不走的引用。
        for (index, slide) in presentation.slides.enumerated() {
            for id in referencedIdsBySlide[index] {
                let entries = slide.preservedRelationships.filter { $0.id == id }
                if entries.isEmpty {
                    slides[index].problems[id] = "投影片的 preservedRelationships 沒有 Id 為「\(id)」的項目"
                        + "（PptxReader 不記錄指向另一張投影片、版面配置等 pptx-swift 會重新產生的 part 的 relationship，也不記錄找不到目標的 relationship）"
                } else if entries.count > 1 {
                    slides[index].problems[id] = "投影片的 preservedRelationships 有 \(entries.count) 個 Id 為「\(id)」的項目，無法判斷引用的是哪一個"
                } else if let problem = problem(of: entries[0]) {
                    slides[index].problems[id] = problem
                }
            }
            // SmartArt 的 drawing relationship 帶不走時，算在引用資料 part 的那個 Id 上
            // （投影片的片段只看得到那一個）。
            for entry in slide.preservedRelationships
            where PreservedDiagram.isDataRelationship(type: entry.type) && slides[index].problems[entry.id] == nil {
                guard case .part(let name) = entry.target, let part = partsByName[name],
                      let drawingId = PreservedDiagram.drawingRelationshipId(inDataPart: part.data),
                      let problem = slides[index].problems[drawingId] else { continue }
                slides[index].problems[entry.id] = "它的資料 part 指名的 drawing relationship 帶不走：\(problem)"
            }
            // 舊式 OLE：spid 指的圖形找不到 VML 繪圖 part，或那個 relationship 帶不走。
            for (shapeId, ids) in legacyDrawingIdsBySlide[index] {
                if ids.isEmpty {
                    slides[index].legacyShapeProblems[shapeId] = PreservedLegacyDrawing.missingShapeProblem(shapeId)
                } else if let problem = ids.lazy.compactMap({ slides[index].problems[$0] }).first {
                    slides[index].legacyShapeProblems[shapeId] =
                        "spid「\(shapeId)」指的圖形所在的 VML 繪圖 part 帶不走：\(problem)"
                } else {
                    slides[index].carriedLegacyShapeIds.insert(shapeId)
                }
            }
        }
        self.slides = slides
    }
}

/// 保留的 part 名稱能不能照原樣寫出。名稱是模型資料（可能來自呼叫端或讀進來的
/// 套件），寫出前一律檢查，writer 絕不把它當成可以信任的路徑。
enum PreservedPartName {
    /// 比較兩個名稱是否會落在同一個檔案：OPC 的 part 名稱不分大小寫，macOS 的
    /// 檔案系統還會把組合字元視為相同。
    static func comparisonKey(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// pptx-swift 自己會寫、或保留給自己用的位置（比較用的小寫形式）。
    private static let writerOwnedDirectories = [
        "ppt/slides/", "ppt/slidelayouts/", "ppt/slidemasters/", "ppt/notesslides/", "ppt/notesmasters/",
        "ppt/handoutmasters/", "ppt/media/", "docprops/",
    ]
    private static let writerOwnedNames: Set<String> = [
        "[content_types].xml", "ppt/presentation.xml", "ppt/theme/theme1.xml", "ppt/theme/theme2.xml",
        // writer 需要它們是資料夾。
        "ppt", "ppt/theme", "docprops",
    ]

    /// 名稱是否屬於 pptx-swift 會重新產生的 part（投影片、版面配置、母片、備忘稿、
    /// 講義母片、`ppt/media/`、`docProps/`、`ppt/presentation.xml`、writer 的兩個
    /// 佈景主題、`[Content_Types].xml`），或任何 relationships part（路徑裡有
    /// `_rels`）。這些 part 寫出後的內容與檔名都由 writer 決定，保留的
    /// relationship 指過去也不會是原本那個內容。
    static func isWriterOwned(_ name: String) -> Bool {
        let key = comparisonKey(name)
        if writerOwnedNames.contains(key) { return true }
        if writerOwnedDirectories.contains(where: { key.hasPrefix($0) || key + "/" == $0 }) { return true }
        return key.split(separator: "/", omittingEmptySubsequences: false).contains("_rels")
    }

    /// 名稱不能用的原因（接在「part 名稱「…」」後面的文字）；可以用時為 `nil`。
    static func problem(_ name: String) -> String? {
        let unsafe = "不是可以安全寫出的 part 名稱"
        guard !name.isEmpty else { return unsafe + "（是空的）" }
        guard !name.hasPrefix("/") else { return unsafe + "（以斜線開頭）" }
        guard !name.contains("\\") else { return unsafe + "（含反斜線）" }
        let hasControlCharacter = name.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
        }
        guard !hasControlCharacter else { return unsafe + "（含控制字元）" }
        for segment in name.split(separator: "/", omittingEmptySubsequences: false) {
            if segment.isEmpty { return unsafe + "（有空的路徑片段）" }
            if segment == "." || segment == ".." { return unsafe + "（含「\(segment)」路徑片段）" }
            if segment.hasSuffix(".") { return unsafe + "（路徑片段以句點結尾）" }
        }
        if isWriterOwned(name) {
            return "是 pptx-swift 自己會寫的 part（投影片、版面配置、母片、備忘稿、media、docProps、relationships 等），寫出後不會是原本的內容"
        }
        // 名稱會以 URI 的形式寫進 Target：`%2e%2e` 這類寫法解碼之後也要合格，否則
        // 讀檔的程式解碼後會把它當成別的路徑。
        if let decoded = name.removingPercentEncoding, decoded != name, let problem = problem(decoded) {
            return problem + "（百分比解碼之後）"
        }
        return nil
    }
}

/// SmartArt 的資料 part 與投影片之間那個不經由 `r:` 屬性的連結。
enum PreservedDiagram {
    /// `…/relationships/diagramData`（Transitional 與 Strict 的結尾相同）。
    static func isDataRelationship(type: String) -> Bool {
        type.hasSuffix("/diagramData")
    }

    /// 資料 part 裡 `<dsp:dataModelExt relId="…">` 的值：投影片的 drawing
    /// relationship 的 Id。沒有這個擴充（PowerPoint 2007 的檔案）或無法解析時為
    /// `nil`。
    static func drawingRelationshipId(inDataPart data: Data) -> String? {
        guard let document = try? XMLDocument(data: data) else { return nil }
        return withExtendedLifetime(document) {
            let extensions = (try? document.nodes(forXPath: "//*[local-name()='dataModelExt']")) ?? []
            for node in extensions {
                guard let element = node as? XMLElement else { continue }
                let id = (element.attributes ?? []).first { $0.name == "relId" }?.stringValue
                if let id, !id.isEmpty { return id }
            }
            return nil
        }
    }
}

/// 舊式 OLE 物件（`<p:oleObj spid="_x0000_s1026" r:id="…">`，PowerPoint 2007 的
/// 寫法，新版也寫在 `mc:Choice Requires="v"` 裡）與投影片之間那個不經由 `r:` 屬性
/// 的連結：`spid` 是 VML 繪圖 part（`ppt/drawings/vmlDrawingN.vml`）裡某個圖形的
/// `id`，那個 part 掛在投影片的 vmlDrawing relationship 上，投影片 XML 裡沒有任何
/// 屬性寫出它的 Id。
enum PreservedLegacyDrawing {
    /// `…/relationships/vmlDrawing`（Transitional 與 Strict 的結尾相同）。
    static func isDrawingRelationship(type: String) -> Bool {
        type.hasSuffix("/vmlDrawing")
    }

    /// VML 繪圖 part 裡有沒有 `id`（或 `o:spid`）是 `shapeId` 的元素。VML 能當 XML
    /// 解析時逐一比對屬性；不能時（有些程式寫出的 VML 不是合法的 XML）退而比對
    /// 帶引號的字串。
    static func contains(shapeId: String, inDrawingPart data: Data) -> Bool {
        guard !shapeId.isEmpty else { return false }
        if let document = try? XMLDocument(data: data) {
            return withExtendedLifetime(document) {
                for node in (try? document.nodes(forXPath: "//*[@*]")) ?? [] {
                    guard let element = node as? XMLElement else { continue }
                    let matches = (element.attributes ?? []).contains { attribute in
                        (attribute.name == "id" || attribute.localName == "spid") && attribute.stringValue == shapeId
                    }
                    if matches { return true }
                }
                return false
            }
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("\"\(shapeId)\"") || text.contains("'\(shapeId)'")
    }

    static func missingShapeProblem(_ shapeId: String) -> String {
        "片段裡 spid「\(shapeId)」指的是 VML 繪圖 part 裡的圖形（舊式 OLE 物件或控制項），"
            + "但這張投影片的 preservedRelationships 沒有指到含有那個圖形的 VML 繪圖 part 的 vmlDrawing relationship"
    }
}

/// 寫 rels 時配 `rIdN` 的計數器：由小到大，跳過要避開的 Id。
struct RelationshipIdAllocator {
    /// 要避開的 Id（小寫）。
    private let avoided: Set<String>
    private var nextNumber: Int

    init(avoiding avoided: Set<String> = [], startingAt first: Int = 1) {
        self.avoided = Set(avoided.map { $0.lowercased() })
        self.nextNumber = first
    }

    mutating func allocate() -> String {
        while avoided.contains("rid\(nextNumber)") { nextNumber += 1 }
        defer { nextNumber += 1 }
        return "rId\(nextNumber)"
    }
}

extension PptxWriter {
    /// 從 `sourcePart` 的 rels 指向 `targetPart` 的相對 `Target`（兩者都是不含開頭
    /// 斜線的 part 名稱）。不能直接出現在 URI 裡的字元以百分比編碼；已經寫成
    /// `%XX` 的保持原樣（套件裡的檔名本來就是 URI 形式）。
    static func relationshipTarget(from sourcePart: String, to targetPart: String) -> String {
        let source = sourcePart.split(separator: "/").dropLast().map(String.init)
        let target = targetPart.split(separator: "/").map(String.init)
        var common = 0
        while common < source.count, common < target.count - 1, source[common] == target[common] { common += 1 }
        let climbs = Array(repeating: "..", count: source.count - common)
        return (climbs + target[common...].map(percentEncodedSegment)).joined(separator: "/")
    }

    /// `[Content_Types].xml` 的 `PartName`：`/` 加上同樣編碼過的 part 名稱。
    static func contentTypePartName(_ partName: String) -> String {
        "/" + partName.split(separator: "/").map { percentEncodedSegment(String($0)) }.joined(separator: "/")
    }

    private static let segmentCharacters: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        set.insert(charactersIn: "-._~!$&'()*+,;=@%")
        return set
    }()

    private static func percentEncodedSegment(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: segmentCharacters) ?? segment
    }

    /// 一筆保留的 relationship 在 `sourcePart` 的 rels 裡的 `<Relationship>`：Id 與
    /// Type 原樣，外部的 Target 原樣，內部的 Target 依寫出的位置重新算。
    ///
    /// - Throws: `PPTXError.writeError`：指向的 media 不在 `media` 裡，或指向的 part
    ///   不在要寫出的 `partNames` 裡。`Presentation.writeBlockers` 已經擋下這兩種
    ///   情況，這裡是最後防線：絕不寫出指向不存在的 part 的 relationship。
    static func preservedRelationshipXML(
        _ relationship: PreservedRelationship, from sourcePart: String, media: MediaPartPlan, partNames: Set<String>
    ) throws -> String {
        let head = "  <Relationship Id=\"\(escapeXML(relationship.id))\" Type=\"\(escapeXML(relationship.type))\""
        switch relationship.target {
        case .external(let target):
            return head + " Target=\"\(escapeXML(target))\" TargetMode=\"External\"/>\n"
        case .media(let fileName):
            guard let partName = media.partName(forMediaFileName: fileName) else {
                throw PPTXError.writeError("保留的 relationship「\(relationship.id)」指向的 media '\(fileName)' 不在 Presentation.images 中，無法寫出")
            }
            let target = relationshipTarget(from: sourcePart, to: "ppt/media/\(partName)")
            return head + " Target=\"\(escapeXML(target))\"/>\n"
        case .part(let name):
            guard partNames.contains(name) else {
                throw PPTXError.writeError("保留的 relationship「\(relationship.id)」指向的 part '\(name)' 不在要寫出的 part 之中，無法寫出")
            }
            return head + " Target=\"\(escapeXML(relationshipTarget(from: sourcePart, to: name)))\"/>\n"
        }
    }

    /// 寫出保留的 part 與它們各自的 rels。part 名稱是模型資料：這裡再檢查一次，
    /// 不合格就丟錯，絕不寫到暫存資料夾之外。
    static func writePreservedParts(_ preserved: PreservedContentPlan, media: MediaPartPlan, to dir: URL) throws {
        for part in preserved.parts {
            if let problem = PreservedPartName.problem(part.name) {
                throw PPTXError.writeError("保留的 part 名稱「\(part.name)」\(problem)，拒絕存檔")
            }
            let segments = part.name.split(separator: "/").map(String.init)
            let file = segments.reduce(dir) { $0.appendingPathComponent($1) }
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try part.data.write(to: file)

            guard !part.relationships.isEmpty else { continue }
            let entries = try part.relationships
                .map { try preservedRelationshipXML($0, from: part.name, media: media, partNames: preserved.partNames) }
                .joined()
            let rels = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            \(entries)</Relationships>
            """
            let relsDirectory = directory.appendingPathComponent("_rels")
            try FileManager.default.createDirectory(at: relsDirectory, withIntermediateDirectories: true)
            try rels.write(to: relsDirectory.appendingPathComponent(file.lastPathComponent + ".rels"),
                           atomically: true, encoding: .utf8)
        }
    }

    /// 保留的 part 的 content type：來源宣告的，沒有時 `.xml` 是 `application/xml`，
    /// 其餘是 `application/octet-stream`。
    static func contentType(of part: PreservedPart) -> String {
        if let declared = part.contentType, !declared.isEmpty { return declared }
        let fileName = (part.name as NSString).lastPathComponent
        return MediaPartPlan.extensionOf(fileName) == "xml" ? "application/xml" : "application/octet-stream"
    }
}
