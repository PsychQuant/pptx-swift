import Foundation

/// A piece of a slide's text whose value the caller sets by name.
public struct TextSlot: Equatable, Sendable {
    public let name: String
    public let anchor: TextAnchor

    public init(name: String, anchor: TextAnchor) {
        self.name = name
        self.anchor = anchor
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
}

/// The text of a shape or table cell, as `PresentationScript.texts(in:)` lists it.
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
