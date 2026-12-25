import Foundation

/// A child of a shape tree (`p:spTree` or `p:grpSp`) pptx-swift does not
/// model as a typed structure — `mc:AlternateContent`, `p:contentPart`, or
/// any future element kind the reader does not recognize. Its exact original
/// XML is kept verbatim so a round trip never silently drops it
/// (PsychQuant/pptx-swift#9: before this, an element the reader's `switch`
/// did not name fell to `default: break` and vanished with no error).
public struct RawSlideElement: Equatable {
    /// The element's local name (`"AlternateContent"`, `"contentPart"`, …),
    /// kept for diagnostics only — every unmodeled kind is treated
    /// identically by the reader and writer.
    public var localName: String
    /// The element's exact original XML, self-contained: every namespace
    /// binding this subtree inherited (not locally re-declared on its own
    /// root) is re-declared as an `xmlns:`／`xmlns` attribute on this
    /// string's own root element, so it stays well-formed when spliced
    /// verbatim into the output slide XML — regardless of what that slide's
    /// own root happens to declare. `XMLElement.xmlString` on a node
    /// detached from its parsed document does *not* re-declare namespaces
    /// the node only inherited from an ancestor (verified empirically; not
    /// documented behavior), so a plain `element.xmlString` here would
    /// silently produce a fragment with unbound prefixes such as `mc:` the
    /// moment it left the document that happened to declare them. See
    /// `PptxReader.selfContainedXMLString(for:)` for the exact mechanism —
    /// every inherited binding is declared unconditionally, not only ones a
    /// lexical scan judges "used", because OOXML can name a namespace
    /// dependency in places a scan cannot see (e.g. `mc:Choice`'s `Requires`
    /// attribute *value* is a list of prefixes, not an element／attribute
    /// name).
    public var xml: String
    /// Every `cNvPr/@id` found anywhere inside this element's subtree
    /// (an `mc:AlternateContent` can bundle more than one — a `Choice` and
    /// a `Fallback` branch each declaring their own). Lets id allocation
    /// elsewhere on the slide avoid colliding with an id this element
    /// carries but pptx-swift cannot otherwise see (PsychQuant/pptx-swift#6's
    /// lesson: a consumer that switches on `SlideElement` without knowing
    /// about `.raw` would allocate straight through these ids).
    public var elementIds: [Int]
    /// Whether any attribute anywhere inside this element's subtree belongs
    /// to the relationships namespace (`r:id`, `r:embed`, `r:link`, …) —
    /// most commonly `p:contentPart`'s `r:id` (it names nothing else), an
    /// image inside an `mc:AlternateContent` branch, or a chart or SmartArt
    /// `p:graphicFrame`. `PptxReader` computes it from `xml`'s content.
    ///
    /// Such an element can be written when every relationship it refers to
    /// is in its slide's `Slide.preservedRelationships` (with the parts and
    /// media those point at in the presentation): `PptxWriter` writes them
    /// under their original Ids and keeps the Ids it allocates itself away
    /// from them (PsychQuant/pptx-swift#16). A reference that cannot be
    /// carried is a `Presentation.writeBlockers` entry and the save is
    /// refused — see `WriteBlocker.Reason.relationshipReference` and the
    /// note on `PptxWriter.validateSupportedContent`.
    ///
    /// What decides is `xml` itself, not this flag: a hand-built value that
    /// says `false` while `xml` does reference a relationship is checked all
    /// the same. One that says `true` while `xml` shows no such attribute
    /// (or does not parse) is refused, since there is no telling which
    /// relationship it means.
    public var referencesRelationship: Bool

    public init(localName: String, xml: String, elementIds: [Int] = [], referencesRelationship: Bool = false) {
        self.localName = localName
        self.xml = xml
        self.elementIds = elementIds
        self.referencesRelationship = referencesRelationship
    }
}

// MARK: - Embedded objects

/// 非表格 `p:graphicFrame` 裡內嵌的物件種類，依 `a:graphic/a:graphicData/@uri`
/// 判斷（#12 審查 R2 L-6：拒絕存檔的訊息要讓使用者看得懂是什麼東西）。
public enum EmbeddedObjectKind: Equatable {
    /// 圖表：`…/drawingml/2006/chart`，或 Office 2016 起的 chartex。
    case chart
    /// SmartArt：`…/drawingml/2006/diagram`。
    case smartArt
    /// OLE 物件：`…/presentationml/2006/ole`。
    case oleObject
    /// 表格：`…/drawingml/2006/table`。單獨出現的表格 graphicFrame 讀成 typed
    /// `.graphicFrame`，只有包在 `mc:AlternateContent` 等未建模元素裡時才會以
    /// 這個種類出現（#12 審查 R3 M-1'）。
    case table
    /// 其他（或讀不到 `uri`）的內嵌物件。
    case other(graphicDataURI: String?)

    /// 內容存放在簡報檔的另一個 part、graphicFrame 只以 relationship 指向它的種類
    /// （圖表、SmartArt、OLE）。表格的內容就在投影片裡；未知種類無從判斷。
    public var storesContentInAnotherPart: Bool {
        switch self {
        case .chart, .smartArt, .oleObject: return true
        case .table, .other: return false
        }
    }

    public init(graphicDataURI uri: String?) {
        switch uri {
        case "http://schemas.openxmlformats.org/drawingml/2006/chart",
             "http://purl.oclc.org/ooxml/drawingml/chart",
             "http://schemas.microsoft.com/office/drawing/2014/chartex":
            self = .chart
        case "http://schemas.openxmlformats.org/drawingml/2006/diagram",
             "http://purl.oclc.org/ooxml/drawingml/diagram":
            self = .smartArt
        case "http://schemas.openxmlformats.org/presentationml/2006/ole",
             "http://purl.oclc.org/ooxml/presentationml/ole":
            self = .oleObject
        case "http://schemas.openxmlformats.org/drawingml/2006/table",
             "http://purl.oclc.org/ooxml/drawingml/table":
            self = .table
        default:
            self = .other(graphicDataURI: uri)
        }
    }

    /// 給人看的名稱。
    public var displayName: String {
        switch self {
        case .chart: return "圖表"
        case .smartArt: return "SmartArt 圖形"
        case .oleObject: return "OLE 內嵌物件"
        case .table: return "表格"
        case .other: return "圖表、SmartArt 或 OLE 等內嵌物件"
        }
    }
}

public extension RawSlideElement {
    /// 這個未建模元素是內嵌物件時的種類：它本身是 `p:graphicFrame`，或是包著
    /// `p:graphicFrame` 的 `mc:AlternateContent`（新版 PowerPoint 常這樣包 OLE
    /// 物件）。依子樹裡第一個 `a:graphicData/@uri` 判斷；其他未建模元素為 `nil`。
    var embeddedObjectKind: EmbeddedObjectKind? {
        guard let document = try? XMLDocument(xmlString: xml, options: []) else {
            return localName == "graphicFrame" ? .other(graphicDataURI: nil) : nil
        }
        return withExtendedLifetime(document) {
            let graphicData = (try? document.nodes(forXPath: "//*[local-name()='graphicData']"))?.first as? XMLElement
            guard let graphicData else {
                return localName == "graphicFrame" ? .other(graphicDataURI: nil) : nil
            }
            return EmbeddedObjectKind(graphicDataURI: graphicData.attribute(forName: "uri")?.stringValue)
        }
    }
}
