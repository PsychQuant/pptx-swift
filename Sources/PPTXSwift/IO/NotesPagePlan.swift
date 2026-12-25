import Foundation

/// The parts `PptxWriter` writes for speaker notes: one notes page per slide
/// that has notes, and the notes master every notes page needs.
///
/// PowerPoint finds a slide's notes through relationships only: the slide
/// points at its notes page, the page back at the slide and at the notes
/// master, and `p:notesMasterIdLst` names the master. A missing link is a
/// repair prompt or lost notes, so everything that names these parts is
/// built here.
struct NotesPagePlan {
    struct Page {
        /// Part name below `ppt/`.
        let partName: String
        /// 1-based number of the slide it belongs to.
        let slideNumber: Int
        let text: String
    }

    let pages: [Page]
    /// First relationship id of `presentation.xml` that no slide takes
    /// (`rId1` is the slide master, `rId2` the theme, slides from `rId3`).
    private let masterRelationshipId: String

    init(_ presentation: Presentation) {
        pages = presentation.slides.enumerated()
            .filter { !($0.element.notes ?? "").isEmpty }
            .enumerated()
            .map { number, slide in
                Page(partName: "notesSlides/notesSlide\(number + 1).xml",
                     slideNumber: slide.offset + 1, text: slide.element.notes ?? "")
            }
        masterRelationshipId = "rId\(presentation.slides.count + 3)"
    }

    func page(forSlideAt index: Int) -> Page? {
        pages.first { $0.slideNumber == index + 1 }
    }

    // MARK: - Names

    static let themeFileName = "theme2.xml"
    private static let masterPartName = "notesMasters/notesMaster1.xml"
    private static let relationshipBase = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let pageRelationshipType = relationshipBase + "/notesSlide"

    /// Every part's name below `ppt/` and its content type.
    var contentTypes: [(name: String, contentType: String)] {
        guard !pages.isEmpty else { return [] }
        let presentationML = "application/vnd.openxmlformats-officedocument.presentationml"
        return [(Self.masterPartName, "\(presentationML).notesMaster+xml"),
                ("theme/\(Self.themeFileName)", "application/vnd.openxmlformats-officedocument.theme+xml")]
            + pages.map { ($0.partName, "\(presentationML).notesSlide+xml") }
    }

    // MARK: - presentation.xml

    /// `p:notesMasterIdLst`, which comes right after `p:sldMasterIdLst`.
    var masterListXML: String {
        pages.isEmpty ? "" : """
          <p:notesMasterIdLst>
            <p:notesMasterId r:id="\(masterRelationshipId)"/>
          </p:notesMasterIdLst>

        """
    }

    var presentationRelationshipXML: String {
        pages.isEmpty ? "" : "  <Relationship Id=\"\(masterRelationshipId)\" Type=\"\(Self.relationshipBase)/notesMaster\" Target=\"\(Self.masterPartName)\"/>\n"
    }

    // MARK: - Parts

    /// The notes master, the notes pages and their relationship parts, by
    /// name below `ppt/`. The theme part is `PptxWriter`'s.
    var parts: [(name: String, xml: String)] {
        guard !pages.isEmpty else { return [] }
        var parts = [
            (name: Self.masterPartName, xml: Self.masterXML),
            (name: "notesMasters/_rels/notesMaster1.xml.rels",
             xml: Self.relationships([("theme", "../theme/\(Self.themeFileName)")])),
        ]
        for (number, page) in pages.enumerated() {
            parts.append((name: page.partName, xml: Self.pageXML(page)))
            parts.append((name: "notesSlides/_rels/notesSlide\(number + 1).xml.rels", xml: Self.relationships([
                ("notesMaster", "../\(Self.masterPartName)"),
                ("slide", "../slides/slide\(page.slideNumber).xml"),
            ])))
        }
        return parts
    }

    private static func relationships(_ targets: [(type: String, target: String)]) -> String {
        let entries = targets.enumerated().map { index, entry in
            "  <Relationship Id=\"rId\(index + 1)\" Type=\"\(relationshipBase)/\(entry.type)\" Target=\"\(entry.target)\"/>\n"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(entries.joined())</Relationships>
        """
    }

    private static let namespaces = """
    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
    xmlns:r="\(relationshipBase)" \
    xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
    """

    /// The slide image and the notes text; a page inherits their position
    /// from the master.
    private static func pageXML(_ page: Page) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <p:notes \(namespaces)>
          <p:cSld>
            <p:spTree>
              <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
              <p:grpSpPr/>
              <p:sp>
                <p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg"/></p:nvPr></p:nvSpPr>
                <p:spPr/>
              </p:sp>
              <p:sp>
                <p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" idx="1"/></p:nvPr></p:nvSpPr>
                <p:spPr/>
                <p:txBody><a:bodyPr/><a:lstStyle/>\(paragraphs(page.text))</p:txBody>
              </p:sp>
            </p:spTree>
          </p:cSld>
          <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
        </p:notes>
        """
    }

    /// One `a:p` per line. Every line ending counts as one break, the vertical
    /// tab PowerPoint uses for a soft break included; other characters XML 1.0
    /// has no way to write are left out.
    private static func paragraphs(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{0B}", with: "\n")
            .components(separatedBy: "\n")
            .map { line -> String in
                let writable = String(String.UnicodeScalarView(line.unicodeScalars.filter(isXMLCharacter)))
                return writable.isEmpty
                    ? "<a:p/>"
                    : "<a:p><a:r><a:rPr/><a:t>\(PptxWriter.escapeXML(writable))</a:t></a:r></a:p>"
            }
            .joined()
    }

    /// `Char` of XML 1.0.
    private static func isXMLCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return true
        default: return false
        }
    }

    /// PowerPoint's default notes page: portrait 7.5 × 10 in, the slide image
    /// above, the notes below. `p:notesSz` is the slide size turned around, so
    /// for another slide size the two boxes keep these positions.
    private static let masterXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:notesMaster \(namespaces)>
      <p:cSld>
        <p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>
        <p:spTree>
          <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
          <p:grpSpPr/>
          <p:sp>
            <p:nvSpPr><p:cNvPr id="2" name="Slide Image Placeholder 1"/><p:cNvSpPr><a:spLocks noGrp="1" noRot="1" noChangeAspect="1"/></p:cNvSpPr><p:nvPr><p:ph type="sldImg" idx="2"/></p:nvPr></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="685800" y="1143000"/><a:ext cx="5486400" cy="3086100"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/><a:ln w="12700"><a:solidFill><a:prstClr val="black"/></a:solidFill></a:ln></p:spPr>
          </p:sp>
          <p:sp>
            <p:nvSpPr><p:cNvPr id="3" name="Notes Placeholder 2"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr><p:nvPr><p:ph type="body" sz="quarter" idx="3"/></p:nvPr></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="685800" y="4400550"/><a:ext cx="5486400" cy="3600450"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
            <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:pPr lvl="0"/><a:endParaRPr lang="en-US"/></a:p></p:txBody>
          </p:sp>
        </p:spTree>
      </p:cSld>
      <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
      <p:notesStyle><a:lvl1pPr><a:defRPr sz="1200"><a:solidFill><a:schemeClr val="tx1"/></a:solidFill><a:latin typeface="+mn-lt"/><a:ea typeface="+mn-ea"/><a:cs typeface="+mn-cs"/></a:defRPr></a:lvl1pPr></p:notesStyle>
    </p:notesMaster>
    """
}
