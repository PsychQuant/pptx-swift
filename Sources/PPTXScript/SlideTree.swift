import Foundation

/// A slide part, with the shapes whose text can be read and replaced.
struct SlideTree {
    /// The text body of a shape or table cell.
    struct Frame {
        let shapeID: String
        let shapeName: String
        let placeholder: String?
        let cell: TextAnchor.Cell?
        let body: XMLRangeTree.Element
    }

    typealias Element = XMLRangeTree.Element

    let tree: XMLRangeTree

    init(_ data: Data) throws {
        tree = try XMLRangeTree([UInt8](data))
    }

    /// `p:sp` and `p:graphicFrame` elements, those inside groups included.
    private var shapes: [Element] {
        tree.root.descendants.filter { $0.matches(.presentation, "sp") || $0.matches(.presentation, "graphicFrame") }
    }

    private static func identity(of shape: Element) -> (id: String, name: String, placeholder: String?)? {
        let holder = shape.first(.presentation, "nvSpPr") ?? shape.first(.presentation, "nvGraphicFramePr")
        guard let properties = holder?.first(.presentation, "cNvPr"), let id = properties.attributes["id"] else { return nil }
        let placeholder = holder?.first(.presentation, "nvPr")?.first(.presentation, "ph")
        return (id, properties.attributes["name"] ?? "", placeholder.map { $0.attributes["idx"] ?? "0" })
    }

    private static func table(of shape: Element) -> Element? {
        shape.first(.drawing, "graphic")?.first(.drawing, "graphicData")?.first(.drawing, "tbl")
    }

    /// Every text frame, in document order.
    var frames: [Frame] {
        shapes.flatMap { shape -> [Frame] in
            guard let identity = Self.identity(of: shape) else { return [] }
            func frame(_ body: Element, _ cell: TextAnchor.Cell? = nil) -> Frame {
                Frame(shapeID: identity.id, shapeName: identity.name, placeholder: identity.placeholder, cell: cell, body: body)
            }
            if let body = shape.first(.presentation, "txBody") { return [frame(body)] }
            guard let table = Self.table(of: shape) else { return [] }
            return table.all(.drawing, "tr").enumerated().flatMap { row, element in
                element.all(.drawing, "tc").enumerated().compactMap { column, cell in
                    guard !Self.isCovered(cell), let body = cell.first(.drawing, "txBody") else { return nil }
                    return frame(body, TextAnchor.Cell(row: row + 1, column: column + 1))
                }
            }
        }
    }

    private static func isCovered(_ cell: Element) -> Bool {
        ["hMerge", "vMerge"].contains { ["1", "true"].contains(cell.attributes[$0]) }
    }

    /// The `id` of the one shape `wanted` names.
    func shapeID(of wanted: TextAnchor.Shape) throws -> String {
        let matches = shapes.compactMap(Self.identity).filter { identity in
            switch wanted {
            case .id(let id): return identity.id == id
            case .name(let name): return identity.name == name
            case .placeholder(let index): return identity.placeholder == index
            }
        }
        guard let match = matches.first else { throw Reason.noSuchShape }
        guard matches.count == 1 else { throw Reason.ambiguousShape(count: matches.count) }
        return match.id
    }

    typealias Reason = PresentationScriptError.SlotReason

    func body(shapeID: String, cell: TextAnchor.Cell?) throws -> Element {
        let matches = shapes.filter { Self.identity(of: $0)?.id == shapeID }
        guard let shape = matches.first else { throw Reason.noSuchShape }
        guard matches.count == 1 else { throw Reason.ambiguousShape(count: matches.count) }
        guard let cell else {
            guard let body = shape.first(.presentation, "txBody") else { throw Reason.noText }
            return body
        }
        guard let table = Self.table(of: shape) else { throw Reason.noSuchCell }
        let rows = table.all(.drawing, "tr")
        guard rows.indices.contains(cell.row - 1) else { throw Reason.noSuchCell }
        let cells = rows[cell.row - 1].all(.drawing, "tc")
        guard cells.indices.contains(cell.column - 1) else { throw Reason.noSuchCell }
        guard !Self.isCovered(cells[cell.column - 1]) else { throw Reason.mergedCell }
        guard let body = cells[cell.column - 1].first(.drawing, "txBody") else { throw Reason.noText }
        return body
    }

    // MARK: Text

    /// The paragraphs a slot covers: one, or all of the body's.
    func paragraphs(of body: Element, _ paragraph: Int?) throws -> [Element] {
        let all = body.all(.drawing, "p")
        guard let paragraph else {
            guard !all.isEmpty else { throw Reason.noText }
            return all
        }
        guard all.indices.contains(paragraph - 1) else { throw Reason.noSuchParagraph(count: all.count) }
        return [all[paragraph - 1]]
    }

    /// A line break inside a paragraph, as PowerPoint's own text exchange writes it.
    static let lineBreak = "\u{B}"

    func text(of paragraphs: [Element]) throws -> String {
        try paragraphs.map(text).joined(separator: "\n")
    }

    /// The text of a paragraph, fields included.
    private func text(of paragraph: Element) throws -> String {
        try paragraph.children.map { child -> String in
            if child.matches(.drawing, "br") { return Self.lineBreak }
            guard child.matches(.drawing, "r") || child.matches(.drawing, "fld"), let text = child.first(.drawing, "t") else { return "" }
            return try tree.text(of: text)
        }.joined()
    }

    /// The first thing in `paragraphs` that a plain value would lose.
    func unsupportedContent(in paragraphs: [Element]) -> String? {
        paragraphs.flatMap(\.children).first { child in
            !["pPr", "r", "br", "endParaRPr"].contains { child.matches(.drawing, $0) }
        }?.localName
    }

    /// Whether the text mixes formats, of which a new value keeps one.
    func hasMixedFormatting(_ paragraphs: [Element]) -> Bool {
        paragraphs.contains { paragraph in
            let formats = paragraph.all(.drawing, "r").map { run -> [String] in
                guard let properties = run.first(.drawing, "rPr") else { return [] }
                // Language and proofing marks do not show.
                let hidden = ["lang", "altLang", "dirty", "err", "noProof", "smtClean", "smtId"]
                return properties.attributes.filter { !hidden.contains($0.key) }.map { "\($0.key)=\($0.value)" }.sorted()
                    + [String(decoding: tree.bytes[properties.content], as: UTF8.self)]
            }
            return formats.contains { $0.filter { !$0.isEmpty } != formats[0].filter { !$0.isEmpty } }
        }
    }

    // MARK: Replacing

    struct Edit {
        let range: Range<Int>
        let bytes: [UInt8]
    }

    /// What gives `paragraphs` (all of a body's, or one) the text `value`.
    ///
    /// Line by line, a paragraph keeps its properties and takes the format of
    /// its longest run; one whose text stays the same is not touched. More
    /// lines than paragraphs repeat the last paragraph, and fewer remove the
    /// ones left over.
    func edits(settingTextOf paragraphs: [Element], to value: String) throws -> [Edit] {
        let lines = value.components(separatedBy: "\n")
        var edits: [Edit] = []
        for (paragraph, line) in zip(paragraphs, lines) where try text(of: paragraph) != line {
            edits.append(Edit(range: paragraph.range, bytes: try rewritten(paragraph, line)))
        }
        if lines.count > paragraphs.count, let last = paragraphs.last {
            let added = try lines[paragraphs.count...].flatMap { try rewritten(last, $0) }
            edits.append(Edit(range: last.range.upperBound..<last.range.upperBound, bytes: added))
        }
        for extra in paragraphs.dropFirst(lines.count) { edits.append(Edit(range: extra.range, bytes: [])) }
        return edits
    }

    /// `paragraph` with `line` as its only text.
    private func rewritten(_ paragraph: Element, _ line: String) throws -> [UInt8] {
        let prefix = paragraph.qualifiedName.dropLast(paragraph.localName.count)
        let runs = paragraph.all(.drawing, "r")
        let carrier = try runs.map { run in
            (run, try run.first(.drawing, "t").map(tree.text(of:))?.count ?? 0)
        }.max { $0.1 < $1.1 }?.0
        let end = paragraph.first(.drawing, "endParaRPr")
        /// The format under the name it needs: a run's and a paragraph end's have one type.
        func format(_ source: Element?, as name: String) -> String {
            guard let source else { return "" }
            let attributes = String(decoding: tree.bytes[source.range.lowerBound + 1 + source.qualifiedName.utf8.count..<source.range.upperBound], as: UTF8.self)
            guard !source.content.isEmpty || !attributes.hasSuffix("/>") else { return "<\(prefix)\(name)\(attributes)" }
            let closing = "</\(source.qualifiedName)"
            guard let close = attributes.range(of: closing, options: .backwards) else { return "" }
            return "<\(prefix)\(name)" + attributes[..<close.lowerBound] + "</\(prefix)\(name)" + attributes[close.upperBound...]
        }
        let runFormat = format(carrier?.first(.drawing, "rPr") ?? (carrier == nil ? end : nil), as: "rPr")
        var out = "<\(paragraph.qualifiedName)>"
        if let properties = paragraph.first(.drawing, "pPr") {
            out += String(decoding: tree.bytes[properties.range], as: UTF8.self)
        }
        for (index, part) in line.components(separatedBy: Self.lineBreak).enumerated() {
            if index > 0 { out += "<\(prefix)br>\(runFormat)</\(prefix)br>" }
            if !part.isEmpty { out += "<\(prefix)r>\(runFormat)<\(prefix)t>\(Self.escaped(part))</\(prefix)t></\(prefix)r>" }
        }
        // An emptied paragraph keeps its format here, so it can be filled again.
        out += end.map { String(decoding: tree.bytes[$0.range], as: UTF8.self) }
            ?? (line.isEmpty ? format(carrier?.first(.drawing, "rPr"), as: "endParaRPr") : "")
        return Array((out + "</\(paragraph.qualifiedName)>").utf8)
    }

    private static func escaped(_ text: String) -> String {
        // By scalar, because a combining mark after one of these makes one Character with it.
        text.unicodeScalars.map { scalar in
            switch scalar {
            case "&": return "&amp;"
            case "<": return "&lt;"
            case ">": return "&gt;"
            default: return String(scalar)
            }
        }.joined()
    }

    func applying(_ edits: [Edit]) throws -> Data {
        var out: [UInt8] = []
        var position = 0
        for edit in edits.sorted(by: { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }) {
            out += tree.bytes[position..<edit.range.lowerBound] + edit.bytes
            position = edit.range.upperBound
        }
        out += tree.bytes[position...]
        // The result must still be a well-formed part.
        _ = try XMLRangeTree(out)
        return Data(out)
    }
}

extension PresentationScriptError.SlotReason: Error {}
