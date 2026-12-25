import Foundation

/// A piece of a slide's text whose value the caller sets by name.
public struct TextSlot: Equatable, Sendable {
    public let name: String
    public let anchor: TextAnchor

    public init(name: String, anchor: TextAnchor) {
        self.name = name
        self.anchor = anchor
    }

    /// Parses `<name>=<anchor>`; see `TextAnchor.init(_:)`.
    public init(_ text: String) throws {
        guard let split = text.firstIndex(of: "=") else {
            throw PresentationScriptError.slot(name: text, reason: .invalidAnchor(""))
        }
        let name = String(text[..<split]), anchor = String(text[text.index(after: split)...])
        guard let parsed = TextAnchor(anchor) else {
            throw PresentationScriptError.slot(name: name, reason: .invalidAnchor(anchor))
        }
        self.init(name: name, anchor: parsed)
    }
}

/// Which text of a presentation is meant, as a person names it.
public struct TextAnchor: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case id(String)
        case name(String)
        /// The `idx` of a placeholder; "0" for one that states none.
        case placeholder(String)
    }

    /// 1-based, in the order the slides are shown.
    public let slide: Int
    public let shape: Shape
    /// 1-based row and column, for a table.
    public let cell: Cell?
    /// 1-based; nil for the whole text.
    public let paragraph: Int?

    public struct Cell: Codable, Equatable, Hashable, Sendable {
        public let row: Int
        public let column: Int

        public init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }
    }

    public init(slide: Int, shape: Shape, cell: Cell? = nil, paragraph: Int? = nil) {
        self.slide = slide
        self.shape = shape
        self.cell = cell
        self.paragraph = paragraph
    }

    /// Parses `<slide>:id=<n>`, `<slide>:name=<name>` or `<slide>:ph=<idx>`,
    /// followed by `:cell=<row>,<column>` for a table and `:p=<n>` for one
    /// paragraph.
    public init?(_ text: String) {
        func number(_ text: Substring) -> Int? { Int(text).flatMap { $0 > 0 ? $0 : nil } }
        guard let colon = text.firstIndex(of: ":"), let slide = number(text[..<colon]) else { return nil }
        var rest = text[text.index(after: colon)...]
        // From the end, because a name may hold a colon.
        func suffix(_ key: String) -> Substring? {
            guard let range = rest.range(of: key, options: .backwards),
                  rest[range.upperBound...].allSatisfy({ $0.isNumber || $0 == "," }) else { return nil }
            defer { rest = rest[..<range.lowerBound] }
            return rest[range.upperBound...]
        }
        var paragraph: Int?
        if let value = suffix(":p=") {
            guard let parsed = number(value) else { return nil }
            paragraph = parsed
        }
        var cell: Cell?
        if let value = suffix(":cell=") {
            let parts = value.split(separator: ",", omittingEmptySubsequences: false).compactMap(number)
            guard parts.count == 2 else { return nil }
            cell = Cell(row: parts[0], column: parts[1])
        }
        guard let equals = rest.firstIndex(of: "=") else { return nil }
        let value = String(rest[rest.index(after: equals)...])
        guard !value.isEmpty else { return nil }
        switch rest[..<equals] {
        case "id": self.init(slide: slide, shape: .id(value), cell: cell, paragraph: paragraph)
        case "name": self.init(slide: slide, shape: .name(value), cell: cell, paragraph: paragraph)
        case "ph": self.init(slide: slide, shape: .placeholder(value), cell: cell, paragraph: paragraph)
        default: return nil
        }
    }
}

/// Text a slot can stand for, as `PresentationScript.texts(in:)` lists it.
public struct SlideText: Codable, Equatable, Sendable {
    /// 1-based, in the order the slides are shown.
    public let slide: Int
    public let shapeID: String
    public let shapeName: String
    /// The `idx` when the shape is a placeholder.
    public let placeholder: String?
    /// 1-based row and column, for a table cell.
    public let cell: TextAnchor.Cell?
    /// Paragraphs are separated by a line feed, and lines within one by a
    /// vertical tab.
    public let text: String
}
