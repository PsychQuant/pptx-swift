import Foundation
import ZIPFoundation
// ZipHelper reused from OOXMLSwift for ZIP extraction
import OOXMLSwift

/// PPTX 檔案讀取器
public struct PptxReader {

    // MARK: - Internal Types

    /// 簡化的關係結構（PPTX 用）
    struct Rel {
        let id: String
        let typeURI: String
        let target: String
        var targetMode: String? = nil
        /// For image relationships: the file name directly under `ppt/media/`
        /// that the target resolves to, when that part is a regular media file
        /// (see `resolvedMediaFileName`). Nil otherwise.
        var mediaFileName: String? = nil

        var isExternal: Bool { targetMode?.caseInsensitiveCompare("External") == .orderedSame }

        var isSlide: Bool { typeURI.hasSuffix("/slide") }
        var isSlideMaster: Bool { typeURI.hasSuffix("/slideMaster") }
        var isSlideLayout: Bool { typeURI.hasSuffix("/slideLayout") }
        var isTheme: Bool { typeURI.hasSuffix("/theme") }
        var isImage: Bool { typeURI.hasSuffix("/image") }
        var isNotesSlide: Bool { typeURI.hasSuffix("/notesSlide") }
    }

    private static let nsR = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let nsA = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let nsP = "http://schemas.openxmlformats.org/presentationml/2006/main"

    /// An `xsd:boolean` attribute value. The lexical space is `{true, false,
    /// 1, 0}` (case-sensitive; both `"1"` and `"true"` are ordinary XSD
    /// compliance, not extra permissiveness) with the `whiteSpace` facet
    /// `collapse` — a producer may pad the value with leading/trailing XML
    /// whitespace (`" true "`) and it still means `true`; `PptxWriter` itself
    /// always emits the bare `"1"`. Anything else (including an absent
    /// attribute) is `false`, matching the schema default for `flipH`／
    /// `flipV`. Trims only the four XML whitespace characters (space, tab,
    /// CR, LF) — not `.whitespacesAndNewlines`, which also strips Unicode
    /// whitespace (e.g. non-breaking space) outside XSD's whiteSpace facet
    /// and would accept lexically-invalid input as if it were padded
    /// (Codex review round 1 LOW fixed the missing trim; round 2 LOW
    /// tightened the trim set to match the XSD facet exactly).
    static func parseXSDBoolean(_ value: String?) -> Bool {
        let xmlWhitespace = CharacterSet(charactersIn: " \t\r\n")
        guard let trimmed = value?.trimmingCharacters(in: xmlWhitespace) else { return false }
        return trimmed == "1" || trimmed == "true"
    }

    // MARK: - Public API

    /// 讀取 .pptx 檔案並解析為 Presentation
    public static func read(from url: URL) throws -> Presentation {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PPTXError.fileNotFound(url.path)
        }

        let tempDir = try ZipHelper.unzip(url)
        defer { ZipHelper.cleanup(tempDir) }
        return try read(unpackedPackageAt: tempDir)
    }

    /// Parses a package that has already been extracted to `tempDir`.
    static func read(unpackedPackageAt tempDir: URL) throws -> Presentation {
        var presentation = Presentation()

        // 1. 解析 presentation.xml
        let presURL = tempDir.appendingPathComponent("ppt/presentation.xml")
        guard FileManager.default.fileExists(atPath: presURL.path) else {
            throw PPTXError.parseError("找不到 ppt/presentation.xml")
        }
        let presData = try Data(contentsOf: presURL)
        let presXML = try XMLDocument(data: presData)
        try parsePresentationXML(presXML, into: &presentation)

        // 2. 解析 presentation relationships
        let presRels = try parseRelationships(
            from: tempDir.appendingPathComponent("ppt/_rels/presentation.xml.rels")
        )

        /// 關係指到的 part；Target 可以是相對路徑，也可以是從封裝根目錄開始的 `/ppt/…`。
        func partPath(_ rel: Rel) -> String? {
            existingPartPath(target: rel.target, relativeTo: "ppt/presentation.xml", packageRoot: tempDir)
        }

        // 3. 解析 theme
        if let themePath = presRels.first(where: { $0.isTheme }).flatMap(partPath) {
            let themeURL = tempDir.appendingPathComponent(themePath)
            if FileManager.default.fileExists(atPath: themeURL.path) {
                let themeData = try Data(contentsOf: themeURL)
                let themeXML = try XMLDocument(data: themeData)
                presentation.theme = try parseTheme(from: themeXML)
            }
        }

        // 4. 解析每張投影片（依 p:sldIdLst 的順序，不是檔名的順序）
        let slideRels = try slidesInPresentationOrder(presRels, presentationXML: presXML)

        // 來源套件為各 part 宣告的 content type（圖片與原樣保留的 part 都要）
        let contentTypes = try parseContentTypes(in: tempDir)
        var preservedParts = PreservedPartStore()

        var placeholderCache: [String: PlaceholderTransforms] = [:]
        for slideRel in slideRels {
            guard let slidePartPath = partPath(slideRel) else { continue }
            let slideURL = tempDir.appendingPathComponent(slidePartPath)
            guard FileManager.default.fileExists(atPath: slideURL.path) else { continue }

            let slideData = try Data(contentsOf: slideURL)
            let slideXML = try XMLDocument(data: BlankText.protected(slideData))

            // 投影片的 relationships
            let slideRelsURL = tempDir.appendingPathComponent(relationshipsPath(ofPart: slidePartPath))
            let slideRelationships = ((try? parseRelationships(from: slideRelsURL)) ?? []).map { rel in
                var rel = rel
                rel.mediaFileName = resolvedMediaFileName(for: rel, sourcePartPath: slidePartPath, packageRoot: tempDir)
                return rel
            }

            var slide = try parseSlide(
                from: slideXML, relationships: slideRelationships,
                placeholders: placeholderTransforms(
                    forSlideAt: slidePartPath, relationships: slideRelationships, packageRoot: tempDir,
                    cache: &placeholderCache))

            // 原樣片段引用的 relationship 與它們指到的 part（#16）
            slide.preservedRelationships = preservedRelationships(
                ofSlide: slideXML, at: slidePartPath, relationships: slideRelationships,
                packageRoot: tempDir, contentTypes: contentTypes, into: &preservedParts)

            // 解析 notes
            if let notesRel = slideRelationships.first(where: { $0.isNotesSlide }),
               let notesPath = existingPartPath(target: notesRel.target, relativeTo: slidePartPath, packageRoot: tempDir) {
                let notesURL = tempDir.appendingPathComponent(notesPath)
                if FileManager.default.fileExists(atPath: notesURL.path) {
                    let notesData = try Data(contentsOf: notesURL)
                    let notesXML = try XMLDocument(data: BlankText.protected(notesData))
                    slide.notes = try parseNotes(from: notesXML)
                }
            }

            presentation.slides.append(slide)
        }

        presentation.preservedParts = preservedParts.parts

        // 5. 提取圖片資源（連同來源套件為各 part 宣告的 content type）
        presentation.images = try extractImages(from: tempDir, contentTypes: contentTypes)

        // 6. 解析 slide masters
        let masterRels = presRels.filter { $0.isSlideMaster }
        for masterRel in masterRels {
            guard let masterPath = partPath(masterRel) else { continue }
            let masterURL = tempDir.appendingPathComponent(masterPath)
            if FileManager.default.fileExists(atPath: masterURL.path) {
                let masterData = try Data(contentsOf: masterURL)
                let masterXML = try XMLDocument(data: masterData)
                let master = try parseSlideMaster(from: masterXML, id: masterRel.id)
                presentation.slideMasters.append(master)
            }
        }

        // 7. 解析 slide layouts
        let layoutRels = presRels.filter { $0.isSlideLayout }
        for layoutRel in layoutRels {
            guard let layoutPath = partPath(layoutRel) else { continue }
            let layoutURL = tempDir.appendingPathComponent(layoutPath)
            if FileManager.default.fileExists(atPath: layoutURL.path) {
                let layoutData = try Data(contentsOf: layoutURL)
                let layoutXML = try XMLDocument(data: layoutData)
                let layout = try parseSlideLayout(from: layoutXML, id: layoutRel.id)
                presentation.slideLayouts.append(layout)
            }
        }

        // 8. 解析 document properties
        let coreURL = tempDir.appendingPathComponent("docProps/core.xml")
        if FileManager.default.fileExists(atPath: coreURL.path) {
            let coreData = try Data(contentsOf: coreURL)
            let coreXML = try XMLDocument(data: coreData)
            presentation.properties = try parseCoreProperties(from: coreXML)
        }

        return presentation
    }

    /// What the slide's placeholders inherit, read from the layout the slide
    /// points at and the master that layout points at. A missing or unreadable
    /// layout or master contributes nothing. `cache` is keyed by layout part.
    private static func placeholderTransforms(
        forSlideAt slidePartPath: String, relationships: [Rel], packageRoot: URL,
        cache: inout [String: PlaceholderTransforms]
    ) -> PlaceholderTransforms? {
        func partPath(_ rels: [Rel], from sourcePath: String, where matches: (Rel) -> Bool) -> String? {
            rels.first { matches($0) && !$0.isExternal }
                .flatMap { existingPartPath(target: $0.target, relativeTo: sourcePath, packageRoot: packageRoot) }
        }
        func document(_ path: String) -> XMLDocument? {
            (try? Data(contentsOf: packageRoot.appendingPathComponent(path))).flatMap { try? XMLDocument(data: $0) }
        }
        guard let layoutPath = partPath(relationships, from: slidePartPath, where: \.isSlideLayout) else { return nil }
        if let cached = cache[layoutPath] { return cached }

        let relsURL = packageRoot.appendingPathComponent(relationshipsPath(ofPart: layoutPath))
        let layoutRels = (try? parseRelationships(from: relsURL)) ?? []
        let masterPath = partPath(layoutRels, from: layoutPath, where: \.isSlideMaster)
        let transforms = PlaceholderTransforms(layout: document(layoutPath), master: masterPath.flatMap(document))
        cache[layoutPath] = transforms
        return transforms
    }

    // MARK: - Presentation XML

    private static func parsePresentationXML(_ xml: XMLDocument, into presentation: inout Presentation) throws {
        let root = xml.rootElement()

        // 投影片尺寸
        if let sldSz = try root?.nodes(forXPath: "//*[local-name()='sldSz']").first as? XMLElement {
            let cx = Int(sldSz.attribute(forName: "cx")?.stringValue ?? "") ?? 9144000
            let cy = Int(sldSz.attribute(forName: "cy")?.stringValue ?? "") ?? 6858000
            presentation.slideSize = SlideSize(width: cx, height: cy)
        }
    }

    /// The slide relationships in the order the presentation shows them.
    ///
    /// The order is `p:sldIdLst`'s, one `p:sldId` per slide. Part names say
    /// nothing about it: a program can move a slide by changing only this list,
    /// so `slide2.xml` can be the first slide. A slide part the list leaves
    /// out is not a slide of the presentation. Only a package without a usable
    /// list falls back to the order of the part names.
    private static func slidesInPresentationOrder(_ relationships: [Rel], presentationXML: XMLDocument) throws -> [Rel] {
        let slides = relationships.filter { $0.isSlide }
        let listed = try presentationXML.nodes(forXPath: "//*[local-name()='sldIdLst']/*[local-name()='sldId']")
            .compactMap { node -> Rel? in
                // `p:sldId` has both `id` (a number) and `r:id`; only the
                // latter is in the relationships namespace.
                let attributes = (node as? XMLElement)?.attributes ?? []
                guard let id = attributes.first(where: {
                    $0.localName == "id" && WriteBlockerScan.relationshipNamespaces.contains($0.uri ?? "")
                })?.stringValue else { return nil }
                return slides.first { $0.id == id }
            }
        guard listed.isEmpty else { return listed }
        return slides.sorted { $0.target.localizedStandardCompare($1.target) == .orderedAscending }
    }

    // MARK: - Relationships

    private static func parseRelationships(from url: URL) throws -> [Rel] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }

        let data = try Data(contentsOf: url)
        let xml = try XMLDocument(data: data)

        var relationships: [Rel] = []
        let relNodes = try xml.nodes(forXPath: "//*[local-name()='Relationship']")

        for node in relNodes {
            guard let element = node as? XMLElement else { continue }
            let id = element.attribute(forName: "Id")?.stringValue ?? ""
            let typeStr = element.attribute(forName: "Type")?.stringValue ?? ""
            let target = element.attribute(forName: "Target")?.stringValue ?? ""
            let targetMode = element.attribute(forName: "TargetMode")?.stringValue
            relationships.append(Rel(id: id, typeURI: typeStr, target: target, targetMode: targetMode))
        }

        return relationships
    }

    // MARK: - Part names

    /// The relationships part of `partPath`: `ppt/slides/slide1.xml` has
    /// `ppt/slides/_rels/slide1.xml.rels`.
    private static func relationshipsPath(ofPart partPath: String) -> String {
        let name = partPath as NSString
        return "\(name.deletingLastPathComponent)/_rels/\(name.lastPathComponent).rels"
    }

    /// The media file name an image relationship points at, or nil unless all
    /// hold: the relationship is an internal image relationship, its target
    /// resolves (relative to `sourcePartPath`) to exactly `ppt/media/<name>`,
    /// and that part passes `isRegularMediaFile` (a regular file, not a link,
    /// really inside the package's `ppt/media`).
    static func resolvedMediaFileName(for rel: Rel, sourcePartPath: String, packageRoot: URL) -> String? {
        guard rel.isImage, !rel.isExternal,
              let partPath = existingPartPath(target: rel.target, relativeTo: sourcePartPath, packageRoot: packageRoot)
        else { return nil }
        let segments = partPath.split(separator: "/")
        guard segments.count == 3, segments[0] == "ppt", segments[1] == "media" else { return nil }

        guard let realMedia = realMediaDirectory(packageRoot: packageRoot),
              isRegularMediaFile(atPath: packageRoot.appendingPathComponent(partPath).path,
                                 realMediaDirectory: realMedia) else { return nil }
        return String(segments[2])
    }

    // MARK: - Media file safety
    //
    // One check decides what counts as a media part, for both the picture →
    // media link (`resolvedMediaFileName`) and the media read
    // (`extractImages`): a regular file — by `lstat`, so a symbolic link,
    // FIFO, socket, device or directory never qualifies and is never opened —
    // whose real path is directly inside the package's real `ppt/media`.

    /// Real path of the package's `ppt/media`, or nil when `ppt` or
    /// `ppt/media` is missing, is not a directory, is a symbolic link, or
    /// resolves outside the package root.
    static func realMediaDirectory(packageRoot: URL) -> String? {
        for component in ["ppt", "ppt/media"] {
            guard fileType(atPath: packageRoot.appendingPathComponent(component).path) == S_IFDIR else {
                return nil
            }
        }
        guard let realRoot = realPath(packageRoot.path),
              let realMedia = realPath(packageRoot.appendingPathComponent("ppt/media").path),
              realMedia.hasPrefix(realRoot + "/") else { return nil }
        return realMedia
    }

    /// Whether `path` is a regular file (not followed if it is a link) whose
    /// real path lies directly inside `realMediaDirectory`.
    static func isRegularMediaFile(atPath path: String, realMediaDirectory: String) -> Bool {
        guard fileType(atPath: path) == S_IFREG, let real = realPath(path) else { return false }
        return (real as NSString).deletingLastPathComponent == realMediaDirectory
    }

    /// `lstat` file type bits (`S_IFREG`, `S_IFDIR`, `S_IFLNK`, …), or nil.
    private static func fileType(atPath path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Resolves a relationship `Target` to a package part name (OPC, ECMA-376
    /// Part 2 §9.3): relative targets resolve against the source part's
    /// directory, a leading `/` means the package root, targets are
    /// percent-decoded unless `decoding` is false, and `.` / `..` segments are
    /// normalised. Returns nil for an empty target or one that climbs above the
    /// package root.
    static func resolvePartPath(target: String, relativeTo sourcePartPath: String, decoding: Bool = true) -> String? {
        let decoded = decoding ? target.removingPercentEncoding ?? target : target
        guard !decoded.isEmpty else { return nil }
        var segments: [Substring] = decoded.hasPrefix("/")
            ? []
            : Array(sourcePartPath.split(separator: "/").dropLast())
        for segment in decoded.split(separator: "/") {
            switch segment {
            case ".":
                continue
            case "..":
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
            default:
                segments.append(segment)
            }
        }
        return segments.isEmpty ? nil : segments.joined(separator: "/")
    }

    /// The file in the package that a relationship `Target` names, or nil when
    /// there is none. OPC names a zip entry as the target spells it
    /// (`slide%203.xml`), but some programs write the decoded name
    /// (`slide 3.xml`), so the target is looked up as written first.
    static func existingPartPath(target: String, relativeTo sourcePartPath: String, packageRoot: URL) -> String? {
        [false, true].lazy
            .compactMap { resolvePartPath(target: target, relativeTo: sourcePartPath, decoding: $0) }
            .first { FileManager.default.fileExists(atPath: packageRoot.appendingPathComponent($0).path) }
    }

    // MARK: - Preserved relationships (PsychQuant/pptx-swift#16)

    /// 讀檔過程中累積的 `Presentation.preservedParts`：同一個 part 只讀一次。
    struct PreservedPartStore {
        private var loaded: [PreservedPart] = []
        private var indexByName: [String: Int] = [:]
        /// 讀到一半發現帶不走的 part（自己的 rels 讀不了）：不放進結果。
        private var discarded = Set<String>()

        /// 讀進來的 part，依第一次被引用到的順序。
        var parts: [PreservedPart] { loaded.filter { !discarded.contains($0.name) } }

        /// 這個名稱是否已經處理過（不論結果）。
        func contains(_ name: String) -> Bool { indexByName[name] != nil }
        func part(named name: String) -> PreservedPart? {
            discarded.contains(name) ? nil : indexByName[name].map { loaded[$0] }
        }

        /// 先佔位、之後再補 relationship：part 之間互相引用時不會無窮遞迴。
        mutating func add(_ part: PreservedPart) {
            indexByName[part.name] = loaded.count
            loaded.append(part)
        }

        mutating func setRelationships(_ relationships: [PreservedRelationship], ofPartNamed name: String) {
            guard let index = indexByName[name] else { return }
            loaded[index].relationships = relationships
        }

        mutating func discard(_ name: String) {
            discarded.insert(name)
        }
    }

    /// 投影片的原樣片段引用的 relationship（`Slide.preservedRelationships`），並把
    /// 它們指到的 part 讀進 `store`。
    ///
    /// 1. 收集投影片 XML 裡每一個 relationships 命名空間屬性的值，typed 圖片自己的
    ///    `a:blip` 除外（那個 relationship 由 writer 配置）。用的是與 writer 相同的
    ///    結構判斷（`PptxWriter.isWriterOwnedPictureBlip`），不是「reader 把哪些
    ///    元素讀成原樣片段」：多記的項目不會被寫出（writer 只寫還被片段引用的），
    ///    少記的才會讓檔案存不了。
    /// 2. 投影片的 rels 裡 Id 在其中的，各記一筆。指向 pptx-swift 會重新產生的
    ///    part，或找不到目標的不記——那樣的引用存檔時照舊被拒絕。
    /// 3. 指到 SmartArt 的資料 part 時，資料 part 以 `dataModelExt relId` 指名的
    ///    drawing relationship 也記下來。
    /// 4. 投影片裡有帶 `spid` 的元素（舊式 OLE 物件）時，投影片的 vmlDrawing
    ///    relationship 也記下來：`spid` 指的圖形在那個 part 裡。
    private static func preservedRelationships(
        ofSlide xml: XMLDocument, at slidePartPath: String, relationships: [Rel],
        packageRoot: URL, contentTypes: ContentTypes, into store: inout PreservedPartStore
    ) -> [PreservedRelationship] {
        var referenced = Set<String>()
        var hasLegacyShapeId = false
        for node in (try? xml.nodes(forXPath: "//*[@*]")) ?? [] {
            guard let element = node as? XMLElement, !PptxWriter.isWriterOwnedPictureBlip(element) else { continue }
            for attribute in element.attributes ?? [] {
                if attribute.name == "spid" { hasLegacyShapeId = true }
                guard WriteBlockerScan.relationshipNamespaces.contains(attribute.uri ?? "") else { continue }
                if let value = attribute.stringValue, !value.isEmpty { referenced.insert(value) }
            }
        }
        // 舊式 OLE（`p:oleObj spid`）：圖形在 VML 繪圖 part 裡，投影片的 vmlDrawing
        // relationship 沒有任何屬性寫出 Id，照類型全部記下來。寫出時只寫 spid 還
        // 對得上的那些（`PreservedLegacyDrawing`）。
        if hasLegacyShapeId {
            for rel in relationships where PreservedLegacyDrawing.isDrawingRelationship(type: rel.typeURI) {
                referenced.insert(rel.id)
            }
        }
        guard !referenced.isEmpty else { return [] }

        func record(_ rel: Rel) -> PreservedRelationship? {
            guard !rel.id.isEmpty,
                  let target = preservedTarget(of: rel, sourcePartPath: slidePartPath, packageRoot: packageRoot,
                                               contentTypes: contentTypes, keepsUnloadable: false, into: &store)
            else { return nil }
            return PreservedRelationship(id: rel.id, type: rel.typeURI, target: target)
        }

        var preserved = relationships.filter { referenced.contains($0.id) }.compactMap(record)
        for entry in preserved where PreservedDiagram.isDataRelationship(type: entry.type) {
            guard case .part(let name) = entry.target, let data = store.part(named: name)?.data,
                  let drawingId = PreservedDiagram.drawingRelationshipId(inDataPart: data),
                  referenced.insert(drawingId).inserted else { continue }
            preserved += relationships.filter { $0.id == drawingId }.compactMap(record)
        }
        return preserved
    }

    /// 一個 relationship 的目標在模型裡的寫法，必要時把目標 part 讀進 `store`：
    ///
    /// - 外部 → `.external`；
    /// - 直接位於 `ppt/media/` 的一般檔案 → `.media`（任何 relationship 類型，不限
    ///   image；內容在 `Presentation.images`）；
    /// - 套件裡其他的一般檔案，而且不是 pptx-swift 會重新產生的 part → `.part`，
    ///   連同它自己的 relationship 一路讀進來；
    /// - 其餘（找不到目標、不是一般檔案、名稱不能安全寫出、pptx-swift 會重新產生
    ///   的 part）：`keepsUnloadable` 為 `false` 時回傳 `nil`（投影片的 relationship：
    ///   不記錄）；為 `true` 時回傳不讀內容的 `.part`（保留的 part 自己的
    ///   relationship：留著讓存檔被拒絕，而不是默默少一筆）。
    private static func preservedTarget(
        of rel: Rel, sourcePartPath: String, packageRoot: URL, contentTypes: ContentTypes,
        keepsUnloadable: Bool, into store: inout PreservedPartStore
    ) -> PreservedRelationship.Target? {
        if rel.isExternal { return .external(rel.target) }
        guard let path = existingPartPath(target: rel.target, relativeTo: sourcePartPath, packageRoot: packageRoot) else {
            guard keepsUnloadable else { return nil }
            return .part(name: resolvePartPath(target: rel.target, relativeTo: sourcePartPath) ?? rel.target)
        }
        let unloadable: PreservedRelationship.Target? = keepsUnloadable ? .part(name: path) : nil

        let segments = path.split(separator: "/")
        if segments.count == 3, segments[0] == "ppt", segments[1] == "media" {
            guard let realMedia = realMediaDirectory(packageRoot: packageRoot),
                  isRegularMediaFile(atPath: packageRoot.appendingPathComponent(path).path,
                                     realMediaDirectory: realMedia) else { return unloadable }
            return .media(fileName: String(segments[2]))
        }

        guard PreservedPartName.problem(path) == nil else { return unloadable }
        if store.contains(path) { return store.part(named: path) == nil ? unloadable : .part(name: path) }
        guard isRegularPackageFile(path, packageRoot: packageRoot),
              let data = try? Data(contentsOf: packageRoot.appendingPathComponent(path)) else { return unloadable }

        let declaredType = contentTypes.contentType(ofPart: "/" + path)
            ?? contentTypes.contentType(ofPart: "/" + (path.removingPercentEncoding ?? path))
        store.add(PreservedPart(name: path, data: data, contentType: declaredType))

        // part 自己的 rels。有這個檔案卻讀不了（不是一般檔案、不是合法的 XML）時，
        // 不能把 part 當成「沒有 relationship」寫回去——它內容裡的引用會全部懸空。
        // 這個 part 不保留，引用它的地方存檔時會被拒絕。
        let relsPath = relationshipsPath(ofPart: path)
        let relsFile = packageRoot.appendingPathComponent(relsPath)
        var rels: [Rel] = []
        if fileType(atPath: relsFile.path) != nil {
            guard isRegularPackageFile(relsPath, packageRoot: packageRoot),
                  let parsed = try? parseRelationships(from: relsFile) else {
                store.discard(path)
                return unloadable
            }
            rels = parsed
        }
        let own = rels.compactMap { rel -> PreservedRelationship? in
            preservedTarget(of: rel, sourcePartPath: path, packageRoot: packageRoot, contentTypes: contentTypes,
                            keepsUnloadable: true, into: &store)
                .map { PreservedRelationship(id: rel.id, type: rel.typeURI, target: $0) }
        }
        store.setRelationships(own, ofPartNamed: path)
        return .part(name: path)
    }

    /// `partPath` 是不是套件裡的一般檔案：以 `lstat` 判斷（符號連結、FIFO、資料夾
    /// 都不算，也不會被開啟），而且真實路徑在套件根目錄之內。與 media 的檢查
    /// （`isRegularMediaFile`）同一個原則。
    private static func isRegularPackageFile(_ partPath: String, packageRoot: URL) -> Bool {
        let path = packageRoot.appendingPathComponent(partPath).path
        guard fileType(atPath: path) == S_IFREG, let real = realPath(path),
              let realRoot = realPath(packageRoot.path) else { return false }
        return real.hasPrefix(realRoot + "/")
    }

    // MARK: - Theme

    private static func parseTheme(from xml: XMLDocument) throws -> Theme {
        var theme = Theme()

        // Theme name
        if let themeElement = try xml.nodes(forXPath: "//*[local-name()='theme']").first as? XMLElement {
            theme.name = themeElement.attribute(forName: "name")?.stringValue ?? ""
        }

        // Color scheme
        if let clrScheme = try xml.nodes(forXPath: "//*[local-name()='clrScheme']").first as? XMLElement {
            theme.colorScheme.name = clrScheme.attribute(forName: "name")?.stringValue ?? ""

            let colorNames = ["dk1", "lt1", "dk2", "lt2", "accent1", "accent2", "accent3",
                             "accent4", "accent5", "accent6", "hlink", "folHlink"]

            for name in colorNames {
                if let colorNode = try clrScheme.nodes(forXPath: "*[local-name()='\(name)']").first as? XMLElement {
                    if let hex = extractColorHex(from: colorNode) {
                        switch name {
                        case "dk1": theme.colorScheme.dk1 = hex
                        case "lt1": theme.colorScheme.lt1 = hex
                        case "dk2": theme.colorScheme.dk2 = hex
                        case "lt2": theme.colorScheme.lt2 = hex
                        case "accent1": theme.colorScheme.accent1 = hex
                        case "accent2": theme.colorScheme.accent2 = hex
                        case "accent3": theme.colorScheme.accent3 = hex
                        case "accent4": theme.colorScheme.accent4 = hex
                        case "accent5": theme.colorScheme.accent5 = hex
                        case "accent6": theme.colorScheme.accent6 = hex
                        case "hlink": theme.colorScheme.hlink = hex
                        case "folHlink": theme.colorScheme.folHlink = hex
                        default: break
                        }
                    }
                }
            }
        }

        // Font scheme
        if let fontScheme = try xml.nodes(forXPath: "//*[local-name()='fontScheme']").first as? XMLElement {
            theme.fontScheme.name = fontScheme.attribute(forName: "name")?.stringValue ?? ""

            if let majorFont = try fontScheme.nodes(forXPath: "*[local-name()='majorFont']/*[local-name()='latin']").first as? XMLElement {
                theme.fontScheme.majorFont = majorFont.attribute(forName: "typeface")?.stringValue ?? ""
            }
            if let minorFont = try fontScheme.nodes(forXPath: "*[local-name()='minorFont']/*[local-name()='latin']").first as? XMLElement {
                theme.fontScheme.minorFont = minorFont.attribute(forName: "typeface")?.stringValue ?? ""
            }
        }

        return theme
    }

    /// 從顏色節點提取 hex 值
    private static func extractColorHex(from element: XMLElement) -> String? {
        // <a:srgbClr val="FF0000"/>
        if let srgb = try? element.nodes(forXPath: "*[local-name()='srgbClr']").first as? XMLElement {
            return srgb.attribute(forName: "val")?.stringValue
        }
        // <a:sysClr val="windowText" lastClr="000000"/>
        if let sys = try? element.nodes(forXPath: "*[local-name()='sysClr']").first as? XMLElement {
            return sys.attribute(forName: "lastClr")?.stringValue
        }
        return nil
    }

    // MARK: - Slide

    private static func parseSlide(
        from xml: XMLDocument, relationships: [Rel], placeholders: PlaceholderTransforms?
    ) throws -> Slide {
        var slide = Slide()

        // `show` 預設是 true，只有明確寫成 false 才是隱藏的投影片
        if let show = xml.rootElement()?.attribute(forName: "show")?.stringValue {
            slide.isHidden = !parseXSDBoolean(show)
        }

        // 解析 shape tree
        if let spTree = try xml.nodes(forXPath: "//*[local-name()='spTree']").first as? XMLElement {
            slide.elements = try parseShapeTree(spTree, relationships: relationships, placeholders: placeholders)
        }

        // 解析 transition
        if let transition = try xml.nodes(forXPath: "//*[local-name()='transition']").first as? XMLElement {
            slide.transition = parseTransition(transition)
        }

        // 嵌入或連結的音訊／影片，涵蓋兩類 pptx-swift 都不建模、寫出時會遺失的來源：
        //
        // 1. CT_ApplicationNonVisualDrawingProps 的 EG_Media choice group
        //    （ECMA-376 Part 1 §19.3.1.1，DrawingML 命名空間）五種都要涵蓋，
        //    不是只有 audioFile／videoFile（Codex R1 HIGH 2）。
        // 2. 換場音效與動畫播放音效（`p:transition/p:sndAc/p:stSnd/p:snd`、
        //    animation 的 play-sound 效果），走 CT_EmbeddedWAVAudioFile 的
        //    `p:snd`（PresentationML 命名空間），跟 EG_Media 是不同機制
        //    （Codex R2 HIGH：只查 EG_Media 漏掉這類）。`SlideTransition`
        //    模型本來就沒有音效欄位，reader／writer 目前完全不解析
        //    `p:sndAc`，所以這類音效的丟失連偵測都沒有，遑論拒絕。
        //
        // 用 local-name() 撈節點後在 Swift 端核對 `.uri`，不靠 XPath 的
        // namespace-uri()：Foundation 的 XPath 引擎在 attribute node 上已知
        // 不可靠（PackageInspector.relationshipReferences 的註解），element
        // node 上沒把握，乾脆兩者都不依賴（Codex R2 MEDIUM——先前版本沒有
        // namespace 檢查，理論上會被同名但不相干命名空間的擴充元素誤觸發）。
        let unsupportedMediaElements: [(localName: String, namespace: String)] = [
            ("audioFile", nsA), ("videoFile", nsA), ("wavAudioFile", nsA),
            ("audioCd", nsA), ("quickTimeFile", nsA),
            ("snd", nsP),
        ]
        let unsupportedMediaXPath = Set(unsupportedMediaElements.map(\.localName))
            .map { "//*[local-name()='\($0)']" }
            .joined(separator: " | ")
        let expectedNamespace = Dictionary(unsupportedMediaElements.map { ($0.localName, $0.namespace) },
                                            uniquingKeysWith: { first, _ in first })
        let candidates = try xml.nodes(forXPath: unsupportedMediaXPath)
        slide.containsUnsupportedMedia = candidates.contains { node in
            guard let element = node as? XMLElement, let name = element.localName else { return false }
            return expectedNamespace[name] == element.uri
        }

        return slide
    }

    // MARK: - Shape Tree

    private static func parseShapeTree(
        _ spTree: XMLElement, relationships: [Rel], placeholders: PlaceholderTransforms?
    ) throws -> [SlideElement] {
        var elements: [SlideElement] = []

        for child in spTree.children ?? [] {
            guard let element = child as? XMLElement else { continue }
            let localName = element.localName ?? element.name ?? ""

            switch localName {
            case "sp":
                let shape = try parseShape(element, placeholders: placeholders)
                elements.append(.shape(shape))
            case "pic":
                let picture = try parsePicture(element, relationships: relationships, placeholders: placeholders)
                elements.append(.picture(picture))
            case "graphicFrame":
                elements.append(try parseGraphicFrameElement(element))
            case "grpSp":
                let group = try parseGroupShape(element, relationships: relationships)
                elements.append(.group(group))
            case "cxnSp":
                let connector = try parseConnector(element)
                elements.append(.connector(connector))
            case "nvGrpSpPr", "grpSpPr":
                // spTree／grpSp 自己的結構性子元素（非視覺屬性、群組屬性），
                // 不是「內容」——PptxWriter 的樣板本來就無條件寫出它自己的
                // 版本，原樣保留這兩個會在輸出裡重複一份，不是遺失，是損毀。
                // 跟 #7 以前既有行為一致：一直是 default: break 的一部分。
                break
            default:
                // 其餘未建模的子元素（`mc:AlternateContent`、`p:contentPart`、
                // 或任何未來的未知元素）：原樣保留其 XML，不默默丟掉
                // （PsychQuant/pptx-swift#9）。
                elements.append(.raw(try parseRawSlideElement(element)))
            }
        }

        return elements
    }

    // MARK: - Shape

    private static func parseShape(_ element: XMLElement, placeholders: PlaceholderTransforms? = nil) throws -> Shape {
        var shape = Shape()

        // Non-visual properties
        if let cNvPr = try element.nodes(forXPath: ".//*[local-name()='cNvPr']").first as? XMLElement {
            shape.id = Int(cNvPr.attribute(forName: "id")?.stringValue ?? "0") ?? 0
            shape.name = cNvPr.attribute(forName: "name")?.stringValue ?? ""
        }

        // Placeholder
        if let ph = try element.nodes(forXPath: ".//*[local-name()='ph']").first as? XMLElement {
            let typeStr = ph.attribute(forName: "type")?.stringValue ?? "body"
            shape.placeholder = PlaceholderType(rawValue: typeStr) ?? .unknown
        }

        // Shape properties (position, size, geometry)
        if let spPr = try element.nodes(forXPath: "./*[local-name()='spPr']").first as? XMLElement {
            parseShapeProperties(spPr, position: &shape.position, size: &shape.size,
                               rotation: &shape.rotation, flipHorizontal: &shape.flipHorizontal, flipVertical: &shape.flipVertical,
                               fill: &shape.fill, outline: &shape.outline, geometry: &shape.geometryDefinition,
                               effectXML: &shape.effectXML, scene3dXML: &shape.scene3dXML,
                               sp3dXML: &shape.sp3dXML, extLstXML: &shape.extLstXML,
                               blackWhiteMode: &shape.blackWhiteMode)
        }

        if let unowned = unownedTransform(of: element, placeholders: placeholders) {
            shape.position = unowned.transform.position
            shape.size = unowned.transform.size
            shape.rotation = unowned.transform.rotation
            shape.flipHorizontal = unowned.transform.flipHorizontal
            shape.flipVertical = unowned.transform.flipVertical
            shape.transformAsRead = unowned
        }

        // Theme style reference (p:style — PsychQuant/pptx-swift#11), kept
        // verbatim; see `Shape.styleXML`'s doc comment for why.
        if let style = try element.nodes(forXPath: "./*[local-name()='style']").first as? XMLElement {
            shape.styleXML = selfContainedXMLString(for: style)
        }

        // Text body
        if let txBody = try element.nodes(forXPath: "./*[local-name()='txBody']").first as? XMLElement {
            shape.textBody = try parseTextBody(txBody)
        }

        return shape
    }

    // MARK: - Picture

    private static func parsePicture(
        _ element: XMLElement, relationships: [Rel], placeholders: PlaceholderTransforms? = nil
    ) throws -> Picture {
        var picture = Picture()

        if let cNvPr = try element.nodes(forXPath: ".//*[local-name()='cNvPr']").first as? XMLElement {
            picture.id = Int(cNvPr.attribute(forName: "id")?.stringValue ?? "0") ?? 0
            picture.name = cNvPr.attribute(forName: "name")?.stringValue ?? ""
            picture.description = cNvPr.attribute(forName: "descr")?.stringValue
        }

        // Image reference
        if let blip = try element.nodes(forXPath: ".//*[local-name()='blip']").first as? XMLElement {
            // r:embed attribute — try with namespace first, then without
            picture.imageRelationshipId = blip.attribute(forLocalName: "embed", uri: nsR)?.stringValue
                ?? blip.attribute(forName: "r:embed")?.stringValue
                ?? ""
            // r:embed → ppt/media/ 檔名（已在讀取 slide relationships 時解析並驗證存在）
            picture.mediaFileName = relationships
                .first(where: { $0.id == picture.imageRelationshipId })?
                .mediaFileName

            // r:link：外部連結圖片。只在該 relationship 確實是 TargetMode="External"
            // 時採用其 Target，避免把內部 relationship 的相對路徑誤當成外部連結。
            if let linkId = blip.attribute(forLocalName: "link", uri: nsR)?.stringValue
                ?? blip.attribute(forName: "r:link")?.stringValue,
               !linkId.isEmpty,
               let linkRel = relationships.first(where: { $0.id == linkId }), linkRel.isExternal {
                picture.externalImageTarget = linkRel.target
            }
        }

        // Crop (#2)
        picture.sourceRect = try parseSourceRect(element)
        // Fill mode: tile, or a stretch that is not the default (#14)
        picture.fillModeXML = parseFillMode(element)

        // `p:spPr`（PsychQuant/pptx-swift#14）：與 `p:sp`／`p:cxnSp` 同一個 complex
        // type（`CT_ShapeProperties`），整段交給 `parseShapeProperties`：位置與大小
        // 之外，裁切形狀（`prstGeom`／`custGeom`）、填色、外框、效果、3-D、`extLst`、
        // `bwMode` 都進 `Picture` 的對應欄位。以前這些讀進區域變數後就丟掉，
        // `serializePicture` 再一律寫 `prst="rect"`。沒有幾何的 `spPr`（版面配置
        // 佔位符裡的圖片）維持預設的 `rect`，與以前寫出的一樣。
        if let spPr = try element.nodes(forXPath: "./*[local-name()='spPr']").first as? XMLElement {
            parseShapeProperties(spPr, position: &picture.position, size: &picture.size,
                               rotation: &picture.rotation, flipHorizontal: &picture.flipHorizontal, flipVertical: &picture.flipVertical,
                               fill: &picture.fill, outline: &picture.outline, geometry: &picture.geometryDefinition,
                               effectXML: &picture.effectXML, scene3dXML: &picture.scene3dXML,
                               sp3dXML: &picture.sp3dXML, extLstXML: &picture.extLstXML,
                               blackWhiteMode: &picture.blackWhiteMode)
        }

        // Theme style reference (p:style — PsychQuant/pptx-swift#11 for shapes
        // and connectors, #14 for pictures), kept verbatim; see
        // `Shape.styleXML`'s doc comment for why.
        if let style = try element.nodes(forXPath: "./*[local-name()='style']").first as? XMLElement {
            picture.styleXML = selfContainedXMLString(for: style)
        }
        if let unowned = unownedTransform(of: element, placeholders: placeholders) {
            picture.position = unowned.transform.position
            picture.size = unowned.transform.size
            picture.rotation = unowned.transform.rotation
            picture.flipHorizontal = unowned.transform.flipHorizontal
            picture.flipVertical = unowned.transform.flipVertical
            picture.transformAsRead = unowned
        }

        return picture
    }

    /// `p:blipFill` 的填滿模式（`EG_FillModeProperties`：`a:tile`｜`a:stretch`）的原樣
    /// XML，預設的拉伸回傳 nil（見 `Picture.fillModeXML`）。預設的拉伸是沒有屬性、
    /// 沒有子元素或只有一個空的 `<a:fillRect/>` 的 `<a:stretch>`：`fillRect` 省略時
    /// 就是填滿整個框，兩種寫法等價，`PptxWriter` 一律寫成後者。沒有填滿模式
    /// （schema 上可省略）也回傳 nil。
    private static func parseFillMode(_ pic: XMLElement) -> String? {
        guard let blipFill = elementChildren(of: pic).first(where: { $0.localName == "blipFill" }),
              let mode = elementChildren(of: blipFill).first(where: { $0.localName == "tile" || $0.localName == "stretch" })
        else { return nil }
        if mode.localName == "stretch", (mode.attributes ?? []).isEmpty {
            let children = elementChildren(of: mode)
            let isDefaultFillRect = children.count == 1 && children[0].localName == "fillRect"
                && (children[0].attributes ?? []).isEmpty && elementChildren(of: children[0]).isEmpty
            if children.isEmpty || isDefaultFillRect { return nil }
        }
        return selfContainedXMLString(for: mode)
    }

    /// `<a:srcRect>` of a picture's `blipFill`, or nil when there is none.
    /// An edge that is absent or unparsable takes the schema default, 0.
    private static func parseSourceRect(_ pic: XMLElement) throws -> PictureSourceRect? {
        guard let srcRect = try pic.nodes(
            forXPath: "./*[local-name()='blipFill']/*[local-name()='srcRect']"
        ).first as? XMLElement else { return nil }
        func edge(_ name: String) -> Int {
            srcRect.attribute(forName: name)?.stringValue.flatMap(parsePercentage) ?? 0
        }
        return PictureSourceRect(left: edge("l"), top: edge("t"), right: edge("r"), bottom: edge("b"))
    }

    /// An `ST_Percentage` value in thousandths of a percent. Accepts both
    /// forms the schemas allow: the transitional integer (`"52941"`) and the
    /// strict percent string, a plain decimal followed by `%` (`"52.941%"`,
    /// rounded to the nearest thousandth). Returns nil for anything else —
    /// exponent notation (`"1e2%"`) included — and for values outside the
    /// 32-bit range `xsd:int` allows.
    static func parsePercentage(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let value: Double
        if trimmed.hasSuffix("%") {
            let number = trimmed.dropLast()
            guard number.range(of: #"^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
                  let percent = Double(number), percent.isFinite else { return nil }
            value = (percent * 1000).rounded()
        } else {
            guard let integer = Int(trimmed) else { return nil }
            value = Double(integer)
        }
        guard value >= Double(Int32.min), value <= Double(Int32.max) else { return nil }
        return Int(value)
    }

    // MARK: - Graphic Frame (Table)

    /// 只有表格（`a:graphicData/a:tbl`）讀成 typed `.graphicFrame`；圖表、
    /// SmartArt、OLE 物件等其他 graphicFrame 沒有 typed 模型，讀成 `.raw`
    /// 原樣保存（PsychQuant/pptx-swift#15）。以前它們被讀成 `table == nil` 的
    /// typed 值，寫出時 `serializeGraphicFrame` 直接略過——圖表在存檔後靜默消失。
    /// 這些 graphicFrame 都靠 relationship 指向另一個 part（`c:chart r:id`、
    /// `dgm:relIds r:dm…`、`p:oleObj r:id`）；改走 `.raw` 之後，那些 relationship
    /// 與 part 隨元素一起保留、存檔時原樣寫回（#16），帶不走的才拒絕存檔，
    /// 不會被默默刪除。
    private static func parseGraphicFrameElement(_ element: XMLElement) throws -> SlideElement {
        let tables = try element.nodes(
            forXPath: "./*[local-name()='graphic']/*[local-name()='graphicData']/*[local-name()='tbl']")
        guard !tables.isEmpty else { return .raw(try parseRawSlideElement(element)) }
        return .graphicFrame(try parseGraphicFrame(element))
    }

    private static func parseGraphicFrame(_ element: XMLElement) throws -> GraphicFrame {
        var frame = GraphicFrame()

        if let cNvPr = try element.nodes(forXPath: ".//*[local-name()='cNvPr']").first as? XMLElement {
            frame.id = Int(cNvPr.attribute(forName: "id")?.stringValue ?? "0") ?? 0
            frame.name = cNvPr.attribute(forName: "name")?.stringValue ?? ""
        }

        // Position and size from xfrm (`p:xfrm`, same `a:CT_Transform2D` type
        // as a shape's `a:xfrm` — see the doc comment on `GraphicFrame.rotation`)
        if let xfrm = try element.nodes(forXPath: ".//*[local-name()='xfrm']").first as? XMLElement {
            if let off = try xfrm.nodes(forXPath: "*[local-name()='off']").first as? XMLElement {
                frame.position.x = Int(off.attribute(forName: "x")?.stringValue ?? "0") ?? 0
                frame.position.y = Int(off.attribute(forName: "y")?.stringValue ?? "0") ?? 0
            }
            if let ext = try xfrm.nodes(forXPath: "*[local-name()='ext']").first as? XMLElement {
                frame.size.width = Int(ext.attribute(forName: "cx")?.stringValue ?? "0") ?? 0
                frame.size.height = Int(ext.attribute(forName: "cy")?.stringValue ?? "0") ?? 0
            }
            frame.rotation = Int(xfrm.attribute(forName: "rot")?.stringValue ?? "0") ?? 0
            frame.flipHorizontal = parseXSDBoolean(xfrm.attribute(forName: "flipH")?.stringValue)
            frame.flipVertical = parseXSDBoolean(xfrm.attribute(forName: "flipV")?.stringValue)
        }

        // Table
        if let tbl = try element.nodes(forXPath: ".//*[local-name()='tbl']").first as? XMLElement {
            frame.table = try parseTable(tbl)
        }

        return frame
    }

    // MARK: - Table

    /// `a:tbl`（`CT_Table`：`tblPr?`、`tblGrid`、`tr*`）。合併資訊（`a:tc` 的
    /// `gridSpan`／`rowSpan`／`hMerge`／`vMerge`）與 `id` 讀成 typed 欄位；沒有 typed
    /// 模型的 `a:tblPr`、`a:tcPr`，以及 `a:gridCol`／`a:tr`／`a:tc` 的 `a:extLst`
    /// 原樣保存（self-contained，同 `p:style` 的機制，PsychQuant/pptx-swift#11／
    /// #12／#17）。
    private static func parseTable(_ tbl: XMLElement) throws -> DrawingTable {
        var table = DrawingTable()

        if let tblPr = elementChildren(of: tbl).first(where: { $0.localName == "tblPr" }) {
            table.tblPrXML = nonEmptyPropertiesXML(tblPr)
        }

        // Grid columns
        let gridCols = try tbl.nodes(forXPath: "*[local-name()='tblGrid']/*[local-name()='gridCol']")
        for col in gridCols {
            guard let colElement = col as? XMLElement else { continue }
            let width = Int(colElement.attribute(forName: "w")?.stringValue ?? "0") ?? 0
            table.columns.append(TableColumn(width: width, extLstXML: extensionListXML(in: colElement)))
        }

        // Rows
        let rows = try tbl.nodes(forXPath: "*[local-name()='tr']")
        for row in rows {
            guard let rowElement = row as? XMLElement else { continue }
            let height = Int(rowElement.attribute(forName: "h")?.stringValue ?? "0") ?? 0
            var tableRow = TableRow(height: height, extLstXML: extensionListXML(in: rowElement))

            let cells = try rowElement.nodes(forXPath: "*[local-name()='tc']")
            for cell in cells {
                guard let cellElement = cell as? XMLElement else { continue }
                var tableCell = TableCell()

                if let txBody = try cellElement.nodes(forXPath: "*[local-name()='txBody']").first as? XMLElement {
                    tableCell.textBody = try parseTextBody(txBody)
                }

                // 合併資訊（#17）：`gridSpan`／`rowSpan` 是 `xsd:int`（預設 1），
                // `hMerge`／`vMerge` 是 `xsd:boolean`（預設 false，"1" 與 "true"
                // 都合法）。
                tableCell.gridSpan = Int(cellElement.attribute(forName: "gridSpan")?.stringValue ?? "") ?? 1
                tableCell.rowSpan = Int(cellElement.attribute(forName: "rowSpan")?.stringValue ?? "") ?? 1
                tableCell.horizontalMerge = parseXSDBoolean(cellElement.attribute(forName: "hMerge")?.stringValue)
                tableCell.verticalMerge = parseXSDBoolean(cellElement.attribute(forName: "vMerge")?.stringValue)
                tableCell.cellId = cellElement.attribute(forName: "id")?.stringValue

                if let tcPr = elementChildren(of: cellElement).first(where: { $0.localName == "tcPr" }) {
                    tableCell.tcPrXML = nonEmptyPropertiesXML(tcPr)
                }
                tableCell.extLstXML = extensionListXML(in: cellElement)

                tableRow.cells.append(tableCell)
            }

            table.rows.append(tableRow)
        }

        return table
    }

    /// `a:tblPr`／`a:tcPr` 的原樣 XML；沒有屬性也沒有子元素的空標籤回傳 `nil`
    /// （與「沒有這個元素」同義，writer 兩種情況都寫空標籤，見
    /// `DrawingTable.tblPrXML`／`TableCell.tcPrXML`）。
    private static func nonEmptyPropertiesXML(_ element: XMLElement) -> String? {
        guard !(element.attributes ?? []).isEmpty || !elementChildren(of: element).isEmpty else { return nil }
        return selfContainedXMLString(for: element)
    }

    /// `parent` 的直接子元素 `a:extLst` 的原樣 XML，沒有則為 `nil`。
    private static func extensionListXML(in parent: XMLElement) -> String? {
        elementChildren(of: parent).first(where: { $0.localName == "extLst" }).map(selfContainedXMLString(for:))
    }

    // MARK: - Group Shape

    private static func parseGroupShape(_ element: XMLElement, relationships: [Rel]) throws -> GroupShape {
        var group = GroupShape()

        if let cNvPr = try element.nodes(forXPath: ".//*[local-name()='cNvPr']").first as? XMLElement {
            group.id = Int(cNvPr.attribute(forName: "id")?.stringValue ?? "0") ?? 0
            group.name = cNvPr.attribute(forName: "name")?.stringValue ?? ""
        }

        if let grpSpPr = try element.nodes(forXPath: "./*[local-name()='grpSpPr']").first as? XMLElement {
            if let xfrm = try grpSpPr.nodes(forXPath: "*[local-name()='xfrm']").first as? XMLElement {
                if let off = try xfrm.nodes(forXPath: "*[local-name()='off']").first as? XMLElement {
                    group.position.x = Int(off.attribute(forName: "x")?.stringValue ?? "0") ?? 0
                    group.position.y = Int(off.attribute(forName: "y")?.stringValue ?? "0") ?? 0
                }
                if let ext = try xfrm.nodes(forXPath: "*[local-name()='ext']").first as? XMLElement {
                    group.size.width = Int(ext.attribute(forName: "cx")?.stringValue ?? "0") ?? 0
                    group.size.height = Int(ext.attribute(forName: "cy")?.stringValue ?? "0") ?? 0
                }
                // 子座標系（a:chOff / a:chExt）：不存在時視同無縮放，等於群組自己的 off/ext
                // （與 GroupShape.init 未指定時的預設一致）。
                if let chOff = try xfrm.nodes(forXPath: "*[local-name()='chOff']").first as? XMLElement {
                    group.childOffset.x = Int(chOff.attribute(forName: "x")?.stringValue ?? "0") ?? 0
                    group.childOffset.y = Int(chOff.attribute(forName: "y")?.stringValue ?? "0") ?? 0
                } else {
                    group.childOffset = group.position
                }
                if let chExt = try xfrm.nodes(forXPath: "*[local-name()='chExt']").first as? XMLElement {
                    group.childExtent.width = Int(chExt.attribute(forName: "cx")?.stringValue ?? "0") ?? 0
                    group.childExtent.height = Int(chExt.attribute(forName: "cy")?.stringValue ?? "0") ?? 0
                } else {
                    group.childExtent = group.size
                }
                group.rotation = Int(xfrm.attribute(forName: "rot")?.stringValue ?? "0") ?? 0
                group.flipHorizontal = parseXSDBoolean(xfrm.attribute(forName: "flipH")?.stringValue)
                group.flipVertical = parseXSDBoolean(xfrm.attribute(forName: "flipV")?.stringValue)
            }

            // CT_GroupShapeProperties: xfrm?, EG_FillProperties?,
            // EG_EffectProperties?, scene3d?, extLst? — a smaller, different
            // sequence than CT_ShapeProperties (no geometry choice, no ln, no
            // sp3d). The fill goes through the same typed-or-raw parse as a
            // shape's (`parseFill`); the rest have no typed model and round
            // trip as raw XML (#12).
            group.fill = parseFill(in: grpSpPr)
            group.blackWhiteMode = grpSpPr.attribute(forName: "bwMode")?.stringValue
            for localName in ["effectLst", "effectDag"] {
                if let el = try grpSpPr.nodes(forXPath: "*[local-name()='\(localName)']").first as? XMLElement {
                    group.effectXML = selfContainedXMLString(for: el)
                    break
                }
            }
            if let el = try grpSpPr.nodes(forXPath: "*[local-name()='scene3d']").first as? XMLElement {
                group.scene3dXML = selfContainedXMLString(for: el)
            }
            if let el = try grpSpPr.nodes(forXPath: "*[local-name()='extLst']").first as? XMLElement {
                group.extLstXML = selfContainedXMLString(for: el)
            }
        }

        // Parse child elements
        for child in element.children ?? [] {
            guard let childElement = child as? XMLElement else { continue }
            let localName = childElement.localName ?? childElement.name ?? ""
            switch localName {
            case "sp":
                group.elements.append(.shape(try parseShape(childElement)))
            case "pic":
                group.elements.append(.picture(try parsePicture(childElement, relationships: relationships)))
            case "graphicFrame":
                group.elements.append(try parseGraphicFrameElement(childElement))
            case "grpSp":
                group.elements.append(.group(try parseGroupShape(childElement, relationships: relationships)))
            case "cxnSp":
                group.elements.append(.connector(try parseConnector(childElement)))
            case "nvGrpSpPr", "grpSpPr":
                // 群組自己的結構性子元素，不是內容——理由同 parseShapeTree
                // 的同名 case（PsychQuant/pptx-swift#9）。
                break
            default:
                group.elements.append(.raw(try parseRawSlideElement(childElement)))
            }
        }

        return group
    }

    // MARK: - Shape Properties

    /// `CT_ShapeProperties`（`p:spPr`）。`geometry`／`fill` 是 schema 的 choice
    /// group，各自讀成單一值（typed 或原樣）；`outline` 保留原始 `<a:ln>`（見
    /// `ShapeOutline`）；`effectXML`／`scene3dXML`／`sp3dXML`／`extLstXML` 沒有 typed
    /// 模型，原樣保存（self-contained，同 `p:style` 的機制，PsychQuant/pptx-swift
    /// #11／#12）。
    private static func parseShapeProperties(
        _ spPr: XMLElement,
        position: inout Position,
        size: inout Size,
        rotation: inout Int,
        flipHorizontal: inout Bool,
        flipVertical: inout Bool,
        fill: inout ShapeFill?,
        outline: inout ShapeOutline?,
        geometry: inout GeometryDefinition,
        effectXML: inout String?,
        scene3dXML: inout String?,
        sp3dXML: inout String?,
        extLstXML: inout String?,
        blackWhiteMode: inout String?
    ) {
        blackWhiteMode = spPr.attribute(forName: "bwMode")?.stringValue

        // Position and size
        if let xfrm = try? spPr.nodes(forXPath: "*[local-name()='xfrm']").first as? XMLElement {
            let transform = parseTransform(xfrm)
            position = transform.position
            size = transform.size
            rotation = transform.rotation
            flipHorizontal = transform.flipHorizontal
            flipVertical = transform.flipVertical
        }

        // Geometry — EG_Geometry: prstGeom | custGeom (schema choice).
        // A preset is fully captured by its `prst` string plus the `avLst`
        // guides, kept as-is even when `prst` is not a `ShapeGeometry` case
        // (review M1: writing `prst="unknown"` made the shape invalid).
        if let prstGeom = try? spPr.nodes(forXPath: "*[local-name()='prstGeom']").first as? XMLElement {
            let prst = prstGeom.attribute(forName: "prst")?.stringValue ?? ShapeGeometry.rect.rawValue
            geometry = .preset(prst, adjustments: parseGeometryAdjustments(prstGeom))
        } else if let custGeom = try? spPr.nodes(forXPath: "*[local-name()='custGeom']").first as? XMLElement {
            geometry = .custom(selfContainedXMLString(for: custGeom))
        }

        fill = parseFill(in: spPr)
        outline = parseOutline(in: spPr)

        // EG_EffectProperties: effectLst | effectDag (schema choice), #12.
        for localName in ["effectLst", "effectDag"] {
            if let el = try? spPr.nodes(forXPath: "*[local-name()='\(localName)']").first as? XMLElement {
                effectXML = selfContainedXMLString(for: el)
                break
            }
        }
        // scene3d／sp3d／extLst: each independently optional, not a choice group.
        if let el = try? spPr.nodes(forXPath: "*[local-name()='scene3d']").first as? XMLElement {
            scene3dXML = selfContainedXMLString(for: el)
        }
        if let el = try? spPr.nodes(forXPath: "*[local-name()='sp3d']").first as? XMLElement {
            sp3dXML = selfContainedXMLString(for: el)
        }
        if let el = try? spPr.nodes(forXPath: "*[local-name()='extLst']").first as? XMLElement {
            extLstXML = selfContainedXMLString(for: el)
        }
    }

    /// An `a:xfrm` (`CT_Transform2D`) as model values.
    private static func parseTransform(_ xfrm: XMLElement) -> Transform {
        var transform = Transform()
        if let off = try? xfrm.nodes(forXPath: "*[local-name()='off']").first as? XMLElement {
            transform.position.x = Int(off.attribute(forName: "x")?.stringValue ?? "0") ?? 0
            transform.position.y = Int(off.attribute(forName: "y")?.stringValue ?? "0") ?? 0
        }
        if let ext = try? xfrm.nodes(forXPath: "*[local-name()='ext']").first as? XMLElement {
            transform.size.width = Int(ext.attribute(forName: "cx")?.stringValue ?? "0") ?? 0
            transform.size.height = Int(ext.attribute(forName: "cy")?.stringValue ?? "0") ?? 0
        }
        // rot／flipH／flipV (ECMA-376 Part 1 §20.1.7.6, CT_Transform2D):
        // attributes of the xfrm element itself, not child elements.
        // `rot` is accepted as-is (ST_Angle is an unrestricted xsd:int);
        // out-of-canonical-range values are only normalized on write.
        transform.rotation = Int(xfrm.attribute(forName: "rot")?.stringValue ?? "0") ?? 0
        transform.flipHorizontal = parseXSDBoolean(xfrm.attribute(forName: "flipH")?.stringValue)
        transform.flipVertical = parseXSDBoolean(xfrm.attribute(forName: "flipV")?.stringValue)
        return transform
    }

    /// The transform of a `p:sp`／`p:pic` that has no `a:xfrm` of its own: what
    /// its placeholder inherits (`PlaceholderTransforms`), or zeros marked
    /// `.missing`. Nil for an element that has one.
    private static func unownedTransform(
        of element: XMLElement, placeholders: PlaceholderTransforms?
    ) -> UnownedTransform? {
        let own = (try? element.nodes(forXPath: "./*[local-name()='spPr']/*[local-name()='xfrm']"))?.first
        guard own == nil else { return nil }
        guard let inherited = placeholders?.inheritedTransform(for: element) else {
            return UnownedTransform(source: .missing, transform: Transform())
        }
        return UnownedTransform(source: .inherited, transform: parseTransform(inherited))
    }

    /// `a:prstGeom/a:avLst/a:gd`（`CT_GeomGuide`：`name`、`fmla`）。缺任一屬性的
    /// `gd` 不合 schema，略過。
    private static func parseGeometryAdjustments(_ prstGeom: XMLElement) -> [GeometryAdjustment] {
        let guides = (try? prstGeom.nodes(forXPath: "*[local-name()='avLst']/*[local-name()='gd']")) ?? []
        return guides.compactMap { node in
            guard let gd = node as? XMLElement,
                  let name = gd.attribute(forName: "name")?.stringValue,
                  let formula = gd.attribute(forName: "fmla")?.stringValue else { return nil }
            return GeometryAdjustment(name: name, formula: formula)
        }
    }

    /// `EG_FillProperties` 的 local name（schema choice group 的全部選項）。
    static let fillLocalNames: Set<String> = ["noFill", "solidFill", "gradFill", "blipFill", "pattFill", "grpFill"]

    /// `parent`（`spPr`／`grpSpPr`）的填色。typed 值只在它能**完整**重現原始
    /// XML 時使用：沒有屬性、沒有子元素的 `<a:noFill/>`；只含一個顏色、該顏色
    /// 只有 `val` 屬性且沒有子元素（沒有 `lumMod`／`alpha`／`shade` 等色彩變換）
    /// 的 `srgbClr`／`schemeClr` 實心填色。其餘一律 `.raw`——系統色
    /// （`sysClr`）、預設色（`prstClr`）、`hslClr`、`scrgbClr`、帶色彩變換的
    /// 顏色、漸層、圖片、圖樣、`grpFill`（PsychQuant/pptx-swift#12 審查 H1：以前
    /// 這些不是被 typed 值吞掉變換，就是整段消失，讓 `p:style` 的主題填色頂上來）。
    static func parseFill(in parent: XMLElement) -> ShapeFill? {
        guard let element = elementChildren(of: parent).first(where: { fillLocalNames.contains($0.localName ?? "") })
        else { return nil }
        let raw = ShapeFill.raw(selfContainedXMLString(for: element))
        guard (element.attributes ?? []).isEmpty else { return raw }
        let children = elementChildren(of: element)
        switch element.localName {
        case "noFill":
            return children.isEmpty ? .noFill : raw
        case "solidFill":
            guard children.count == 1, let color = children.first,
                  elementChildren(of: color).isEmpty,
                  let attributes = color.attributes, attributes.count == 1,
                  attributes[0].name == "val", let value = attributes[0].stringValue else { return raw }
            switch color.localName {
            case "srgbClr": return .solid(color: value)
            case "schemeClr": return .schemeColor(name: value)
            default: return raw
            }
        default:
            return raw
        }
    }

    /// `<a:ln>`：typed 欄位加上原始 XML（見 `ShapeOutline`）。
    private static func parseOutline(in spPr: XMLElement) -> ShapeOutline? {
        guard let ln = elementChildren(of: spPr).first(where: { $0.localName == "ln" }) else { return nil }
        var outline = ShapeOutline()
        outline.width = Int(ln.attribute(forName: "w")?.stringValue ?? "")
        let lnChildren = elementChildren(of: ln)
        // 線色與填色同一個原則：只有 typed 值能完整重現時才給（單一、沒有色彩
        // 變換的 `srgbClr` 實心線）。帶 `alpha`／`lumMod` 等變換的線色若也回報
        // `val`，呼叫端把它設成同一個值想得到不透明色時，會因為「與讀檔時相同」
        // 被視為沒改，變換仍然保留（#12 審查 R2 L-1）。
        if case .solid(let color)? = parseFill(in: ln) {
            outline.color = color
        }
        // 線條端點（`a:headEnd`／`a:tailEnd`）：任何 `a:ln` 上 schema 都允許，
        // 最常見於連接線（`p:cxnSp`）表示箭頭方向（PsychQuant/pptx-swift#9）。
        func lineEnd(_ localName: String) -> LineEndStyle? {
            guard let el = lnChildren.first(where: { $0.localName == localName }) else { return nil }
            let type = el.attribute(forName: "type")?.stringValue
            let width = el.attribute(forName: "w")?.stringValue
            let length = el.attribute(forName: "len")?.stringValue
            guard type != nil || width != nil || length != nil else { return nil }
            return LineEndStyle(type: type, width: width, length: length)
        }
        outline.headEnd = lineEnd("headEnd")
        outline.tailEnd = lineEnd("tailEnd")
        outline.source = ShapeOutline.Source(
            xml: selfContainedXMLString(for: ln),
            color: outline.color, width: outline.width,
            headEnd: outline.headEnd, tailEnd: outline.tailEnd)
        return outline
    }

    private static func elementChildren(of element: XMLElement) -> [XMLElement] {
        (element.children ?? []).compactMap { $0 as? XMLElement }
    }

    // MARK: - Connector

    /// `p:cxnSp`（PsychQuant/pptx-swift#9）：`spPr` 是與 `p:sp`／`p:pic` 完全
    /// 相同的 complex type，因此重用 `parseShapeProperties`；連接線特有的只有
    /// `p:cNvCxnSpPr` 底下可能的 `a:stCxn`／`a:endCxn`。
    private static func parseConnector(_ element: XMLElement) throws -> Connector {
        var connector = Connector()

        if let cNvPr = try element.nodes(forXPath: ".//*[local-name()='cNvPr']").first as? XMLElement {
            connector.id = Int(cNvPr.attribute(forName: "id")?.stringValue ?? "0") ?? 0
            connector.name = cNvPr.attribute(forName: "name")?.stringValue ?? ""
        }

        if let cNvCxnSpPr = try element.nodes(
            forXPath: "./*[local-name()='nvCxnSpPr']/*[local-name()='cNvCxnSpPr']"
        ).first as? XMLElement {
            func connection(_ localName: String) -> ConnectionSite? {
                guard let el = try? cNvCxnSpPr.nodes(forXPath: "*[local-name()='\(localName)']").first as? XMLElement,
                      let shapeId = Int(el.attribute(forName: "id")?.stringValue ?? ""),
                      let idx = Int(el.attribute(forName: "idx")?.stringValue ?? "") else { return nil }
                return ConnectionSite(shapeId: shapeId, index: idx)
            }
            connector.startConnection = connection("stCxn")
            connector.endConnection = connection("endCxn")
        }

        if let spPr = try element.nodes(forXPath: "./*[local-name()='spPr']").first as? XMLElement {
            parseShapeProperties(spPr, position: &connector.position, size: &connector.size,
                               rotation: &connector.rotation, flipHorizontal: &connector.flipHorizontal, flipVertical: &connector.flipVertical,
                               fill: &connector.fill, outline: &connector.outline, geometry: &connector.geometryDefinition,
                               effectXML: &connector.effectXML, scene3dXML: &connector.scene3dXML,
                               sp3dXML: &connector.sp3dXML, extLstXML: &connector.extLstXML,
                               blackWhiteMode: &connector.blackWhiteMode)
        }

        // Theme style reference (p:style — PsychQuant/pptx-swift#11), kept
        // verbatim; see `Connector.styleXML`'s doc comment for why. `shapes.pptx`'s
        // three connectors get their line color *only* from this.
        if let style = try element.nodes(forXPath: "./*[local-name()='style']").first as? XMLElement {
            connector.styleXML = selfContainedXMLString(for: style)
        }

        return connector
    }

    // MARK: - Raw (unmodeled) elements

    /// An element `parseShapeTree`／`parseGroupShape` does not recognize
    /// (`mc:AlternateContent`, `p:contentPart`, or anything future): captures
    /// its exact original XML self-contained (see `RawSlideElement.xml`), every
    /// `cNvPr/@id` in its subtree, and whether it references any relationship
    /// (PsychQuant/pptx-swift#9). The relationships themselves are recorded
    /// per slide, see `preservedRelationships(ofSlide:…)` (#16).
    private static func parseRawSlideElement(_ element: XMLElement) throws -> RawSlideElement {
        let localName = element.localName ?? element.name ?? "unknown"

        // 同一個 id 只列一次：mc:AlternateContent 的 Choice 與 Fallback 常宣告同一個
        // cNvPr id（#12 審查 R3 L-1'）。
        var seenIds = Set<Int>()
        let ids = try element.nodes(forXPath: ".//*[local-name()='cNvPr']/@id")
            .compactMap { $0.stringValue }
            .compactMap { Int($0) }
            .filter { seenIds.insert($0).inserted }

        // Foundation 的 XPath 在 attribute node 上不可靠地支援
        // namespace-uri()（PackageInspector.relationshipReferences 的既有
        // 註解），所以撈全部屬性後在 Swift 端核對 .uri，不靠 XPath 判斷命名空間
        // （跟 #5／#7 既有的偵測手法一致）。
        let allAttrs = (try? element.nodes(forXPath: "(@* | .//@*)")) ?? []
        let referencesRelationship = allAttrs.contains { $0.uri == nsR }

        return RawSlideElement(
            localName: localName,
            xml: selfContainedXMLString(for: element),
            elementIds: ids,
            referencesRelationship: referencesRelationship
        )
    }

    /// `element.xmlString`, but with every namespace binding inherited from
    /// an ancestor (not locally re-declared on `element` itself) re-declared
    /// as an `xmlns:`／`xmlns` attribute on the fragment's own root —
    /// `XMLElement.xmlString` on a node detached from its parsed document
    /// does not re-declare a namespace the node only inherited (verified
    /// empirically against Foundation's actual behavior, not documented), so
    /// `<mc:AlternateContent>` copied out of a `<p:spTree xmlns:mc="...">`
    /// would otherwise silently lose the binding that makes its own `mc:`
    /// tag names resolvable once it is spliced into a different XML document
    /// (PsychQuant/pptx-swift#9).
    ///
    /// Declares **every** inherited binding unconditionally, rather than
    /// first scanning the serialized text for which prefixes look "used":
    /// a round 1 Codex review caught two real gaps in that scan-first
    /// design — it cannot see a prefix that appears only inside an
    /// `mc:Choice`／`mc:AlternateContent`'s `Requires` (or `mc:Ignorable`)
    /// attribute *value* (a space-separated list of prefixes, not an
    /// element／attribute name the scan would match), and it silently
    /// dropped the unprefixed default namespace entirely. Declaring
    /// everything inherited — an extra, unused `xmlns:` binding is
    /// harmless, valid XML — closes both without trying to enumerate every
    /// place OOXML can spell a namespace dependency.
    static func selfContainedXMLString(for element: XMLElement) -> String {
        var raw = BlankText.restored(inXML: element.xmlString)

        // Every ancestor's locally-declared namespaces, outermost first so a
        // closer (later) re-declaration of the same prefix overrides it —
        // this is the effective in-scope binding at `element`'s position,
        // reconstructed by hand because `XMLElement.resolveNamespace(forName:)`
        // does not reliably walk the ancestor chain (verified empirically).
        // `""` is the dictionary key for the unprefixed default namespace.
        var chain: [XMLElement] = []
        var current: XMLNode? = element
        while let el = current as? XMLElement {
            chain.append(el)
            current = el.parent
        }
        var inScope: [String: String] = [:]
        for el in chain.reversed() {
            for ns in el.namespaces ?? [] {
                guard let uri = ns.stringValue else { continue }
                inScope[ns.name ?? ""] = uri
            }
        }
        guard !inScope.isEmpty else { return raw }

        // Only what `element` does not already declare locally on itself —
        // checked against `element.namespaces` (this node's own local
        // declarations), never against whether the *serialized text*
        // contains a matching substring anywhere: a round 1 Codex review
        // caught that a whole-fragment text search is fooled by a *different*
        // scope re-declaring the same prefix to a different URI deeper in
        // the subtree (valid, ordinary XML nesting) — that inner
        // re-declaration would wrongly suppress the outer one this root
        // actually needs.
        let rootLocallyDeclared = Set((element.namespaces ?? []).map { $0.name ?? "" })
        let declarations = inScope
            .filter { !rootLocallyDeclared.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { prefix, uri -> String in
                let escapedURI = escapeXMLAttributeValue(uri)
                return prefix.isEmpty ? "xmlns=\"\(escapedURI)\"" : "xmlns:\(prefix)=\"\(escapedURI)\""
            }
        guard !declarations.isEmpty,
              // OOXML element/attribute names are always simple ASCII
              // identifiers in practice (the schemas define them that way);
              // this does not accept the full XML Name production (Unicode
              // letters, combining marks, …) for an adversarial root tag —
              // an accepted, documented boundary, not a silent gap.
              let tagNameRange = raw.range(of: #"^<[A-Za-z_][\w:.\-]*"#, options: .regularExpression) else { return raw }
        raw.insert(contentsOf: " " + declarations.joined(separator: " "), at: tagNameRange.upperBound)
        return raw
    }

    /// Full XML attribute-value escaping (`&`, `<`, `"`) for a namespace URI
    /// being written into a synthesized `xmlns:*="..."` attribute — a round 1
    /// Codex review caught that escaping only `"` leaves a URI containing a
    /// literal `&` (uncommon but valid, e.g. a query-string-bearing extension
    /// namespace) producing malformed output once re-serialized.
    private static func escapeXMLAttributeValue(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Text Body

    private static func parseTextBody(_ txBody: XMLElement) throws -> TextBody {
        var textBody = TextBody()

        // Body properties
        if let bodyPr = try txBody.nodes(forXPath: "*[local-name()='bodyPr']").first as? XMLElement {
            textBody.bodyProperties.wrap = bodyPr.attribute(forName: "wrap")?.stringValue
            textBody.bodyProperties.anchor = bodyPr.attribute(forName: "anchor")?.stringValue
            let inset: (String) -> Int? = { name in
                bodyPr.attribute(forName: name)?.stringValue.flatMap { Int($0) }
            }
            let margins = TextMargins(top: inset("tIns"), bottom: inset("bIns"),
                                      left: inset("lIns"), right: inset("rIns"))
            if margins.top != nil || margins.bottom != nil || margins.left != nil || margins.right != nil {
                textBody.bodyProperties.margins = margins
            }
            if try !bodyPr.nodes(forXPath: "*[local-name()='normAutofit']").isEmpty {
                textBody.bodyProperties.autoFit = .shrinkText
            } else if try !bodyPr.nodes(forXPath: "*[local-name()='noAutofit']").isEmpty {
                textBody.bodyProperties.autoFit = .noAutoFit
            }
        }

        // Paragraphs
        let paragraphs = try txBody.nodes(forXPath: "*[local-name()='p']")
        for paraNode in paragraphs {
            guard let paraElement = paraNode as? XMLElement else { continue }
            let paragraph = try parseParagraph(paraElement)
            textBody.paragraphs.append(paragraph)
        }

        return textBody
    }

    private static func parseParagraph(_ element: XMLElement) throws -> TextParagraph {
        var paragraph = TextParagraph()

        // Paragraph properties
        if let pPr = try element.nodes(forXPath: "*[local-name()='pPr']").first as? XMLElement {
            paragraph.properties.alignment = TextAlignment(rawValue: pPr.attribute(forName: "algn")?.stringValue ?? "")
            paragraph.properties.level = Int(pPr.attribute(forName: "lvl")?.stringValue ?? "")

            // Bullet
            if let buChar = try pPr.nodes(forXPath: "*[local-name()='buChar']").first as? XMLElement {
                let char = buChar.attribute(forName: "char")?.stringValue ?? "•"
                let font = (try? pPr.nodes(forXPath: "*[local-name()='buFont']").first as? XMLElement)?
                    .attribute(forName: "typeface")?.stringValue
                paragraph.bullet = .character(char: char, font: font)
            } else if let buAutoNum = try pPr.nodes(forXPath: "*[local-name()='buAutoNum']").first as? XMLElement {
                let type = buAutoNum.attribute(forName: "type")?.stringValue ?? "arabicPeriod"
                let startAt = Int(buAutoNum.attribute(forName: "startAt")?.stringValue ?? "")
                paragraph.bullet = .autoNumbered(type: type, startAt: startAt)
            } else if (try? pPr.nodes(forXPath: "*[local-name()='buNone']").first) != nil {
                paragraph.bullet = BulletStyle.none
            }
        }

        // Runs
        let runs = try element.nodes(forXPath: "*[local-name()='r']")
        for runNode in runs {
            guard let runElement = runNode as? XMLElement else { continue }
            let run = try parseRun(runElement)
            paragraph.runs.append(run)
        }

        return paragraph
    }

    private static func parseRun(_ element: XMLElement) throws -> TextRun {
        var run = TextRun(text: "")

        // Text
        if let t = try element.nodes(forXPath: "*[local-name()='t']").first {
            run.text = BlankText.restored(t.stringValue ?? "")
        }

        // Run properties
        if let rPr = try element.nodes(forXPath: "*[local-name()='rPr']").first as? XMLElement {
            run.properties.fontSize = Int(rPr.attribute(forName: "sz")?.stringValue ?? "")
            run.properties.bold = rPr.attribute(forName: "b")?.stringValue == "1"
            run.properties.italic = rPr.attribute(forName: "i")?.stringValue == "1"
            run.properties.underline = rPr.attribute(forName: "u")?.stringValue
            run.properties.strikethrough = rPr.attribute(forName: "strike")?.stringValue
            run.properties.language = rPr.attribute(forName: "lang")?.stringValue

            // Color
            if let srgb = try rPr.nodes(forXPath: "*[local-name()='solidFill']/*[local-name()='srgbClr']").first as? XMLElement {
                run.properties.color = srgb.attribute(forName: "val")?.stringValue
            } else if let scheme = try rPr.nodes(forXPath: "*[local-name()='solidFill']/*[local-name()='schemeClr']").first as? XMLElement {
                run.properties.schemeColor = scheme.attribute(forName: "val")?.stringValue
            }

            // Font
            if let latin = try rPr.nodes(forXPath: "*[local-name()='latin']").first as? XMLElement {
                run.properties.fontName = latin.attribute(forName: "typeface")?.stringValue
            }
            if let eastAsian = try rPr.nodes(forXPath: "*[local-name()='ea']").first as? XMLElement {
                run.properties.eastAsianFontName = eastAsian.attribute(forName: "typeface")?.stringValue
            }
        }

        return run
    }

    // MARK: - Notes

    /// The speaker notes: the text of the notes page's body placeholder, one
    /// line per paragraph, a line break (`a:br`) counted as a new line too.
    /// Nil when it holds no text.
    ///
    /// A notes page also carries the slide image and may carry a header, a
    /// footer, a date and a page number; those are not notes. A page without a
    /// body placeholder (some producers omit it) gives the text of every shape
    /// that is not one of them.
    private static func parseNotes(from xml: XMLDocument) throws -> String? {
        // A body with an equation is in `mc:AlternateContent`, whose `mc:Fallback`
        // repeats it for programs that cannot show one.
        let pageFurniture: Set<String> = ["sldImg", "hdr", "ftr", "dt", "sldNum"]
        let shapes = try xml.nodes(forXPath: "//*[local-name()='sp'][not(ancestor::*[local-name()='Fallback'])]").compactMap { node -> (type: String?, shape: XMLNode) in
            let placeholder = try node.nodes(forXPath: "*[local-name()='nvSpPr']/*[local-name()='nvPr']/*[local-name()='ph']")
                .first as? XMLElement
            // `type` is optional and defaults to `obj`; nil here means "not a placeholder".
            return (placeholder.map { $0.attribute(forName: "type")?.stringValue ?? "obj" }, node)
        }
        let bodies = shapes.filter { $0.type == "body" }
        let sources = bodies.isEmpty ? shapes.filter { !pageFurniture.contains($0.type ?? "") } : bodies

        var lines: [String] = []
        for source in sources {
            for paragraph in try source.shape.nodes(forXPath: "*[local-name()='txBody']/*[local-name()='p']") {
                var text = ""
                for child in paragraph.children ?? [] {
                    switch child.localName {
                    case "br":
                        text += "\n"
                    case "r", "fld":
                        for t in try child.nodes(forXPath: "*[local-name()='t']") {
                            text += BlankText.restored(t.stringValue ?? "")
                        }
                    default:
                        break
                    }
                }
                lines.append(text)
            }
        }
        return lines.allSatisfy(\.isEmpty) ? nil : lines.joined(separator: "\n")
    }

    // MARK: - Transition

    private static func parseTransition(_ element: XMLElement) -> SlideTransition {
        let speedStr = element.attribute(forName: "spd")?.stringValue ?? "med"
        let speed = TransitionSpeed(rawValue: speedStr) ?? .medium

        var type: TransitionType = .none
        for child in element.children ?? [] {
            guard let childElement = child as? XMLElement else { continue }
            let name = childElement.localName ?? childElement.name ?? ""
            type = TransitionType(rawValue: name) ?? .unknown
            break
        }

        return SlideTransition(type: type, speed: speed)
    }

    // MARK: - Slide Master

    private static func parseSlideMaster(from xml: XMLDocument, id: String) throws -> SlideMaster {
        var master = SlideMaster(id: id)

        // Parse placeholders from shape tree
        let phNodes = try xml.nodes(forXPath: "//*[local-name()='ph']")
        for phNode in phNodes {
            guard let phElement = phNode as? XMLElement else { continue }
            let typeStr = phElement.attribute(forName: "type")?.stringValue ?? "body"
            let placeholder = PlaceholderDef(
                type: PlaceholderType(rawValue: typeStr) ?? .unknown,
                index: Int(phElement.attribute(forName: "idx")?.stringValue ?? "")
            )
            master.placeholders.append(placeholder)
        }

        return master
    }

    // MARK: - Slide Layout

    private static func parseSlideLayout(from xml: XMLDocument, id: String) throws -> SlideLayout {
        var layout = SlideLayout(id: id)

        if let root = xml.rootElement() {
            layout.type = root.attribute(forName: "type")?.stringValue
        }

        if let cSld = try xml.nodes(forXPath: "//*[local-name()='cSld']").first as? XMLElement {
            layout.name = cSld.attribute(forName: "name")?.stringValue ?? ""
        }

        // Parse placeholders
        let phNodes = try xml.nodes(forXPath: "//*[local-name()='ph']")
        for phNode in phNodes {
            guard let phElement = phNode as? XMLElement else { continue }
            let typeStr = phElement.attribute(forName: "type")?.stringValue ?? "body"
            let placeholder = PlaceholderDef(
                type: PlaceholderType(rawValue: typeStr) ?? .unknown,
                index: Int(phElement.attribute(forName: "idx")?.stringValue ?? "")
            )
            layout.placeholders.append(placeholder)
        }

        return layout
    }

    // MARK: - Images

    /// `[Content_Types].xml`: `Override` entries keyed by lowercased,
    /// percent-decoded part name (`/ppt/media/image1.png`) and `Default`
    /// entries keyed by lowercased extension. Empty when the part is missing
    /// or unreadable — the declared types are only a hint for the writer.
    struct ContentTypes {
        var overrides: [String: String] = [:]
        var defaults: [String: String] = [:]

        func contentType(ofPart partName: String) -> String? {
            if let type = overrides[partName.lowercased()] { return type }
            let last = (partName as NSString).lastPathComponent
            guard let dot = last.lastIndex(of: ".") else { return nil }
            return defaults[String(last[last.index(after: dot)...]).lowercased()]
        }
    }

    static func parseContentTypes(in tempDir: URL) throws -> ContentTypes {
        var types = ContentTypes()
        let url = tempDir.appendingPathComponent("[Content_Types].xml")
        guard FileManager.default.fileExists(atPath: url.path),
              let xml = try? XMLDocument(data: Data(contentsOf: url)) else { return types }
        for node in (try? xml.nodes(forXPath: "//*[local-name()='Override']")) ?? [] {
            guard let element = node as? XMLElement,
                  let name = element.attribute(forName: "PartName")?.stringValue,
                  let type = element.attribute(forName: "ContentType")?.stringValue else { continue }
            types.overrides[(name.removingPercentEncoding ?? name).lowercased()] = type
        }
        for node in (try? xml.nodes(forXPath: "//*[local-name()='Default']")) ?? [] {
            guard let element = node as? XMLElement,
                  let ext = element.attribute(forName: "Extension")?.stringValue,
                  let type = element.attribute(forName: "ContentType")?.stringValue else { continue }
            types.defaults[ext.lowercased()] = type
        }
        return types
    }

    private static func extractImages(from tempDir: URL, contentTypes: ContentTypes) throws -> [MediaFile] {
        // 與 resolvedMediaFileName 共用同一個檢查：只收真正位於 ppt/media/ 的一般檔案
        // （lstat 判定，不跟隨 symlink；子目錄、FIFO 等一律略過且不開啟）
        guard let realMedia = realMediaDirectory(packageRoot: tempDir) else { return [] }
        let mediaDir = tempDir.appendingPathComponent("ppt/media")
        let files = try FileManager.default.contentsOfDirectory(at: mediaDir, includingPropertiesForKeys: nil)
            .filter { isRegularMediaFile(atPath: $0.path, realMediaDirectory: realMedia) }

        return try files.map { fileURL -> MediaFile in
            let data = try Data(contentsOf: fileURL)
            return MediaFile(
                id: fileURL.lastPathComponent,
                fileName: fileURL.lastPathComponent,
                data: data,
                packageContentType: contentTypes.contentType(ofPart: "/ppt/media/\(fileURL.lastPathComponent)")
            )
        }
    }

    // MARK: - Document Properties

    private static func parseCoreProperties(from xml: XMLDocument) throws -> PresentationProperties {
        var props = PresentationProperties()

        let titleNodes = try xml.nodes(forXPath: "//*[local-name()='title']")
        props.title = titleNodes.first?.stringValue

        let creatorNodes = try xml.nodes(forXPath: "//*[local-name()='creator']")
        props.creator = creatorNodes.first?.stringValue

        let subjectNodes = try xml.nodes(forXPath: "//*[local-name()='subject']")
        props.subject = subjectNodes.first?.stringValue

        let descNodes = try xml.nodes(forXPath: "//*[local-name()='description']")
        props.description = descNodes.first?.stringValue

        let keywordNodes = try xml.nodes(forXPath: "//*[local-name()='keywords']")
        props.keywords = keywordNodes.first?.stringValue

        let lastModNodes = try xml.nodes(forXPath: "//*[local-name()='lastModifiedBy']")
        props.lastModifiedBy = lastModNodes.first?.stringValue

        return props
    }
}
