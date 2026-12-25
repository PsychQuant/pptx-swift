import Foundation

/// The `a:xfrm` a slide's placeholders inherit from its layout and master.
///
/// `PptxWriter` replaces the package's layouts and masters with one blank
/// layout, so an inherited position has to be resolved while reading: nothing
/// in the written file could supply it later.
struct PlaceholderTransforms {
    /// One `p:sp`／`p:pic` placeholder of a layout or master.
    struct Entry {
        let type: String
        let index: String
        let xfrm: XMLElement?

        /// Placeholder types that stand in for each other between a slide, its
        /// layout and its master: a master has only title, body, dt, ftr and
        /// sldNum, and every content type takes its position from the body.
        var family: String {
            switch type {
            case "title", "ctrTitle": return "title"
            case "dt", "ftr", "sldNum", "hdr": return type
            default: return "body"
            }
        }
    }

    let layout: [Entry]
    let master: [Entry]

    /// The entries point into these documents.
    private let documents: [XMLDocument]

    init(layout: XMLDocument?, master: XMLDocument?) {
        self.layout = layout.map(Self.entries) ?? []
        self.master = master.map(Self.entries) ?? []
        documents = [layout, master].compactMap { $0 }
    }

    /// The `a:xfrm` that applies to `element`, a slide's `p:sp`／`p:pic` with
    /// none of its own, or nil when it is not a placeholder or neither the
    /// layout nor the master positions it. A placeholder the layout has no
    /// counterpart for inherits nothing, whatever the master holds.
    ///
    /// The layout's placeholder is the one with the same `idx`, or failing that
    /// the only one of the same type; the master's is the one of the same family.
    func inheritedTransform(for element: XMLElement) -> XMLElement? {
        guard let own = Self.entry(for: element) else { return nil }
        let sameType = layout.filter { $0.type == own.type }
        guard let match = layout.first(where: { $0.index == own.index && $0.family == own.family })
                ?? (sameType.count == 1 ? sameType[0] : nil) else { return nil }
        return match.xfrm ?? master.first { $0.family == match.family }?.xfrm
    }

    private static func entries(in document: XMLDocument) -> [Entry] {
        let nodes = (try? document.nodes(
            forXPath: "/*/*[local-name()='cSld']/*[local-name()='spTree']/*[local-name()='sp' or local-name()='pic']")) ?? []
        return nodes.compactMap { ($0 as? XMLElement).flatMap(entry) }
    }

    private static func entry(for element: XMLElement) -> Entry? {
        guard let ph = (try? element.nodes(forXPath: "./*/*[local-name()='nvPr']/*[local-name()='ph']"))?.first as? XMLElement
        else { return nil }
        // CT_Placeholder defaults: type="obj", idx="0".
        return Entry(
            type: ph.attribute(forName: "type")?.stringValue ?? "obj",
            index: ph.attribute(forName: "idx")?.stringValue ?? "0",
            xfrm: (try? element.nodes(forXPath: "./*[local-name()='spPr']/*[local-name()='xfrm']"))?.first as? XMLElement)
    }
}
