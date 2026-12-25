import Foundation
import OPCScript

/// A `.mpptx.swift` script: a presentation with chosen texts as parameters.
///
/// A value holds paragraphs separated by `\n` and lines within one by `\u{B}`.
public typealias PresentationScript = PackageScript<PresentationFormat>

public enum PresentationFormat: ScriptFormat {
    public typealias SlotReason = TextSlotReason

    public static let module = "PPTXScript"
    public static let function = "makePresentation"
    public static let constant = "presentation"

    public struct Target: ScriptTarget {
        public let name: String
        let part: String
        let shape: String
        var cell: TextAnchor.Cell?
        var paragraph: Int?
    }

    public static func refuseOverlap(_ target: Target, _ others: [Target]) throws {
        let clash = others.first { other in
            other.part == target.part && other.shape == target.shape && other.cell == target.cell
                && (other.paragraph == nil || target.paragraph == nil || other.paragraph == target.paragraph)
        }
        if let clash { throw TextSlotReason.overlaps(clash.name) }
    }

    public static func fill(_ script: PresentationScript) throws -> PackageParts { try script.fillingSlides() }
}

extension PackageScript where Format == PresentationFormat {
    // MARK: From a presentation

    public init(presentation url: URL, slots: [TextSlot] = []) throws {
        self.init(package: try Self.package(at: url))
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
                let target = Format.Target(name: name, part: part, shape: try slide.shapeID(of: anchor.shape),
                                           cell: anchor.cell, paragraph: anchor.paragraph)
                try add(target, value: try slide.text(of: Self.paragraphs(of: target, in: slide)))
            }
        }
    }

    /// The text of every shape and visible table cell. One that holds a field or an
    /// equation is listed too, though a slot refuses it; a slide that cannot be
    /// parsed has no texts.
    public static func texts(in url: URL) throws -> [SlideText] {
        let package = try Self.package(at: url)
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

    fileprivate func fillingSlides() throws -> PackageParts {
        var out = package
        for part in Set(targets.map(\.part)) {
            var edits: [XMLRangeTree.Edit] = []
            var tree: SlideTree?
            for target in targets where target.part == part {
                try Self.naming(target.name) {
                    let slide = try tree ?? Self.slide(part, in: package)
                    tree = slide
                    let paragraphs = try Self.paragraphs(of: target, in: slide)
                    let value = values[target.name] ?? ""
                    guard try slide.text(of: paragraphs) != value else { return }
                    edits += try slide.edits(settingTextOf: paragraphs, to: Self.checked(value, isParagraph: target.paragraph != nil))
                }
            }
            if !edits.isEmpty, let tree {
                do {
                    out[part] = try tree.tree.applying(edits)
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
        // The vertical tab stands for a line break.
        if let code = XMLRangeTree.forbiddenCharacter(in: value.replacingOccurrences(of: SlideTree.lineBreak, with: "")) {
            throw Reason.forbiddenCharacter(code)
        }
        return value
    }

    // MARK: Finding text

    typealias Reason = TextSlotReason

    private static func slide(_ part: String, in package: PackageParts) throws -> SlideTree {
        guard let data = package[part], let slide = try? SlideTree(data) else { throw Reason.malformedPart(part) }
        return slide
    }

    private static func paragraphs(of target: Format.Target, in slide: SlideTree) throws -> [XMLRangeTree.Element] {
        let paragraphs = try slide.paragraphs(of: slide.body(shapeID: target.shape, cell: target.cell), target.paragraph)
        if let content = slide.unsupportedContent(in: paragraphs) { throw Reason.unsupportedContent(content) }
        return paragraphs
    }

    /// The slide parts in the order they are shown.
    private static func slidePaths(in package: PackageParts, of path: String) throws -> [String] {
        guard let main = package.mainPart, let tree = package[main].flatMap({ try? XMLRangeTree($0) }),
              tree.root.matches(.presentation, "presentation") else { throw PresentationScriptError.wrongDocument(path) }
        let targets = package.relationships(of: main) ?? []
        return try (tree.root.first(.presentation, "sldIdLst")?.all(.presentation, "sldId") ?? []).map { slide in
            guard let id = slide.attribute(.relationships, "id"), let target = targets.first(where: { $0.id == id }) else {
                throw PresentationScriptError.wrongDocument(path)
            }
            return target.part
        }
    }
}
