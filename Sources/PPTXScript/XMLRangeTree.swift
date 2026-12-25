/// The elements of an XML part with the byte range each one takes up, so that a
/// change can replace exactly those bytes and leave every other one alone.
struct XMLRangeTree {
    final class Element {
        let namespace: String
        let localName: String
        /// The name as written, with its prefix.
        let qualifiedName: String
        /// Values by name as written, decoded.
        let attributes: [String: String]
        fileprivate(set) var children: [Element] = []
        /// From `<` of the start tag to `>` of the end tag.
        fileprivate(set) var range: Range<Int>
        /// Between the tags; empty for `<x/>`.
        fileprivate(set) var content: Range<Int>
        /// The namespace of each prefix in force here.
        fileprivate let bindings: [String: String]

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

        func first(_ vocabulary: Vocabulary, _ name: String) -> Element? { children.first { $0.matches(vocabulary, name) } }
        func all(_ vocabulary: Vocabulary, _ name: String) -> [Element] { children.filter { $0.matches(vocabulary, name) } }
        func matches(_ vocabulary: Vocabulary, _ name: String) -> Bool {
            localName == name && vocabulary.namespaces.contains(namespace)
        }

        /// An attribute in a namespace, whatever its prefix.
        func attribute(_ vocabulary: Vocabulary, _ name: String) -> String? {
            attributes.first { key, _ in
                let parts = key.split(separator: ":")
                return parts.count == 2 && parts[1] == name && bindings[String(parts[0])].map(vocabulary.namespaces.contains) == true
            }?.value
        }

        /// Every descendant, in document order.
        var descendants: [Element] { children.flatMap { [$0] + $0.descendants } }
    }

    /// The Transitional and Strict names of a namespace.
    enum Vocabulary {
        case drawing, presentation, relationships

        var namespaces: [String] {
            switch self {
            case .drawing: return ["http://schemas.openxmlformats.org/drawingml/2006/main", "http://purl.oclc.org/ooxml/drawingml/main"]
            case .presentation: return ["http://schemas.openxmlformats.org/presentationml/2006/main", "http://purl.oclc.org/ooxml/presentationml/main"]
            case .relationships: return ["http://schemas.openxmlformats.org/officeDocument/2006/relationships", "http://purl.oclc.org/ooxml/officeDocument/relationships"]
            }
        }
    }

    struct Malformed: Error { let offset: Int }

    let bytes: [UInt8]
    let root: Element

    /// Deeper nesting than any real part has; a stop before the stack overflows.
    private static let maximumDepth = 256

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        var parser = Parser(bytes: bytes)
        root = try parser.document(maximumDepth: Self.maximumDepth)
    }

    /// The characters directly inside `element`, with references and CDATA resolved.
    func text(of element: Element) throws -> String {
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
