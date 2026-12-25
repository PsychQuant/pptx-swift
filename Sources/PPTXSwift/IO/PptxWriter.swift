import Foundation
import ZIPFoundation
import OOXMLSwift

/// PPTX 檔案寫入器
public struct PptxWriter {

    /// 將 Presentation 寫入 .pptx 檔案
    public static func write(_ presentation: Presentation, to url: URL) throws {
        // 原樣片段引用的 relationship 與它們指到的 part 之中，還被引用、要寫出的
        // 那些（#16）。blocker 的判斷與下面的寫出用同一份。
        let preserved = PreservedContentPlan(presentation)

        // 在建立任何暫存檔之前先擋下寫出去會遺失內容的投影片（#5）：不要默默丟掉。
        try validateSupportedContent(presentation, preserved: preserved)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("che-pptx-mcp-write")
            .appendingPathComponent(UUID().uuidString)

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // media 的 part 名稱與 content type（#1）：先決定，投影片的 image
        // relationship、[Content_Types].xml 與 ppt/media/ 都依同一份配置
        // 只寫出有圖片或保留的 relationship 用到的 media：刪掉的投影片上的圖片不該
        // 留在檔案裡
        let media = MediaPartPlan(images: presentation.imagesInUse(preserved: preserved))
        // 備忘稿頁：有備忘稿的投影片各一頁，加上它們共用的備忘稿母片
        let notes = NotesPagePlan(presentation)

        // 1. 寫入 [Content_Types].xml
        try writeContentTypes(presentation, media: media, notes: notes, preserved: preserved, to: tempDir)

        // 2. 寫入 _rels/.rels
        try writePackageRelationships(to: tempDir)

        // 3. 寫入 ppt/presentation.xml
        try writePresentationXML(presentation, notes: notes, to: tempDir)

        // 4. 寫入 ppt/_rels/presentation.xml.rels
        try writePresentationRelationships(presentation, notes: notes, to: tempDir)

        // 5. 寫入 theme
        try writeTheme(presentation.theme, partName: "theme1.xml", to: tempDir)

        // 6. 寫入 slide master 和 layout
        try writeSlideMasterAndLayout(to: tempDir)

        // 7. 寫入每張投影片
        for (index, slide) in presentation.slides.enumerated() {
            try writeSlide(slide, index: index, media: media, notes: notes,
                           preserved: preserved.slides[index], preservedPartNames: preserved.partNames, to: tempDir)
        }
        try writeNotesPages(notes, theme: presentation.theme, to: tempDir)
        // 原樣保留的 part（圖表、SmartArt、內嵌物件……）與它們自己的 rels（#16）
        try writePreservedParts(preserved, media: media, to: tempDir)

        // 8. 寫入 media
        try writeMedia(media, to: tempDir)

        // 9. 寫入 docProps
        try writeDocProps(presentation.properties, to: tempDir)

        // 10. 壓縮為 .pptx
        try ZipHelper.zip(tempDir, to: url)
    }

    /// 拒絕寫出無法保留其內容的投影片，而不是默默遺失。
    ///
    /// - Throws: `PPTXError.writeError` with the first
    ///   `Presentation.writeBlockers` entry's description: a slide with
    ///   embedded or linked media or a transition sound (#5); passthrough XML
    ///   — a `.raw` element (#9) or a raw `spPr`／`grpSpPr`／`p:style`
    ///   fragment (#12 review C1; a picture's own, and its `p:blipFill` fill
    ///   mode, since #14) — that references a relationship which cannot be
    ///   carried (see below); a raw fragment that does not parse; a preset
    ///   geometry whose `prst` is a `ShapeGeometry` sentinel. See
    ///   `WriteBlocker` for why each is refused. A table's raw fragments
    ///   (`a:tblPr`／`a:tcPr`／`a:extLst`, #17) are held to the same two
    ///   checks as the `spPr` ones.
    ///
    /// 原樣片段的 relationship 引用（PsychQuant/pptx-swift#16）：片段保持逐字不變，
    /// 它引用的 relationship 以**原本的 Id** 寫回投影片的 rels
    /// （`Slide.preservedRelationships`），指到的 part 與 media 一起寫出；writer 自己
    /// 配置的 relationship（版面配置、typed 圖片、備忘稿頁）改用不與它們相同的 Id。
    /// 這樣就不會再有 #12 審查實測到的情況（形狀的圖片填色 `rId2` 被 writer 配給
    /// 同一張投影片上的圖片，形狀顯示成另一張圖）。不採「重新配號並改寫片段」，
    /// 理由見 `PreservedRelationship`。只有帶不走的引用才拒絕：沒有對應的項目、
    /// 項目指到的 part／media 不在簡報裡、part 名稱不能安全寫出、或舊式 OLE 的 `spid`
    /// 指的圖形找不到 VML 繪圖 part（見 `WriteBlocker.Reason.relationshipReference`）。
    private static func validateSupportedContent(
        _ presentation: Presentation, preserved: PreservedContentPlan
    ) throws {
        if let blocker = presentation.writeBlockers(preserved: preserved).first {
            throw PPTXError.writeError(blocker.description)
        }
    }

    /// 寫出的投影片 XML 裡，所有**既不在** writer 自己配置的位置上、引用的也
    /// **不是**這張投影片保留的 relationship 的 relationships 命名空間屬性
    /// （`writeBlockers` 的最後防線）。writer 只替 `p:pic/p:blipFill/a:blip` 的
    /// `r:embed`／`r:link` 配置 relationship，而且那個 `p:pic` 到 `p:spTree` 之間
    /// 只會有 writer 自己寫的 `p:grpSp`；其他任何位置的 `r:` 屬性都是原樣片段從
    /// 原始檔帶過來的 Id，它的值必須是寫進這張投影片 rels 的保留 relationship
    /// （`preservedIds`，#16）。`writeBlockers` 已經擋掉所有帶不走的引用，這裡在
    /// 原樣欄位日後擴充卻忘了登記時兜底——沒登記的片段不算「引用」，它的
    /// relationship 不會被寫出，這裡就會抓到——確保 writer 永遠不會寫出懸空或
    /// 指錯 part 的 Id。
    static func strayRelationshipReferences(
        inSlideXML xml: String, preservedIds: Set<String> = []
    ) throws -> [String] {
        let document: XMLDocument
        do {
            document = try XMLDocument(xmlString: xml, options: [])
        } catch {
            throw PPTXError.writeError("寫出的投影片 XML 不是合法的 XML（\(error.localizedDescription)），拒絕存檔")
        }
        // The document must stay alive for the whole walk: an attribute node
        // returned by XPath loses its `parent` once the owning XMLDocument is
        // released, and Swift may release a local right after its last use.
        return try withExtendedLifetime(document) {
            var strays: [String] = []
            for node in try document.nodes(forXPath: "//@*") {
                guard WriteBlockerScan.relationshipNamespaces.contains(node.uri ?? "") else { continue }
                let owner = node.parent as? XMLElement
                if let owner, isWriterOwnedPictureBlip(owner) { continue }
                if let value = node.stringValue, preservedIds.contains(value) { continue }
                strays.append("<\(owner?.name ?? "?")> \(node.name ?? "?")=\"\(node.stringValue ?? "")\"")
            }
            return strays
        }
    }

    /// `blip` 是不是 typed 圖片自己的 `a:blip`：`p:pic/p:blipFill/a:blip`，而且那個
    /// `p:pic` 到 `p:spTree` 之間只有 `p:grpSp`。它的 `r:embed`／`r:link` 由 writer
    /// 配置；`PptxReader` 用同一個判斷決定哪些引用不必保留（#16）。
    static func isWriterOwnedPictureBlip(_ blip: XMLElement) -> Bool {
        guard blip.localName == "blip",
              let blipFill = blip.parent as? XMLElement, blipFill.localName == "blipFill",
              let pic = blipFill.parent as? XMLElement, pic.localName == "pic" else { return false }
        var ancestor = pic.parent as? XMLElement
        while let element = ancestor {
            switch element.localName {
            case "spTree": return true
            case "grpSp": ancestor = element.parent as? XMLElement
            default: return false
            }
        }
        return false
    }

    /// Normalizes an `ST_Angle` value (60,000ths of a degree) into the
    /// canonical non-negative range `[0, fullTurn)`. `ST_Angle` itself is an
    /// unrestricted `xsd:int` (ECMA-376 Part 1 §20.1.10.3) — every 32-bit
    /// value is schema-valid, so there is nothing to reject — but a rotation
    /// is periodic modulo one full turn, so a value outside this range names
    /// the exact same angle as its residue inside it. PowerPoint itself only
    /// ever emits values in `[0, fullTurn)`; normalizing on write keeps our
    /// output conventional without losing anything a renderer acts on.
    static func normalizedAngle(_ rawUnits: Int) -> Int {
        let fullTurn = 21_600_000
        let remainder = rawUnits % fullTurn
        return remainder < 0 ? remainder + fullTurn : remainder
    }

    /// The `rot`／`flipH`／`flipV` attributes to splice into an `<a:xfrm>`／
    /// `<p:xfrm>` opening tag, or the empty string when all three are at
    /// their schema default (0／false／false) — omitting the attributes
    /// entirely rather than writing them out at their default value keeps
    /// an unrotated, unflipped element's output byte-identical to before
    /// this support existed (PsychQuant/pptx-swift#7).
    static func xfrmTransformAttributes(rotation: Int, flipHorizontal: Bool, flipVertical: Bool) -> String {
        var attrs = ""
        let normalized = normalizedAngle(rotation)
        // Compare the *normalized* value to 0, not the raw one: a raw value
        // like -21_600_000 (a full turn backwards) normalizes to 0 and must
        // be omitted exactly like an ordinary unrotated element, not written
        // out as a literal `rot="0"`.
        if normalized != 0 { attrs += " rot=\"\(normalized)\"" }
        if flipHorizontal { attrs += " flipH=\"1\"" }
        if flipVertical { attrs += " flipV=\"1\"" }
        return attrs
    }

    /// The `<a:xfrm>` of a shape or picture, indented for `p:spPr`; empty for
    /// one that has none anywhere (`TransformSource.missing`). An inherited
    /// transform is written out, because the blank layout this writer produces
    /// has nothing to inherit from.
    private static func serializeTransform(_ transform: Transform, source: TransformSource) -> String {
        if source == .missing { return "" }
        let attributes = xfrmTransformAttributes(
            rotation: transform.rotation, flipHorizontal: transform.flipHorizontal, flipVertical: transform.flipVertical)
        return """
        <a:xfrm\(attributes)>
                    <a:off x="\(transform.position.x)" y="\(transform.position.y)"/>
                    <a:ext cx="\(transform.size.width)" cy="\(transform.size.height)"/>
                  </a:xfrm>
        """
    }

    /// 建立新的空白簡報
    public static func createNew() -> Presentation {
        var presentation = Presentation()
        presentation.theme = Theme(
            name: "Office Theme",
            colorScheme: ColorScheme(),
            fontScheme: FontScheme()
        )
        presentation.slides = [Slide()]
        return presentation
    }

    // MARK: - Content Types

    private static func writeContentTypes(
        _ presentation: Presentation, media: MediaPartPlan, notes: NotesPagePlan,
        preserved: PreservedContentPlan, to dir: URL
    ) throws {
        // 每個 media part 都要有 content type，否則整個套件無效（PowerPoint 會要求修復）
        let builtInDefaults: Set<String> = ["rels", "xml", "png", "jpeg", "jpg"]
        let mediaDefaults = media.defaultContentTypes
            .filter { !builtInDefaults.contains($0.extension) }
            .map { "  <Default Extension=\"\($0.extension)\" ContentType=\"\(escapeXML($0.contentType))\"/>\n" }
            .joined()

        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Default Extension="png" ContentType="image/png"/>
          <Default Extension="jpeg" ContentType="image/jpeg"/>
          <Default Extension="jpg" ContentType="image/jpeg"/>
        \(mediaDefaults)  <Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
          <Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
          <Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>
          <Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>
          <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
          <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
        """

        for (index, _) in presentation.slides.enumerated() {
            xml += """
              <Override PartName="/ppt/slides/slide\(index + 1).xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
            """
        }

        for part in notes.contentTypes {
            xml += "\n  <Override PartName=\"/ppt/\(part.name)\" ContentType=\"\(part.contentType)\"/>"
        }

        for part in media.overriddenParts {
            xml += "\n  <Override PartName=\"/ppt/media/\(escapeXML(part.name))\" ContentType=\"\(escapeXML(part.contentType))\"/>"
        }

        // 原樣保留的 part 各寫一個 Override，content type 照來源宣告的（#16）
        for part in preserved.parts {
            xml += "\n  <Override PartName=\"\(escapeXML(contentTypePartName(part.name)))\" ContentType=\"\(escapeXML(contentType(of: part)))\"/>"
        }

        xml += "\n</Types>"

        let contentTypesURL = dir.appendingPathComponent("[Content_Types].xml")
        try xml.write(to: contentTypesURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Package Relationships

    private static func writePackageRelationships(to dir: URL) throws {
        let relsDir = dir.appendingPathComponent("_rels")
        try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
        </Relationships>
        """

        try xml.write(to: relsDir.appendingPathComponent(".rels"), atomically: true, encoding: .utf8)
    }

    // MARK: - Presentation XML

    private static func writePresentationXML(_ presentation: Presentation, notes: NotesPagePlan, to dir: URL) throws {
        let pptDir = dir.appendingPathComponent("ppt")
        try FileManager.default.createDirectory(at: pptDir, withIntermediateDirectories: true)

        var slideIdList = ""
        for (index, _) in presentation.slides.enumerated() {
            let slideId = 256 + index
            let rId = "rId\(index + 3)"  // rId1=master, rId2=theme, slides start at rId3
            slideIdList += "    <p:sldId id=\"\(slideId)\" r:id=\"\(rId)\"/>\n"
        }

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                        xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:sldMasterIdLst>
            <p:sldMasterId id="2147483648" r:id="rId1"/>
          </p:sldMasterIdLst>
        \(notes.masterListXML)  <p:sldIdLst>
        \(slideIdList)  </p:sldIdLst>
          <p:sldSz cx="\(presentation.slideSize.width)" cy="\(presentation.slideSize.height)"/>
          <p:notesSz cx="\(presentation.slideSize.height)" cy="\(presentation.slideSize.width)"/>
        </p:presentation>
        """

        try xml.write(to: pptDir.appendingPathComponent("presentation.xml"), atomically: true, encoding: .utf8)
    }

    // MARK: - Presentation Relationships

    private static func writePresentationRelationships(_ presentation: Presentation, notes: NotesPagePlan, to dir: URL) throws {
        let relsDir = dir.appendingPathComponent("ppt/_rels")
        try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)

        var rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="theme/theme1.xml"/>
        """

        for (index, _) in presentation.slides.enumerated() {
            let rId = "rId\(index + 3)"
            rels += "  <Relationship Id=\"\(rId)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide\" Target=\"slides/slide\(index + 1).xml\"/>\n"
        }

        rels += notes.presentationRelationshipXML
        rels += "</Relationships>"

        try rels.write(to: relsDir.appendingPathComponent("presentation.xml.rels"), atomically: true, encoding: .utf8)
    }

    // MARK: - Theme

    private static func writeTheme(_ theme: Theme?, partName: String, to dir: URL) throws {
        let themeDir = dir.appendingPathComponent("ppt/theme")
        try FileManager.default.createDirectory(at: themeDir, withIntermediateDirectories: true)

        let cs = theme?.colorScheme ?? ColorScheme()
        let fs = theme?.fontScheme ?? FontScheme()
        let majorFont = fs.majorFont.isEmpty ? "Calibri Light" : fs.majorFont
        let minorFont = fs.minorFont.isEmpty ? "Calibri" : fs.minorFont

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="\(theme?.name ?? "Office Theme")">
          <a:themeElements>
            <a:clrScheme name="\(cs.name.isEmpty ? "Office" : cs.name)">
              <a:dk1><a:srgbClr val="\(cs.dk1)"/></a:dk1>
              <a:lt1><a:srgbClr val="\(cs.lt1)"/></a:lt1>
              <a:dk2><a:srgbClr val="\(cs.dk2)"/></a:dk2>
              <a:lt2><a:srgbClr val="\(cs.lt2)"/></a:lt2>
              <a:accent1><a:srgbClr val="\(cs.accent1)"/></a:accent1>
              <a:accent2><a:srgbClr val="\(cs.accent2)"/></a:accent2>
              <a:accent3><a:srgbClr val="\(cs.accent3)"/></a:accent3>
              <a:accent4><a:srgbClr val="\(cs.accent4)"/></a:accent4>
              <a:accent5><a:srgbClr val="\(cs.accent5)"/></a:accent5>
              <a:accent6><a:srgbClr val="\(cs.accent6)"/></a:accent6>
              <a:hlink><a:srgbClr val="\(cs.hlink)"/></a:hlink>
              <a:folHlink><a:srgbClr val="\(cs.folHlink)"/></a:folHlink>
            </a:clrScheme>
            <a:fontScheme name="\(fs.name.isEmpty ? "Office" : fs.name)">
              <a:majorFont><a:latin typeface="\(majorFont)"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>
              <a:minorFont><a:latin typeface="\(minorFont)"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>
            </a:fontScheme>
            <a:fmtScheme name="Office">
              <a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst>
              <a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst>
              <a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst>
              <a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst>
            </a:fmtScheme>
          </a:themeElements>
        </a:theme>
        """

        try xml.write(to: themeDir.appendingPathComponent(partName), atomically: true, encoding: .utf8)
    }

    // MARK: - Slide Master & Layout

    private static func writeSlideMasterAndLayout(to dir: URL) throws {
        // Slide Master
        let masterDir = dir.appendingPathComponent("ppt/slideMasters")
        try FileManager.default.createDirectory(at: masterDir, withIntermediateDirectories: true)

        let masterRelsDir = dir.appendingPathComponent("ppt/slideMasters/_rels")
        try FileManager.default.createDirectory(at: masterRelsDir, withIntermediateDirectories: true)

        let masterXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                     xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                     xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
          <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
          <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
          <p:sldLayoutIdLst>
            <p:sldLayoutId id="2147483649" r:id="rId1"/>
          </p:sldLayoutIdLst>
        </p:sldMaster>
        """
        try masterXML.write(to: masterDir.appendingPathComponent("slideMaster1.xml"), atomically: true, encoding: .utf8)

        let masterRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
        </Relationships>
        """
        try masterRels.write(to: masterRelsDir.appendingPathComponent("slideMaster1.xml.rels"), atomically: true, encoding: .utf8)

        // Slide Layout
        let layoutDir = dir.appendingPathComponent("ppt/slideLayouts")
        try FileManager.default.createDirectory(at: layoutDir, withIntermediateDirectories: true)

        let layoutRelsDir = dir.appendingPathComponent("ppt/slideLayouts/_rels")
        try FileManager.default.createDirectory(at: layoutRelsDir, withIntermediateDirectories: true)

        let layoutXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                     xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                     xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                     type="blank">
          <p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
        </p:sldLayout>
        """
        try layoutXML.write(to: layoutDir.appendingPathComponent("slideLayout1.xml"), atomically: true, encoding: .utf8)

        let layoutRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
        </Relationships>
        """
        try layoutRels.write(to: layoutRelsDir.appendingPathComponent("slideLayout1.xml.rels"), atomically: true, encoding: .utf8)
    }

    // MARK: - Slide

    private static func writeSlide(
        _ slide: Slide, index: Int, media: MediaPartPlan, notes: NotesPagePlan,
        preserved: PreservedContentPlan.SlideRelationships, preservedPartNames: Set<String>, to dir: URL
    ) throws {
        let slidesDir = dir.appendingPathComponent("ppt/slides")
        try FileManager.default.createDirectory(at: slidesDir, withIntermediateDirectories: true)

        let slideRelsDir = dir.appendingPathComponent("ppt/slides/_rels")
        try FileManager.default.createDirectory(at: slideRelsDir, withIntermediateDirectories: true)

        // writer 自己配的 Id 由小到大：版面配置、圖片（r:embed／r:link，依出現順序）、
        // 備忘稿頁，一律避開這張投影片保留的 relationship 的 Id（#16）。沒有保留的
        // 內容時就是以前的配置：版面配置 rId1、圖片從 rId2 起、備忘稿頁接在後面。
        var relationshipIds = RelationshipIdAllocator(avoiding: preserved.avoidedIds)
        let layoutId = relationshipIds.allocate()

        // Shape tree XML（圖片的 r:embed 由 imageRels 配置）
        var shapeXML = ""
        var nextId = 2
        var imageRels = SlideImageRelationships(media: media, ids: relationshipIds)
        for element in slide.elements {
            shapeXML += try serializeElement(element, nextId: &nextId, imageRels: &imageRels)
        }

        // Transition XML
        var transitionXML = ""
        if let transition = slide.transition, transition.type != .none {
            transitionXML = "  <p:transition spd=\"\(transition.speed.rawValue)\"><p:\(transition.type.rawValue)/></p:transition>\n"
        }

        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
               xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
               xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"\(slide.isHidden ? " show=\"0\"" : "")>
          <p:cSld>
            <p:spTree>
              <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
              <p:grpSpPr/>
        \(shapeXML)    </p:spTree>
          </p:cSld>
        \(transitionXML)</p:sld>
        """

        let strays = try strayRelationshipReferences(
            inSlideXML: xml, preservedIds: Set(preserved.relationships.map(\.id)))
        guard strays.isEmpty else {
            throw PPTXError.writeError(
                "投影片 \(index + 1) 的輸出含有既不是 pptx-swift 配置、也沒有保留的 relationship 引用（\(strays.joined(separator: "、"))），拒絕存檔"
            )
        }
        try xml.write(to: slidesDir.appendingPathComponent("slide\(index + 1).xml"), atomically: true, encoding: .utf8)

        // Slide relationships：slideLayout + 此投影片上每個被引用的 media part 各一個 image
        // relationship，加上每個外部連結圖片（r:link）各一個 TargetMode="External" 的
        // image relationship（無對應 ppt/media/ part，Target 就是原始連結字串）
        var imageRelsXML = ""
        for entry in imageRels.entries {
            imageRelsXML += "  <Relationship Id=\"\(entry.id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"../media/\(escapeXML(entry.partName))\"/>\n"
        }
        for entry in imageRels.linkEntries {
            imageRelsXML += "  <Relationship Id=\"\(entry.id)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"\(escapeXML(entry.target))\" TargetMode=\"External\"/>\n"
        }
        // 備忘稿頁的 relationship 接在圖片的後面配號
        let notesPage = notes.page(forSlideAt: index)
        let notesId = notesPage.map { _ in imageRels.allocateId() }
        let notesRelXML = notesPage.map { page in
            "  <Relationship Id=\"\(notesId ?? "")\" Type=\"\(NotesPagePlan.pageRelationshipType)\" Target=\"../\(page.partName)\"/>\n"
        } ?? ""
        // 原樣片段引用的 relationship：Id 與來源相同，Target 依寫出的位置重新算（#16）
        let preservedRelsXML = try preserved.relationships
            .map {
                try preservedRelationshipXML($0, from: "ppt/slides/slide\(index + 1).xml", media: media,
                                             partNames: preservedPartNames)
            }
            .joined()
        // 最後防線：同一份 rels 裡 Id 不能重複（writer 配的與保留的不能相同）。
        let relationshipIdsWritten = [layoutId] + imageRels.entries.map(\.id) + imageRels.linkEntries.map(\.id)
            + [notesId].compactMap { $0 } + preserved.relationships.map(\.id)
        guard Set(relationshipIdsWritten).count == relationshipIdsWritten.count else {
            throw PPTXError.writeError("投影片 \(index + 1) 的 relationship Id 有重複（\(relationshipIdsWritten.joined(separator: "、"))），拒絕存檔")
        }
        let slideRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="\(layoutId)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
        \(imageRelsXML)\(notesRelXML)\(preservedRelsXML)</Relationships>
        """
        try slideRels.write(to: slideRelsDir.appendingPathComponent("slide\(index + 1).xml.rels"), atomically: true, encoding: .utf8)
    }

    // MARK: - Notes Pages

    private static func writeNotesPages(_ notes: NotesPagePlan, theme: Theme?, to dir: URL) throws {
        guard !notes.pages.isEmpty else { return }
        let pptDir = dir.appendingPathComponent("ppt")
        // 每個母片各有自己的佈景主題 part，備忘稿母片不能共用投影片母片的
        try writeTheme(theme, partName: NotesPagePlan.themeFileName, to: dir)
        for part in notes.parts {
            let url = pptDir.appendingPathComponent(part.name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try part.xml.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Element Serialization

    private static func serializeElement(
        _ element: SlideElement, nextId: inout Int, imageRels: inout SlideImageRelationships
    ) throws -> String {
        switch element {
        case .shape(let shape):
            return try serializeShape(shape, nextId: &nextId)
        case .picture(let picture):
            // CT_Blip's r:embed and r:link are independent optional attributes
            // (ECMA-376 Part 1 §20.1.8.13), not alternatives: a picture linked
            // with a local cached copy ("Insert and Link" in PowerPoint) has
            // both, and both must survive a round trip (Codex review round 1,
            // HIGH 1 — the writer previously always preferred embed and
            // silently dropped a coexisting link).
            let embedId = try imageRels.embedId(for: picture)
            let linkId: String? = (picture.externalImageTarget.map { !$0.isEmpty } ?? false)
                ? imageRels.linkId(for: picture.externalImageTarget!)
                : nil
            return try serializePicture(picture, embedId: embedId, linkId: linkId, nextId: &nextId)
        case .graphicFrame(let frame):
            return serializeGraphicFrame(frame, nextId: &nextId)
        case .group(let group):
            return try serializeGroupShape(group, nextId: &nextId, imageRels: &imageRels)
        case .connector(let connector):
            return try serializeConnector(connector, nextId: &nextId)
        case .raw(let raw):
            // 原樣寫回已經是 self-contained 的原始 XML（`RawSlideElement.xml`，見
            // `PptxReader.selfContainedXMLString`），不重新組裝、不動 nextId
            // （沒有型別化的 id 欄位可以配置）。它引用的 relationship 以原本的 Id
            // 寫進這張投影片的 rels（#16）；帶不走的引用已在
            // `validateSupportedContent`（`Presentation.writeBlockers`）擋下，
            // 這裡不會走到不安全的情況（PsychQuant/pptx-swift#9）。
            return "      \(raw.xml)\n"
        }
    }

    /// 群組（`p:grpSp`）：schema 上與 `p:spTree` 同一個 complex type
    /// （`CT_GroupShape`），子元素可以是 `p:sp`／`p:pic`／`p:graphicFrame`／`p:grpSp`
    /// 的任意排列與巢狀深度，因此直接重用 `serializeElement` 遞迴序列化每個子元素；
    /// `nextId` 與 `imageRels` 用 `inout` 貫穿整棵樹，群組內圖片與投影片其餘部分共用
    /// 同一份 `slideN.xml.rels`（relationship 是以 part 為範圍，不是以群組為範圍）。
    private static func serializeGroupShape(
        _ group: GroupShape, nextId: inout Int, imageRels: inout SlideImageRelationships
    ) throws -> String {
        let id = group.id > 0 ? group.id : nextId
        nextId = max(nextId, id + 1)

        var childXML = ""
        for element in group.elements {
            childXML += try serializeElement(element, nextId: &nextId, imageRels: &imageRels)
        }

        let xfrmAttrs = xfrmTransformAttributes(
            rotation: group.rotation, flipHorizontal: group.flipHorizontal, flipVertical: group.flipVertical)
        // CT_GroupShapeProperties (#12): xfrm?, EG_FillProperties?,
        // EG_EffectProperties?, scene3d?, extLst? — a smaller sequence than
        // CT_ShapeProperties (no geometry choice, no ln, no sp3d), so this
        // does not share `spPrTailExtrasXML` with Shape/Connector.
        let fillXML = try serializeFill(group.fill, elementId: id)
        let extrasXML = [fillXML.isEmpty ? nil : fillXML, group.effectXML, group.scene3dXML, group.extLstXML]
            .compactMap { $0 }.joined(separator: "\n                  ")

        return """
              <p:grpSp>
                <p:nvGrpSpPr>
                  <p:cNvPr id="\(id)" name="\(escapeXML(group.name))"/>
                  <p:cNvGrpSpPr/>
                  <p:nvPr/>
                </p:nvGrpSpPr>
                <p:grpSpPr\(bwModeAttribute(group.blackWhiteMode))>
                  <a:xfrm\(xfrmAttrs)>
                    <a:off x="\(group.position.x)" y="\(group.position.y)"/>
                    <a:ext cx="\(group.size.width)" cy="\(group.size.height)"/>
                    <a:chOff x="\(group.childOffset.x)" y="\(group.childOffset.y)"/>
                    <a:chExt cx="\(group.childExtent.width)" cy="\(group.childExtent.height)"/>
                  </a:xfrm>
                  \(extrasXML)
                </p:grpSpPr>
        \(childXML)      </p:grpSp>

        """
    }

    private static func serializeShape(_ shape: Shape, nextId: inout Int) throws -> String {
        let id = shape.id > 0 ? shape.id : nextId
        nextId = max(nextId, id + 1)

        var phXML = ""
        if let ph = shape.placeholder {
            phXML = "<p:ph type=\"\(ph.rawValue)\"/>"
        }

        // EG_Geometry / EG_FillProperties are each a single value (typed or
        // raw) on the model — a typed setter replaces a raw value outright,
        // so the writer never has to choose between two (#12 review H2).
        let geometryXML = serializeGeometry(shape.geometryDefinition)
        let fillXML = try serializeFill(shape.fill, elementId: id)
        // `<a:ln>` (#12 review H1): before this `Shape`'s outline was read but
        // never written, so an explicit `<a:ln><a:noFill/>` next to a
        // `p:style` `lnRef` came back as the theme's outline.
        let lnXML = try shape.outline.map(serializeLine) ?? ""

        var textBodyXML = ""
        if let textBody = shape.textBody {
            textBodyXML = serializeTextBody(textBody)
        }

        let xfrmXML = serializeTransform(shape.transform, source: shape.transformSource)
        // p:style（PsychQuant/pptx-swift#11）: CT_Shape's sequence places it
        // after spPr, before txBody — self-contained raw XML, spliced
        // verbatim (same pattern as RawSlideElement.xml). `styleXML == nil`
        // (the vast majority of shapes, and every shape before #11) writes
        // no tag at all, not an empty one.
        let styleXML = shape.styleXML ?? ""
        // effectLst／effectDag, scene3d, sp3d, extLst (#12): each raw, each
        // optional, each omitted (not an empty tag) when nil — same splice
        // pattern as the rest of this function's spPr children.
        let tailXML = spPrTailExtrasXML(
            effectXML: shape.effectXML, scene3dXML: shape.scene3dXML,
            sp3dXML: shape.sp3dXML, extLstXML: shape.extLstXML)

        return """
              <p:sp>
                <p:nvSpPr>
                  <p:cNvPr id="\(id)" name="\(escapeXML(shape.name))"/>
                  <p:cNvSpPr/>
                  <p:nvPr>\(phXML)</p:nvPr>
                </p:nvSpPr>
                <p:spPr\(bwModeAttribute(shape.blackWhiteMode))>
                  \(xfrmXML)
                  \(geometryXML)
                  \(fillXML)
                  \(lnXML)
                  \(tailXML)
                </p:spPr>
                \(styleXML)
                \(textBodyXML)
              </p:sp>

        """
    }

    /// ` bwMode="…"` for an `spPr`／`grpSpPr` opening tag, or "" when absent.
    private static func bwModeAttribute(_ mode: String?) -> String {
        mode.map { " bwMode=\"\(escapeXML($0))\"" } ?? ""
    }

    /// `EG_Geometry`: `<a:prstGeom>` with its original `prst` string and
    /// adjustments (`writeBlockers` has already refused the sentinel `prst`
    /// values), or the verbatim `<a:custGeom>`. An empty adjustment list is
    /// the literal `<a:avLst/>`, byte-identical to the output before
    /// adjustments were kept.
    private static func serializeGeometry(_ geometry: GeometryDefinition) -> String {
        switch geometry {
        case .custom(let xml):
            return xml
        case .preset(let prst, let adjustments):
            let avLstXML = adjustments.isEmpty
                ? "<a:avLst/>"
                : "<a:avLst>" + adjustments.map { "<a:gd name=\"\(escapeXML($0.name))\" fmla=\"\(escapeXML($0.formula))\"/>" }.joined() + "</a:avLst>"
            return "<a:prstGeom prst=\"\(escapeXML(prst))\">\(avLstXML)</a:prstGeom>"
        }
    }

    /// `EG_FillProperties`, or "" when there is no fill.
    ///
    /// - Throws: `PPTXError.writeError` for a `.gradient` with fewer than two
    ///   stops (`a:gsLst` requires at least two).
    static func serializeFill(_ fill: ShapeFill?, elementId: Int) throws -> String {
        guard let fill else { return "" }
        switch fill {
        case .solid(let color):
            return "<a:solidFill><a:srgbClr val=\"\(escapeXML(color))\"/></a:solidFill>"
        case .schemeColor(let name):
            return "<a:solidFill><a:schemeClr val=\"\(escapeXML(name))\"/></a:solidFill>"
        case .noFill:
            return "<a:noFill/>"
        case .gradient(let stops):
            guard stops.count >= 2 else {
                throw PPTXError.writeError("元素 id=\(elementId) 的漸層填色只有 \(stops.count) 個色標，a:gsLst 至少需要兩個，無法寫出")
            }
            let stopsXML = stops.map { "<a:gs pos=\"\($0.position)\"><a:srgbClr val=\"\(escapeXML($0.color))\"/></a:gs>" }.joined()
            return "<a:gradFill><a:gsLst>\(stopsXML)</a:gsLst></a:gradFill>"
        case .raw(let xml):
            return xml
        }
    }

    /// `<a:effectLst>`／`<a:effectDag>`, `<a:scene3d>`, `<a:sp3d>`,
    /// `<a:extLst>` — the tail of `CT_ShapeProperties`'s sequence, after
    /// `<a:ln>` (PsychQuant/pptx-swift#12). Each is raw, self-contained XML
    /// (`PptxReader.selfContainedXMLString`) or omitted entirely when nil —
    /// shared between `serializeShape` and `serializeConnector` since both
    /// use the exact same `CT_ShapeProperties` tail. `GroupShape`'s
    /// `grpSpPr` does NOT use this — `CT_GroupShapeProperties` has no `ln`
    /// or `sp3d` slot, so its assembly is separate (`serializeGroupShape`).
    private static func spPrTailExtrasXML(
        effectXML: String?, scene3dXML: String?, sp3dXML: String?, extLstXML: String?
    ) -> String {
        [effectXML, scene3dXML, sp3dXML, extLstXML].compactMap { $0 }.joined(separator: "\n                  ")
    }

    /// `p:cxnSp`（PsychQuant/pptx-swift#9）：`spPr` 用與 `p:sp`／`p:pic` 相同的
    /// `xfrmTransformAttributes` 共用 helper；連接線特有的只有 `p:cNvCxnSpPr`
    /// 底下的 `a:stCxn`／`a:endCxn` 與線條端點（`a:ln` 的 `headEnd`／`tailEnd`）。
    private static func serializeConnector(_ connector: Connector, nextId: inout Int) throws -> String {
        let id = connector.id > 0 ? connector.id : nextId
        nextId = max(nextId, id + 1)

        var cNvCxnSpPrXML = ""
        if let start = connector.startConnection {
            cNvCxnSpPrXML += "<a:stCxn id=\"\(start.shapeId)\" idx=\"\(start.index)\"/>"
        }
        if let end = connector.endConnection {
            cNvCxnSpPrXML += "<a:endCxn id=\"\(end.shapeId)\" idx=\"\(end.index)\"/>"
        }

        let xfrmAttrs = xfrmTransformAttributes(
            rotation: connector.rotation, flipHorizontal: connector.flipHorizontal, flipVertical: connector.flipVertical)
        // Geometry／fill／line: same single-value (typed or raw) handling as
        // `serializeShape` (#12 review H1／H2／L1). Adjustments ride on
        // `.preset`, so an empty list still writes the literal `<a:avLst/>`
        // exactly as before #9.
        let geometryXML = serializeGeometry(connector.geometryDefinition)
        let fillXML = try serializeFill(connector.fill, elementId: id)
        let lnXML = try connector.outline.map(serializeLine) ?? ""
        // p:style（PsychQuant/pptx-swift#11）: CT_Connector's sequence places
        // it right after spPr, as the element's last child (no txBody to
        // precede, unlike CT_Shape) — same self-contained-XML splice as
        // Shape.styleXML.
        let styleXML = connector.styleXML ?? ""
        let tailXML = spPrTailExtrasXML(
            effectXML: connector.effectXML, scene3dXML: connector.scene3dXML,
            sp3dXML: connector.sp3dXML, extLstXML: connector.extLstXML)

        return """
              <p:cxnSp>
                <p:nvCxnSpPr>
                  <p:cNvPr id="\(id)" name="\(escapeXML(connector.name))"/>
                  <p:cNvCxnSpPr>\(cNvCxnSpPrXML)</p:cNvCxnSpPr>
                  <p:nvPr/>
                </p:nvCxnSpPr>
                <p:spPr\(bwModeAttribute(connector.blackWhiteMode))>
                  <a:xfrm\(xfrmAttrs)>
                    <a:off x="\(connector.position.x)" y="\(connector.position.y)"/>
                    <a:ext cx="\(connector.size.width)" cy="\(connector.size.height)"/>
                  </a:xfrm>
                  \(geometryXML)
                  \(fillXML)
                  \(lnXML)
                  \(tailXML)
                </p:spPr>
                \(styleXML)
              </p:cxnSp>

        """
    }

    /// `<a:ln>` for a `Shape`／`Connector` outline (see `ShapeOutline`):
    ///
    /// - read from a file, no typed field changed → the original XML verbatim;
    /// - read from a file, some typed fields changed → the original XML with
    ///   only those parts rewritten (`mergedLine`), so unmodeled content
    ///   (dash, join, cap, theme color…) survives a width or color edit;
    /// - built in code (no original XML) → assembled from the typed fields.
    private static func serializeLine(_ outline: ShapeOutline) throws -> String {
        guard let source = outline.source else { return serializeTypedLine(outline) }
        let unchanged = outline.width == source.width && outline.color == source.color
            && outline.headEnd == source.headEnd && outline.tailEnd == source.tailEnd
        return unchanged ? source.xml : try mergedLine(outline, source: source)
    }

    /// `CT_LineProperties` child order: line fill (noFill／solidFill／gradFill／
    /// pattFill), dash (prstDash／custDash), join (round／bevel／miter),
    /// headEnd, tailEnd, extLst.
    private static let lineChildRank: [String: Int] = [
        "noFill": 0, "solidFill": 0, "gradFill": 0, "pattFill": 0,
        "prstDash": 1, "custDash": 1,
        "round": 2, "bevel": 2, "miter": 2,
        "headEnd": 3, "tailEnd": 4, "extLst": 5,
    ]

    /// The original `<a:ln>` with only the typed fields that differ from what
    /// was read rewritten in place: `w`, the line fill (replaced by a solid
    /// `srgbClr`, or removed when `color` became nil), `headEnd`, `tailEnd`.
    private static func mergedLine(_ outline: ShapeOutline, source: ShapeOutline.Source) throws -> String {
        let document = try XMLDocument(xmlString: source.xml, options: [])
        defer { withExtendedLifetime(document) {} }
        guard let ln = document.rootElement() else {
            throw PPTXError.writeError("外框的原始 XML 沒有根元素，無法寫出")
        }
        let nsA = "http://schemas.openxmlformats.org/drawingml/2006/main"
        let prefix = ln.prefix ?? ""
        func qualified(_ localName: String) -> String { prefix.isEmpty ? localName : "\(prefix):\(localName)" }
        func element(_ localName: String, attributes: [(String, String)] = [], children: [XMLElement] = []) -> XMLElement {
            let result = XMLElement(name: qualified(localName), uri: nsA)
            for (name, value) in attributes {
                result.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
            }
            children.forEach(result.addChild)
            return result
        }
        /// Removes every child whose local name is in `localNames`, then
        /// inserts `replacement` (if any) before the first child that comes
        /// later in `CT_LineProperties`'s sequence.
        func replaceChild(_ localNames: Set<String>, rank: Int, with replacement: XMLElement?) {
            for (index, child) in (ln.children ?? []).enumerated().reversed() {
                if let el = child as? XMLElement, localNames.contains(el.localName ?? "") { ln.removeChild(at: index) }
            }
            guard let replacement else { return }
            let insertAt = (ln.children ?? []).firstIndex { child in
                guard let el = child as? XMLElement else { return false }
                return (lineChildRank[el.localName ?? ""] ?? Int.max) > rank
            } ?? ln.childCount
            ln.insertChild(replacement, at: insertAt)
        }
        func lineEnd(_ localName: String, _ style: LineEndStyle?) -> XMLElement? {
            guard let style else { return nil }
            let attributes = [("type", style.type), ("w", style.width), ("len", style.length)]
                .compactMap { name, value in value.map { (name, $0) } }
            return element(localName, attributes: attributes)
        }

        if outline.width != source.width {
            if let width = outline.width {
                if let existing = ln.attribute(forName: "w") {
                    existing.stringValue = "\(width)"
                } else {
                    ln.addAttribute(XMLNode.attribute(withName: "w", stringValue: "\(width)") as! XMLNode)
                }
            } else {
                ln.removeAttribute(forName: "w")
            }
        }
        if outline.color != source.color {
            let solid = outline.color.map { element("solidFill", children: [element("srgbClr", attributes: [("val", $0)])]) }
            replaceChild(["noFill", "solidFill", "gradFill", "pattFill"], rank: 0, with: solid)
        }
        if outline.headEnd != source.headEnd {
            replaceChild(["headEnd"], rank: 3, with: lineEnd("headEnd", outline.headEnd))
        }
        if outline.tailEnd != source.tailEnd {
            replaceChild(["tailEnd"], rank: 4, with: lineEnd("tailEnd", outline.tailEnd))
        }
        return ln.xmlString
    }

    /// `<a:ln>` assembled from typed fields only (an outline built in code):
    /// width／color／both line ends are each optional; with none of them the
    /// whole tag is omitted — the same "no value, no attribute／tag"
    /// convention as `xfrmTransformAttributes`.
    private static func serializeTypedLine(_ outline: ShapeOutline) -> String {
        var attrs = ""
        if let width = outline.width { attrs += " w=\"\(width)\"" }

        var children = ""
        if let color = outline.color {
            children += "<a:solidFill><a:srgbClr val=\"\(escapeXML(color))\"/></a:solidFill>"
        }
        func lineEndXML(_ tag: String, _ style: LineEndStyle?) -> String {
            guard let style else { return "" }
            var lineAttrs = ""
            if let type = style.type { lineAttrs += " type=\"\(escapeXML(type))\"" }
            if let width = style.width { lineAttrs += " w=\"\(escapeXML(width))\"" }
            if let length = style.length { lineAttrs += " len=\"\(escapeXML(length))\"" }
            return "<a:\(tag)\(lineAttrs)/>"
        }
        children += lineEndXML("headEnd", outline.headEnd)
        children += lineEndXML("tailEnd", outline.tailEnd)

        guard !attrs.isEmpty || !children.isEmpty else { return "" }
        return "<a:ln\(attrs)>\(children)</a:ln>"
    }

    /// `embedId`／`linkId` are the relationship Ids this slide's rels give
    /// the picture's media part (`r:embed`) and external link (`r:link`)
    /// respectively — independent OOXML attributes (`CT_Blip`, ECMA-376
    /// Part 1 §20.1.8.13), not alternatives: a picture inserted as "linked
    /// with a local cache" carries both, and a nil one is simply omitted.
    /// `<a:blip/>` with neither is a picture with no media at all, never a
    /// reference to a relationship that does not exist.
    private static func serializePicture(_ picture: Picture, embedId: String?, linkId: String?, nextId: inout Int) throws -> String {
        let id = picture.id > 0 ? picture.id : nextId
        nextId = max(nextId, id + 1)
        var blipAttrs = ""
        if let embedId { blipAttrs += " r:embed=\"\(embedId)\"" }
        if let linkId { blipAttrs += " r:link=\"\(linkId)\"" }
        let blipXML = blipAttrs.isEmpty ? "<a:blip/>" : "<a:blip\(blipAttrs)/>"
        // CT_BlipFillProperties order: blip, srcRect, then the fill mode (#2).
        // The fill mode is the default stretch unless the source had a tile
        // or a non-default stretch, kept verbatim (#14).
        let srcRectXML = try picture.sourceRect.map { try serializeSourceRect($0, pictureId: id) } ?? ""
        let xfrmXML = serializeTransform(picture.transform, source: picture.transformSource)
        let fillModeXML = picture.fillModeXML ?? "<a:stretch><a:fillRect/></a:stretch>"
        // `p:spPr`（PsychQuant/pptx-swift#14）：與 `serializeShape` 相同的
        // `CT_ShapeProperties` 順序（幾何、填色、`ln`、效果、scene3d、sp3d、extLst），
        // 用同一組 helper。幾何以外的每一段只在有值時才多寫一行，`p:style` 也是，
        // 所以程式建出來的圖片（`rect`、其餘皆 nil）寫出的 `p:pic` 與以前逐字相同。
        let geometryXML = serializeGeometry(picture.geometryDefinition)
        let spPrExtras: [String] = [
            try serializeFill(picture.fill, elementId: id),
            try picture.outline.map(serializeLine) ?? "",
            picture.effectXML ?? "", picture.scene3dXML ?? "", picture.sp3dXML ?? "", picture.extLstXML ?? "",
        ]
        let spPrExtrasXML: String = spPrExtras.filter { !$0.isEmpty }.map { "\n          \($0)" }.joined()
        // CT_Picture's sequence: nvPicPr, blipFill, spPr, style?, extLst?
        let styleXML = picture.styleXML.map { "\n        \($0)" } ?? ""

        return """
              <p:pic>
                <p:nvPicPr>
                  <p:cNvPr id="\(id)" name="\(escapeXML(picture.name))"/>
                  <p:cNvPicPr/>
                  <p:nvPr/>
                </p:nvPicPr>
                <p:blipFill>
                  \(blipXML)\(srcRectXML)
                  \(fillModeXML)
                </p:blipFill>
                <p:spPr\(bwModeAttribute(picture.blackWhiteMode))>
                  \(xfrmXML)
                  \(geometryXML)\(spPrExtrasXML)
                </p:spPr>\(styleXML)
              </p:pic>

        """
    }

    /// `<a:srcRect>` with only the non-zero edges (0 is the schema default).
    ///
    /// - Throws: `PPTXError.writeError` when an edge does not fit `xsd:int`:
    ///   written as is it would be invalid, and read back as 0.
    private static func serializeSourceRect(_ rect: PictureSourceRect, pictureId: Int) throws -> String {
        guard rect.isRepresentable else {
            throw PPTXError.writeError(
                "圖片 id=\(pictureId) 的 srcRect 超出 32 位元整數範圍（l=\(rect.left) t=\(rect.top) r=\(rect.right) b=\(rect.bottom)），無法寫出"
            )
        }
        let edges = [("l", rect.left), ("t", rect.top), ("r", rect.right), ("b", rect.bottom)]
        let attributes = edges.filter { $0.1 != 0 }.map { " \($0.0)=\"\($0.1)\"" }.joined()
        return "<a:srcRect\(attributes)/>"
    }

    /// 表格的 `p:graphicFrame`。`a:tbl` 裡沒有 typed 模型的部分（`a:tblPr`、
    /// `a:tcPr`，以及 `a:gridCol`／`a:tr`／`a:tc` 的 `a:extLst`）是模型上的原樣
    /// XML，寫回各自在 schema 裡的位置（PsychQuant/pptx-swift#17）：
    ///
    /// - `CT_Table`：`tblPr`、`tblGrid`、`tr…`
    /// - `CT_TableCol`（`a:gridCol`）：`extLst`
    /// - `CT_TableRow`：`tc…`、`extLst`
    /// - `CT_TableCell`：`txBody`、`tcPr`、`extLst`
    ///
    /// 沒有原樣片段、也沒有合併資訊的表格（程式建立的表格）寫出的內容與 #17 之前
    /// 逐位元組相同：空的 `<a:tblPr/>`／`<a:tcPr/>`、不帶屬性的 `<a:tc>`。原樣片段
    /// 引用的 relationship 以原本的 Id 寫進投影片的 rels（#16），帶不走的已在
    /// `validateSupportedContent`（`Presentation.writeBlockers`）擋下。
    private static func serializeGraphicFrame(_ frame: GraphicFrame, nextId: inout Int) -> String {
        guard let table = frame.table else { return "" }
        let id = frame.id > 0 ? frame.id : nextId
        nextId = max(nextId, id + 1)

        var gridXML = ""
        for col in table.columns {
            if let extLstXML = col.extLstXML {
                gridXML += "          <a:gridCol w=\"\(col.width)\">\(extLstXML)</a:gridCol>\n"
            } else {
                gridXML += "          <a:gridCol w=\"\(col.width)\"/>\n"
            }
        }

        var rowsXML = ""
        for row in table.rows {
            rowsXML += "          <a:tr h=\"\(row.height)\">\n"
            for cell in row.cells {
                rowsXML += "            <a:tc\(tableCellAttributes(cell))>\n"
                rowsXML += "              \(serializeTextBody(cell.textBody, wrappingElement: "a:txBody"))\n"
                rowsXML += "              \(cell.tcPrXML ?? "<a:tcPr/>")\n"
                if let extLstXML = cell.extLstXML {
                    rowsXML += "              \(extLstXML)\n"
                }
                rowsXML += "            </a:tc>\n"
            }
            if let extLstXML = row.extLstXML {
                rowsXML += "            \(extLstXML)\n"
            }
            rowsXML += "          </a:tr>\n"
        }

        let xfrmAttrs = xfrmTransformAttributes(
            rotation: frame.rotation, flipHorizontal: frame.flipHorizontal, flipVertical: frame.flipVertical)

        return """
              <p:graphicFrame>
                <p:nvGraphicFramePr>
                  <p:cNvPr id="\(id)" name="\(escapeXML(frame.name))"/>
                  <p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr>
                  <p:nvPr/>
                </p:nvGraphicFramePr>
                <p:xfrm\(xfrmAttrs)>
                  <a:off x="\(frame.position.x)" y="\(frame.position.y)"/>
                  <a:ext cx="\(frame.size.width)" cy="\(frame.size.height)"/>
                </p:xfrm>
                <a:graphic>
                  <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
                    <a:tbl>
                      \(table.tblPrXML ?? "<a:tblPr/>")
                      <a:tblGrid>
        \(gridXML)              </a:tblGrid>
        \(rowsXML)            </a:tbl>
                  </a:graphicData>
                </a:graphic>
              </p:graphicFrame>

        """
    }

    /// The `rowSpan`／`gridSpan`／`hMerge`／`vMerge`／`id` attributes of an
    /// `<a:tc>` opening tag (`CT_TableCell`'s attribute order), or the empty
    /// string for an ordinary cell — each is omitted at its schema default
    /// (1／1／false／false／absent), the same "no value, no attribute"
    /// convention as `xfrmTransformAttributes`, so a cell that is not part of
    /// a merge is written exactly as before (PsychQuant/pptx-swift#17).
    private static func tableCellAttributes(_ cell: TableCell) -> String {
        var attrs = ""
        if cell.rowSpan > 1 { attrs += " rowSpan=\"\(cell.rowSpan)\"" }
        if cell.gridSpan > 1 { attrs += " gridSpan=\"\(cell.gridSpan)\"" }
        if cell.horizontalMerge { attrs += " hMerge=\"1\"" }
        if cell.verticalMerge { attrs += " vMerge=\"1\"" }
        if let cellId = cell.cellId { attrs += " id=\"\(escapeXML(cellId))\"" }
        return attrs
    }

    /// `wrappingElement` defaults to `p:txBody` (`CT_Shape`'s own type, used
    /// by `p:sp`/`p:pic`). A table cell (`a:tc`, `CT_TableCell`) needs
    /// `a:txBody` instead — the *same* DrawingML `CT_TextBody` structure
    /// (`a:bodyPr`/`a:lstStyle`/`a:p`…) either way, only the wrapping
    /// element's own namespace differs (PsychQuant/pptx-swift#10: writing
    /// `p:txBody` here was a namespace error ECMA-376 does not permit for
    /// `CT_TableCell`, discovered because LibreOffice's stricter importer
    /// silently stopped rendering everything in the shape tree from that
    /// table onward once it hit the mistagged element).
    private static func serializeTextBody(_ textBody: TextBody, wrappingElement: String = "p:txBody") -> String {
        var paragraphsXML = ""
        for para in textBody.paragraphs {
            var pPrXML = ""
            if let alignment = para.properties.alignment {
                pPrXML = "<a:pPr algn=\"\(alignment.rawValue)\"/>"
            }

            var runsXML = ""
            for run in para.runs {
                var rPrAttrs = ""
                if let sz = run.properties.fontSize { rPrAttrs += " sz=\"\(sz)\"" }
                if run.properties.bold == true { rPrAttrs += " b=\"1\"" }
                if run.properties.italic == true { rPrAttrs += " i=\"1\"" }
                if let lang = run.properties.language { rPrAttrs += " lang=\"\(lang)\"" }

                var rPrChildren = ""
                if let color = run.properties.color {
                    rPrChildren = "<a:solidFill><a:srgbClr val=\"\(color)\"/></a:solidFill>"
                }
                if let font = run.properties.fontName {
                    rPrChildren += "<a:latin typeface=\"\(escapeXML(font))\"/>"
                }
                if let font = run.properties.eastAsianFontName {
                    rPrChildren += "<a:ea typeface=\"\(escapeXML(font))\"/>"
                }

                let rPrXML = rPrAttrs.isEmpty && rPrChildren.isEmpty
                    ? "<a:rPr lang=\"en-US\" dirty=\"0\"/>"
                    : "<a:rPr\(rPrAttrs)>\(rPrChildren)</a:rPr>"

                runsXML += "<a:r>\(rPrXML)<a:t>\(escapeXML(run.text))</a:t></a:r>"
            }

            if runsXML.isEmpty {
                runsXML = "<a:endParaRPr lang=\"en-US\"/>"
            }

            paragraphsXML += "<a:p>\(pPrXML)\(runsXML)</a:p>"
        }

        if paragraphsXML.isEmpty {
            paragraphsXML = "<a:p><a:endParaRPr lang=\"en-US\"/></a:p>"
        }

        return "<\(wrappingElement)>\(serializeBodyProperties(textBody.bodyProperties))<a:lstStyle/>\(paragraphsXML)</\(wrappingElement)>"
    }

    /// `a:bodyPr` from the typed fields: `wrap`, the four insets, `anchor`, and
    /// the autofit child. Default properties stay the bare `<a:bodyPr/>` the
    /// writer always produced.
    private static func serializeBodyProperties(_ properties: BodyProperties) -> String {
        var attrs = ""
        if let wrap = properties.wrap { attrs += " wrap=\"\(escapeXML(wrap))\"" }
        if let margins = properties.margins {
            if let left = margins.left { attrs += " lIns=\"\(left)\"" }
            if let top = margins.top { attrs += " tIns=\"\(top)\"" }
            if let right = margins.right { attrs += " rIns=\"\(right)\"" }
            if let bottom = margins.bottom { attrs += " bIns=\"\(bottom)\"" }
        }
        if let anchor = properties.anchor { attrs += " anchor=\"\(escapeXML(anchor))\"" }
        let autoFit: String
        switch properties.autoFit {
        case .shrinkText: autoFit = "<a:normAutofit/>"
        case .noAutoFit: autoFit = "<a:noAutofit/>"
        case .normal, nil: autoFit = ""
        }
        return autoFit.isEmpty ? "<a:bodyPr\(attrs)/>" : "<a:bodyPr\(attrs)>\(autoFit)</a:bodyPr>"
    }

    // MARK: - Media

    /// Writes each planned part under its safe part name (never the raw
    /// `MediaFile.fileName`, which could name a path outside `ppt/media/`).
    private static func writeMedia(_ media: MediaPartPlan, to dir: URL) throws {
        guard !media.parts.isEmpty else { return }
        let mediaDir = dir.appendingPathComponent("ppt/media")
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        for part in media.parts {
            try part.data.write(to: mediaDir.appendingPathComponent(part.name))
        }
    }

    // MARK: - Document Properties

    private static func writeDocProps(_ props: PresentationProperties, to dir: URL) throws {
        let docPropsDir = dir.appendingPathComponent("docProps")
        try FileManager.default.createDirectory(at: docPropsDir, withIntermediateDirectories: true)

        let coreXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
                           xmlns:dc="http://purl.org/dc/elements/1.1/"
                           xmlns:dcterms="http://purl.org/dc/terms/"
                           xmlns:dcmitype="http://purl.org/dc/dcmitype/"
                           xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
          <dc:title>\(escapeXML(props.title ?? ""))</dc:title>
          <dc:creator>\(escapeXML(props.creator ?? ""))</dc:creator>
          <dc:subject>\(escapeXML(props.subject ?? ""))</dc:subject>
          <dc:description>\(escapeXML(props.description ?? ""))</dc:description>
        </cp:coreProperties>
        """
        try coreXML.write(to: docPropsDir.appendingPathComponent("core.xml"), atomically: true, encoding: .utf8)

        let appXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties">
          <Application>PPTXSwift</Application>
        </Properties>
        """
        try appXML.write(to: docPropsDir.appendingPathComponent("app.xml"), atomically: true, encoding: .utf8)
    }

    // MARK: - Helpers

    static func escapeXML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

// MARK: - Slide image relationships

/// The image relationships of one slide part, allocated as pictures are
/// serialized: one relationship per distinct media part, `rId2` upward
/// (`rId1` is the slide layout) unless the slide carries preserved
/// relationships, whose Ids are skipped (#16). The Id a picture carried in
/// its source package (`Picture.imageRelationshipId`) is not reused — it
/// belonged to a relationship part this writer does not reproduce.
struct SlideImageRelationships {
    let media: MediaPartPlan
    private(set) var entries: [(id: String, partName: String)] = []
    /// External-link image relationships (`r:link`, `TargetMode="External"`):
    /// one per distinct link target, sharing the same Id namespace as
    /// `entries` so an `r:embed` and an `r:link` on the same slide never
    /// collide.
    private(set) var linkEntries: [(id: String, target: String)] = []
    private var idByPartName: [String: String] = [:]
    private var idByExternalTarget: [String: String] = [:]
    /// Hands out the Ids. By default `rId2` upward (`rId1` is the slide
    /// layout); the writer passes one that has already given the layout its
    /// Id and that avoids the slide's preserved relationship Ids.
    private var ids: RelationshipIdAllocator

    init(media: MediaPartPlan, ids: RelationshipIdAllocator = RelationshipIdAllocator(startingAt: 2)) {
        self.media = media
        self.ids = ids
    }

    /// The next free Id of this slide's relationships, for a relationship
    /// that is not an image (the notes page).
    mutating func allocateId() -> String {
        ids.allocate()
    }

    /// The relationship Id for the picture's media part, or nil when the
    /// picture names no media.
    ///
    /// - Throws: `PPTXError.writeError` when the picture names a media file
    ///   that `Presentation.images` does not contain — writing it would leave
    ///   an `r:embed` pointing at nothing.
    mutating func embedId(for picture: Picture) throws -> String? {
        guard let fileName = picture.mediaFileName else { return nil }
        guard let partName = media.partName(forMediaFileName: fileName) else {
            throw PPTXError.writeError(
                "圖片 id=\(picture.id)（\(picture.name)）的 media '\(fileName)' 不在 Presentation.images 中，無法寫出 image relationship"
            )
        }
        if let id = idByPartName[partName] { return id }
        let id = ids.allocate()
        idByPartName[partName] = id
        entries.append((id, partName))
        return id
    }

    /// The relationship Id for an external image link target (`r:link`), one
    /// per distinct target — pictures linking the same URL share a
    /// relationship, matching how `embedId(for:)` shares one per media part.
    mutating func linkId(for target: String) -> String {
        if let id = idByExternalTarget[target] { return id }
        let id = ids.allocate()
        idByExternalTarget[target] = id
        linkEntries.append((id, target))
        return id
    }
}
