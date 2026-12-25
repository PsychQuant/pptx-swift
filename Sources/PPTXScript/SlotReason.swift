import OPCScript

/// Why a presentation could not be turned into a script, or a script into a
/// presentation.
public typealias PresentationScriptError = PackageScriptError<TextSlotReason>

/// Why a slot cannot stand for the text its anchor names.
public enum TextSlotReason: Error, Equatable, Sendable {
    case invalidName
    case duplicateName
    /// Text that is not `<slide>:<shape>[:cell=…][:p=…]`.
    case invalidAnchor(String)
    case noSuchSlide(number: Int, count: Int)
    case noSuchShape
    case ambiguousShape(count: Int)
    /// The shape has no text frame: a picture, a connector, or a table
    /// without `cell`.
    case noText
    case noSuchCell
    /// The cell is covered by a merged one and does not show.
    case mergedCell
    case noSuchParagraph(count: Int)
    /// The text holds something a plain value would lose, by element name:
    /// `fld` (a date or slide number), an equation.
    case unsupportedContent(String)
    /// Another slot holds the same text, or part of it.
    case overlaps(String)
    /// A line break in a slot of one paragraph.
    case lineBreak
    /// A character XML cannot hold.
    case forbiddenCharacter(UInt32)
    case malformedPart(String)
}
