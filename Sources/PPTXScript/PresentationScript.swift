import Foundation

/// A `.mpptx.swift` script: every part of a presentation, written out so that
/// running the script gives the same parts back, with chosen texts as parameters.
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
///
/// A value holds paragraphs separated by `\n` and lines within one by `\u{B}`.
public struct PresentationScript: Equatable, Sendable {
    /// Where a slot's text is, resolved against the package.
    struct Target: Codable, Equatable, Sendable {
        let name: String
        let part: String
        let shape: String
        var cell: TextAnchor.Cell?
        var paragraph: Int?
    }

    var package: PackageParts
    var targets: [Target] = []
    /// The value of each slot.
    public internal(set) var values: [String: String] = [:]
    /// The slots, in the order they were given.
    public var slotNames: [String] { targets.map(\.name) }

    // MARK: From a presentation

    public init(presentation url: URL, slots: [TextSlot] = []) throws {
        package = try PackageParts(contentsOf: url)
        let slides = try Self.slidePaths(in: package, of: url.path)
        for slot in slots {
            let name = slot.name, anchor = slot.anchor
            try Self.naming(name) {
                guard Self.isParameterName(name) else { throw Reason.invalidName }
                guard values[name] == nil else { throw Reason.duplicateName }
                guard slides.indices.contains(anchor.slide - 1) else {
                    throw Reason.noSuchSlide(number: anchor.slide, count: slides.count)
                }
                let part = slides[anchor.slide - 1]
                let slide = try Self.slide(part, in: package)
                let target = Target(name: name, part: part, shape: try slide.shapeID(of: anchor.shape),
                                    cell: anchor.cell, paragraph: anchor.paragraph)
                try Self.refuseOverlap(target, targets)
                values[name] = try slide.text(of: Self.paragraphs(of: target, in: slide))
                targets.append(target)
            }
        }
    }

    /// Every text a slot can stand for.
    public static func texts(in url: URL) throws -> [SlideText] {
        let package = try PackageParts(contentsOf: url)
        return try slidePaths(in: package, of: url.path).enumerated().flatMap { index, part -> [SlideText] in
            guard let slide = package[part].flatMap({ try? SlideTree($0) }) else { return [] }
            return try slide.frames.map { frame in
                SlideText(slide: index + 1, shapeID: frame.shapeID, shapeName: frame.shapeName, placeholder: frame.placeholder,
                          cell: frame.cell, text: try slide.text(of: frame.body.all(.drawing, "p")))
            }
        }
    }

    /// Slots over text in more than one format, of which a new value keeps one:
    /// that of the longest run.
    public var slotsWithMixedFormatting: [String] {
        targets.filter { target in
            guard let slide = try? Self.slide(target.part, in: package),
                  let paragraphs = try? Self.paragraphs(of: target, in: slide) else { return false }
            return slide.hasMixedFormatting(paragraphs)
        }.map(\.name)
    }

    // MARK: To a presentation

    /// The package with every slot's text set to its value. A slot whose value is
    /// the text already there changes nothing.
    public func filled() throws -> PackageParts {
        var out = package
        for part in Set(targets.map(\.part)) {
            var edits: [SlideTree.Edit] = []
            var tree: SlideTree?
            for target in targets where target.part == part {
                try Self.naming(target.name) {
                    let slide = try tree ?? Self.slide(part, in: package)
                    tree = slide
                    let paragraphs = try Self.paragraphs(of: target, in: slide)
                    let value = try Self.checked(values[target.name] ?? "", isParagraph: target.paragraph != nil)
                    edits += try slide.edits(settingTextOf: paragraphs, to: value)
                }
            }
            if !edits.isEmpty, let tree {
                do {
                    out[part] = try tree.applying(edits)
                } catch is XMLRangeTree.Malformed {
                    throw PresentationScriptError.slot(name: targets.first { $0.part == part }?.name ?? "", reason: .malformedPart(part))
                }
            }
        }
        return out
    }

    private static func checked(_ value: String, isParagraph: Bool) throws -> String {
        let value = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !isParagraph || !value.unicodeScalars.contains("\n") else { throw Reason.lineBreak }
        // XML 1.0 characters, and the vertical tab that stands for a line break.
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x9, 0xA, 0xB, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: continue
            default: throw Reason.forbiddenCharacter(scalar.value)
            }
        }
        return value
    }

    // MARK: Finding text

    typealias Reason = PresentationScriptError.SlotReason

    /// Runs `body`, adding the slot's name to what it throws.
    private static func naming(_ name: String, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch let reason as Reason {
            throw PresentationScriptError.slot(name: name, reason: reason)
        }
    }

    private static func slide(_ part: String, in package: PackageParts) throws -> SlideTree {
        guard let data = package[part], let slide = try? SlideTree(data) else { throw Reason.malformedPart(part) }
        return slide
    }

    private static func paragraphs(of target: Target, in slide: SlideTree) throws -> [XMLRangeTree.Element] {
        let paragraphs = try slide.paragraphs(of: slide.body(shapeID: target.shape, cell: target.cell), target.paragraph)
        if let content = slide.unsupportedContent(in: paragraphs) { throw Reason.unsupportedContent(content) }
        return paragraphs
    }

    static func refuseOverlap(_ target: Target, _ others: [Target]) throws {
        let clash = others.first { other in
            other.part == target.part && other.shape == target.shape && other.cell == target.cell
                && (other.paragraph == nil || target.paragraph == nil || other.paragraph == target.paragraph)
        }
        if let clash { throw Reason.overlaps(clash.name) }
    }

    /// The slide parts in the order they are shown.
    private static func slidePaths(in package: PackageParts, of path: String) throws -> [String] {
        func relationships(of part: String) throws -> [XMLRangeTree.Element] {
            let split = part.lastIndex(of: "/").map { part.index(after: $0) } ?? part.startIndex
            guard let data = package["\(part[..<split])_rels/\(part[split...]).rels"] else { throw PresentationScriptError.notAPresentation(path) }
            return try XMLRangeTree([UInt8](data)).root.children.filter { $0.attributes["TargetMode"] != "External" }
        }
        func resolve(_ target: String, from part: String) -> String {
            var components = target.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
            for component in (target.removingPercentEncoding ?? target).split(separator: "/") where component != "." {
                if component == ".." { _ = components.popLast() } else { components.append(String(component)) }
            }
            return components.joined(separator: "/")
        }
        do {
            guard let main = try relationships(of: "").first(where: { $0.attributes["Type"]?.hasSuffix("/officeDocument") == true })?
                .attributes["Target"].map({ resolve($0, from: "") }), let data = package[main] else {
                throw PresentationScriptError.notAPresentation(path)
            }
            let root = try XMLRangeTree([UInt8](data)).root
            guard root.matches(.presentation, "presentation") else { throw PresentationScriptError.notAPresentation(path) }
            let targets = try relationships(of: main)
            return try (root.first(.presentation, "sldIdLst")?.all(.presentation, "sldId") ?? []).map { slide in
                guard let id = slide.attribute(.relationships, "id"),
                      let target = targets.first(where: { $0.attributes["Id"] == id })?.attributes["Target"] else {
                    throw PresentationScriptError.notAPresentation(path)
                }
                return resolve(target, from: main)
            }
        } catch is XMLRangeTree.Malformed {
            throw PresentationScriptError.notAPresentation(path)
        }
    }
}
