import Foundation

/// The names one namespace goes by: Transitional and Strict.
public struct XMLVocabulary: Sendable {
    public let namespaces: [String]

    public init(_ namespaces: String...) { self.namespaces = namespaces }

    public static let relationships = XMLVocabulary("http://schemas.openxmlformats.org/officeDocument/2006/relationships",
                                                    "http://purl.oclc.org/ooxml/officeDocument/relationships")
}

/// The elements of an XML part with the byte range each one takes up, so that a
/// change can replace exactly those bytes and leave every other one alone.
public struct XMLRangeTree {
    public final class Element {
        public let namespace: String
        public let localName: String
        /// The name as written, with its prefix.
        public let qualifiedName: String
        /// Values by name as written, decoded.
        public let attributes: [String: String]
        public fileprivate(set) var children: [Element] = []
        /// From `<` of the start tag to `>` of the end tag.
        public fileprivate(set) var range: Range<Int>
        /// Between the tags; empty for `<x/>`.
        public fileprivate(set) var content: Range<Int>
        /// The namespace of each prefix in force here; "" is the default one.
        public let bindings: [String: String]

        fileprivate init(namespace: String, localName: String, qualifiedName: String, attributes: [String: String],
                         range: Range<Int>, content: Range<Int>, bindings: [String: String]) {
            self.namespace = namespace
            self.localName = localName
            self.qualifiedName = qualifiedName
            self.attributes = attributes
            self.range = range
            self.content = content
            self.bindings = bindings
        }

        public func first(_ vocabulary: XMLVocabulary, _ name: String) -> Element? { children.first { $0.matches(vocabulary, name) } }
        public func all(_ vocabulary: XMLVocabulary, _ name: String) -> [Element] { children.filter { $0.matches(vocabulary, name) } }
        public func matches(_ vocabulary: XMLVocabulary, _ name: String) -> Bool {
            localName == name && vocabulary.namespaces.contains(namespace)
        }

        /// An attribute in a namespace, whatever its prefix.
        public func attribute(_ vocabulary: XMLVocabulary, _ name: String) -> String? {
            attributes.first { key, _ in
                let parts = key.split(separator: ":")
                return parts.count == 2 && parts[1] == name && bindings[String(parts[0])].map(vocabulary.namespaces.contains) == true
            }?.value
        }

        /// Every descendant, in document order.
        public var descendants: [Element] { children.flatMap { [$0] + $0.descendants } }
    }

    public struct Malformed: Error { public let offset: Int }

    public let bytes: [UInt8]
    public let root: Element

    /// Deeper nesting than any real part has; a stop before the stack overflows.
    private static let maximumDepth = 256

    public init(_ data: Data) throws { try self.init([UInt8](data)) }

    public init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        var parser = Parser(bytes: bytes)
        root = try parser.document(maximumDepth: Self.maximumDepth)
    }

    /// The characters directly inside `element`, with references and CDATA resolved.
    public func text(of element: Element) throws -> String {
        var out: [UInt8] = []
        var position = element.content.lowerBound
        var children = element.children[...]
        while position < element.content.upperBound {
            if let child = children.first, child.range.lowerBound == position {
                position = child.range.upperBound
                children.removeFirst()
            } else if Parser.starts(bytes, "<![CDATA[", at: position) {
                let end = try Parser.find(bytes, "]]>", from: position)
                out += bytes[(position + 9)..<end]
                position = end + 3
            } else if bytes[position] == UInt8(ascii: "<") {
                // A comment or processing instruction.
                position = try Parser.skipMarkup(bytes, at: position)
            } else {
                let end = bytes[position..<element.content.upperBound].firstIndex(of: UInt8(ascii: "<")) ?? element.content.upperBound
                out += Array(try Parser.decode(bytes[position..<end]).utf8)
                position = end
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: Editing

    public struct Edit {
        public let range: Range<Int>
        public let bytes: [UInt8]

        public init(_ range: Range<Int>, _ text: String) {
            self.range = range
            bytes = Array(text.utf8)
        }
    }

    /// The part with the bytes of each edit's range replaced. Throws when the
    /// result is no longer well formed.
    public func applying(_ edits: [Edit]) throws -> Data {
        var out: [UInt8] = []
        var position = 0
        // Edits at one place stay in the order given.
        let sorted = edits.enumerated().sorted {
            ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset) < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset)
        }
        for (_, edit) in sorted {
            guard edit.range.lowerBound >= position else { throw Malformed(offset: edit.range.lowerBound) }
            out += bytes[position..<edit.range.lowerBound] + edit.bytes
            position = edit.range.upperBound
        }
        out += bytes[position...]
        _ = try XMLRangeTree(out)
        return Data(out)
    }

    /// The part's text at `range`, as written.
    public func source(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// `text` as the content of an element.
    public static func escaped(_ text: String) -> String {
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

    /// The first character of `text` that XML 1.0 cannot hold.
    public static func forbiddenCharacter(in text: String) -> UInt32? {
        text.unicodeScalars.map(\.value).first { code in
            switch code {
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return false
            default: return true
            }
        }
    }

    // MARK: Parsing

    private struct Parser {
        let bytes: [UInt8]
        var position = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        static func starts(_ bytes: [UInt8], _ text: StaticString, at position: Int) -> Bool {
            text.withUTF8Buffer { bytes.count - position >= $0.count && bytes[position..<position + $0.count].elementsEqual($0) }
        }

        static func find(_ bytes: [UInt8], _ text: StaticString, from start: Int) throws -> Int {
            var position = start
            while position < bytes.count {
                if starts(bytes, text, at: position) { return position }
                position += 1
            }
            throw Malformed(offset: start)
        }

        /// Past the comment or processing instruction at `position`.
        static func skipMarkup(_ bytes: [UInt8], at position: Int) throws -> Int {
            if starts(bytes, "<!--", at: position) { return try find(bytes, "-->", from: position + 4) + 3 }
            if starts(bytes, "<?", at: position) { return try find(bytes, "?>", from: position + 2) + 2 }
            throw Malformed(offset: position)
        }

        /// Resolves the predefined and numeric references; a part has no others,
        /// because a document type is refused.
        static func decode(_ slice: ArraySlice<UInt8>) throws -> String {
            guard slice.contains(UInt8(ascii: "&")) else { return String(decoding: slice, as: UTF8.self) }
            var out = "", rest = slice
            while let start = rest.firstIndex(of: UInt8(ascii: "&")) {
                out += String(decoding: rest[..<start], as: UTF8.self)
                guard let end = rest[start...].firstIndex(of: UInt8(ascii: ";")) else { throw Malformed(offset: start) }
                let name = String(decoding: rest[(start + 1)..<end], as: UTF8.self)
                switch name {
                case "lt": out += "<"
                case "gt": out += ">"
                case "amp": out += "&"
                case "quot": out += "\""
                case "apos": out += "'"
                default:
                    let code = name.hasPrefix("#x") ? UInt32(name.dropFirst(2), radix: 16)
                        : name.hasPrefix("#") ? UInt32(name.dropFirst()) : nil
                    guard let scalar = code.flatMap(Unicode.Scalar.init) else { throw Malformed(offset: start) }
                    out.unicodeScalars.append(scalar)
                }
                rest = rest[(end + 1)...]
            }
            return out + String(decoding: rest, as: UTF8.self)
        }

        mutating func document(maximumDepth: Int) throws -> Element {
            if Self.starts(bytes, "\u{FEFF}", at: 0) { position = 3 }
            var root: Element?
            while position < bytes.count {
                if Self.isSpace(bytes[position]) {
                    position += 1
                } else if Self.starts(bytes, "<?", at: position) || Self.starts(bytes, "<!--", at: position) {
                    position = try Self.skipMarkup(bytes, at: position)
                } else if root == nil, bytes[position] == UInt8(ascii: "<") {
                    root = try element(bindings: ["xml": "http://www.w3.org/XML/1998/namespace"], depth: maximumDepth)
                } else {
                    throw Malformed(offset: position)
                }
            }
            guard let root else { throw Malformed(offset: 0) }
            return root
        }

        private mutating func element(bindings inherited: [String: String], depth: Int) throws -> Element {
            guard depth > 0 else { throw Malformed(offset: position) }
            let start = position
            position += 1
            let qualified = try name()
            var attributes: [String: String] = [:]
            var bindings = inherited
            var isEmpty = false
            while true {
                let before = position
                skipSpace()
                guard position < bytes.count else { throw Malformed(offset: start) }
                if bytes[position] == UInt8(ascii: ">") {
                    position += 1
                    break
                }
                if Self.starts(bytes, "/>", at: position) {
                    position += 2
                    isEmpty = true
                    break
                }
                guard position > before else { throw Malformed(offset: position) }
                let key = try name()
                skipSpace()
                guard position < bytes.count, bytes[position] == UInt8(ascii: "=") else { throw Malformed(offset: position) }
                position += 1
                skipSpace()
                guard position < bytes.count, [UInt8(ascii: "\""), UInt8(ascii: "'")].contains(bytes[position]),
                      let end = bytes[(position + 1)...].firstIndex(of: bytes[position]),
                      !bytes[position..<end].contains(UInt8(ascii: "<")) else { throw Malformed(offset: position) }
                let value = try Self.decode(bytes[(position + 1)..<end])
                position = end + 1
                guard attributes.updateValue(value, forKey: key) == nil else { throw Malformed(offset: position) }
                if key == "xmlns" { bindings[""] = value }
                if key.hasPrefix("xmlns:") { bindings[String(key.dropFirst(6))] = value }
            }
            let parts = qualified.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count <= 2, let local = parts.last, !local.isEmpty,
                  let namespace = parts.count == 2 ? bindings[parts[0]] : bindings["", default: ""] else {
                throw Malformed(offset: start)
            }
            // An attribute whose prefix nothing declares makes the part unreadable.
            for key in attributes.keys where key != "xmlns" && !key.hasPrefix("xmlns:") {
                let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 1 || (parts.count == 2 && !parts[1].isEmpty && bindings[parts[0]] != nil) else { throw Malformed(offset: start) }
            }
            let element = Element(namespace: namespace, localName: local, qualifiedName: qualified, attributes: attributes,
                                  range: start..<position, content: position..<position, bindings: bindings)
            guard !isEmpty else { return element }

            let contentStart = position
            while true {
                guard let next = bytes[position...].firstIndex(of: UInt8(ascii: "<")) else { throw Malformed(offset: start) }
                position = next
                if Self.starts(bytes, "</", at: position) {
                    let contentEnd = position
                    position += 2
                    guard try name() == qualified else { throw Malformed(offset: contentEnd) }
                    skipSpace()
                    guard position < bytes.count, bytes[position] == UInt8(ascii: ">") else { throw Malformed(offset: contentEnd) }
                    position += 1
                    element.content = contentStart..<contentEnd
                    element.range = start..<position
                    return element
                } else if Self.starts(bytes, "<![CDATA[", at: position) {
                    position = try Self.find(bytes, "]]>", from: position + 9) + 3
                } else if Self.starts(bytes, "<!", at: position) || Self.starts(bytes, "<?", at: position) {
                    position = try Self.skipMarkup(bytes, at: position)
                } else {
                    element.children.append(try self.element(bindings: bindings, depth: depth - 1))
                }
            }
        }

        private mutating func name() throws -> String {
            let start = position
            while position < bytes.count, !Self.isSpace(bytes[position]), !Self.endsName(bytes[position]) {
                position += 1
            }
            guard position > start else { throw Malformed(offset: start) }
            return String(decoding: bytes[start..<position], as: UTF8.self)
        }

        private mutating func skipSpace() {
            while position < bytes.count, Self.isSpace(bytes[position]) { position += 1 }
        }

        private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

        private static func endsName(_ byte: UInt8) -> Bool {
            switch byte {
            case UInt8(ascii: "/"), UInt8(ascii: ">"), UInt8(ascii: "="), UInt8(ascii: "<"), UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "&"): return true
            default: return false
            }
        }
    }
}
