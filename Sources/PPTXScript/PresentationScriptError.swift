import Foundation

/// Why a presentation could not be turned into a script, or a script into a
/// presentation. Nothing is written in any of these cases.
public enum PresentationScriptError: Error, Equatable, CustomStringConvertible {
    public enum PackageReason: Equatable, Sendable {
        case notAZip
        case damagedPart(String)
        case duplicateName(String)
        case unsafeName(String)
        case link(String)
        case tooLarge
    }

    public enum SlotReason: Equatable, Sendable {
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

    public enum ScriptReason: Equatable, Sendable {
        case notUTF8
        case unexpectedLine
        case unknownDirective(String)
        case malformedDirective
        case malformedString
        case badPart(PackageReason)
        /// A parameter with no `// @slot` line, or the other way round.
        case unboundSlot(String)
        /// A parameter without a value in the call, or a value without a parameter.
        case missingValue(String)
        case unknownValue(String)
        case incomplete
    }

    case fileNotFound(String)
    case unreadablePackage(path: String, reason: PackageReason)
    /// The package has no presentation, or its slide list cannot be read.
    case notAPresentation(String)
    case slot(name: String, reason: SlotReason)
    case script(line: Int, reason: ScriptReason)
    case outputExists(String)
    case outputNotAFile(String)
    case outputIsInput(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .fileNotFound(let path): return "no such file: \(path)"
        case let .unreadablePackage(path, reason): return "cannot read \(path): \(reason)"
        case .notAPresentation(let path): return "not a presentation: \(path)"
        case let .slot(name, reason): return "slot \(name): \(reason)"
        case let .script(line, reason): return "line \(line): \(reason)"
        case .outputExists(let path): return "the output exists: \(path)"
        case .outputNotAFile(let path): return "the output is not a regular file: \(path)"
        case .outputIsInput(let path): return "the output is the script itself: \(path)"
        case .writeFailed(let path): return "cannot write \(path)"
        }
    }
}
