import Foundation

/// What a kind of document adds to a script: the names in it, and what a slot
/// is and does.
public protocol ScriptFormat {
    /// Where a slot points, resolved against the package.
    associatedtype Target: ScriptTarget
    associatedtype SlotReason: Error, Equatable, Sendable

    /// The module the script imports.
    static var module: String { get }
    /// The function whose parameters are the slots, and the constant it fills.
    static var function: String { get }
    static var constant: String { get }
    /// Whether the script can state texts the document has to contain.
    static var canExpect: Bool { get }

    /// Throws a `SlotReason` when `target` and one of `others` hold the same content.
    static func refuseOverlap(_ target: Target, _ others: [Target]) throws
    /// The package with every target set to its value. One whose value is there
    /// already changes nothing. Throws a `PackageScriptError`.
    static func fill(_ script: PackageScript<Self>) throws -> PackageParts
}

extension ScriptFormat {
    public static var canExpect: Bool { false }
}

public protocol ScriptTarget: Codable, Equatable, Sendable {
    /// The slot's name, which is the parameter's.
    var name: String { get }
}

/// A script that carries every part of an OPC package, written out so that
/// running it gives the same parts back, with chosen contents as parameters.
///
/// The parts are carried as they are, never read into a model and written again,
/// so what no slot names stays the same byte for byte. The form is written
/// in Swift's syntax, for editors, but `init(source:)` reads it line by line and
/// nothing in it is compiled or run:
///
///     import PPTXScript
///
///     func makePresentation(
///         title: String
///     ) -> PackageParts {
///         PackageParts {
///             // @slot {"name":"title","part":"ppt/slides/slide1.xml","shape":"2"}
///             // @part {"path":"[Content_Types].xml","xml":"…"}
///         }
///     }
///
///     let presentation = makePresentation(
///         title: "Report"
///     )
public struct PackageScript<Format: ScriptFormat> {
    public typealias Failure = PackageScriptError<Format.SlotReason>

    public internal(set) var package: PackageParts
    /// Texts the document has to contain, such as the edition of a form.
    public internal(set) var expected: [String] = []
    public private(set) var targets: [Format.Target] = []
    /// The value of each slot.
    public var values: [String: String] = [:]
    /// The slots, in the order they were given.
    public var slotNames: [String] { targets.map(\.name) }

    public init(package: PackageParts, expecting expected: [String] = []) {
        self.package = package
        self.expected = expected
    }

    /// Adds a slot whose content is `value` now. Throws a `SlotReason` when it
    /// overlaps another; the caller has checked the name.
    public mutating func add(_ target: Format.Target, value: String?) throws {
        try Format.refuseOverlap(target, targets)
        targets.append(target)
        values[target.name] = value
    }

    /// The package with every slot set to its value.
    public func filled() throws -> PackageParts {
        try checkValues()
        return try Format.fill(self)
    }

    /// Refuses a value whose name no slot has, and a slot whose value was taken away.
    func checkValues() throws {
        if let name = Set(values.keys).symmetricDifference(slotNames).min() { throw Failure.valueWithoutSlot(name) }
    }

    /// Runs `body`, adding the slot's name to the reason it throws.
    public static func naming<Result>(_ name: String, _ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch let reason as Format.SlotReason {
            throw Failure.slot(name: name, reason: reason)
        }
    }
}

extension PackageScript: Equatable {}
extension PackageScript: Sendable {}

/// Why a line of a script cannot be read.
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

/// Why a document could not be turned into a script, or a script into a
/// document. Nothing is written in any of these cases.
public enum PackageScriptError<SlotReason: Error & Equatable & Sendable>: Error, Equatable, CustomStringConvertible {
    case fileNotFound(String)
    case unreadablePackage(path: String, reason: PackageReason)
    /// The package holds another kind of document, or its slides or sheets
    /// cannot be found.
    case wrongDocument(String)
    /// A text the script expects is not in the document.
    case expectedTextMissing(String)
    case slot(name: String, reason: SlotReason)
    /// A value set for a name that is no slot, or a slot left without a value.
    case valueWithoutSlot(String)
    case script(line: Int, reason: ScriptReason)
    case outputExists(String)
    case outputNotAFile(String)
    case outputIsInput(String)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .fileNotFound(let path): return "no such file: \(path)"
        case let .unreadablePackage(path, reason): return "cannot read \(path): \(reason)"
        case .wrongDocument(let path): return "not the kind of document expected: \(path)"
        case .expectedTextMissing(let text): return "the document does not contain \"\(text)\""
        case let .slot(name, reason): return "slot \(name): \(reason)"
        case .valueWithoutSlot(let name): return "no slot and value go together under the name \(name)"
        case let .script(line, reason): return "line \(line): \(reason)"
        case .outputExists(let path): return "the output exists: \(path)"
        case .outputNotAFile(let path): return "the output is not a regular file: \(path)"
        case .outputIsInput(let path): return "the output is the script itself: \(path)"
        case .writeFailed(let path): return "cannot write \(path)"
        }
    }
}
