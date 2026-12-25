import Foundation

extension PackageScript {
    /// The words a parameter cannot be named without backticks.
    private static var keywords: Set<String> { [
        "as", "associatedtype", "break", "case", "catch", "class", "continue", "default", "defer", "deinit", "do", "else",
        "enum", "extension", "fallthrough", "false", "fileprivate", "for", "func", "guard", "if", "import", "in", "init",
        "inout", "internal", "is", "let", "nil", "operator", "private", "precedencegroup", "protocol", "public", "repeat",
        "rethrows", "return", "self", "static", "struct", "subscript", "super", "switch", "throw", "throws", "true", "try",
        "typealias", "var", "where", "while",
    ] }

    /// Whether `name` can be a parameter of the script.
    public static func isParameterName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || ("a"..."z").contains(first), name != "_" else { return false }
        return !keywords.contains(name) && name.unicodeScalars.allSatisfy {
            $0 == "_" || ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// One part on one line: text when it is UTF-8, base64 when it is not.
    private struct CarriedPart: Codable {
        let path: String
        var xml: String?
        var base64: String?

        init(_ part: PackageParts.Part) {
            path = part.path
            let text = String(decoding: part.data, as: UTF8.self)
            if Data(text.utf8) == part.data {
                xml = text
            } else {
                base64 = part.data.base64EncodedString()
            }
        }

        var data: Data? {
            switch (xml, base64) {
            case (let xml?, nil): return Data(xml.utf8)
            case (nil, let base64?): return Data(base64Encoded: base64)
            default: return nil
            }
        }
    }

    // MARK: Writing

    /// The script's text; the same script always gives the same text.
    public func source() throws -> String {
        try checkValues()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func directive(_ name: String, _ value: some Encodable) throws -> String {
            "        // @\(name) " + String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        var lines = ["import \(Format.module)", ""]
        lines += targets.isEmpty ? ["func \(Format.function)() -> PackageParts {"]
            : ["func \(Format.function)("] + Self.listed(slotNames.map { "\($0): String" }) + [") -> PackageParts {"]
        lines.append("    PackageParts {")
        for text in expected { lines.append(try directive("expect", text)) }
        for target in targets { lines.append(try directive("slot", target)) }
        for part in package.parts { lines.append(try directive("part", CarriedPart(part))) }
        lines += ["    }", "}", ""]
        lines += targets.isEmpty ? ["let \(Format.constant) = \(Format.function)()"]
            : ["let \(Format.constant) = \(Format.function)("] + Self.listed(slotNames.map { "\($0): \(Self.quoted(values[$0] ?? ""))" }) + [")"]
        return lines.joined(separator: "\n") + "\n"
    }

    private static func listed(_ items: [String]) -> [String] {
        items.enumerated().map { "    \($1)" + ($0 < items.count - 1 ? "," : "") }
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\\": return "\\\\"
            case "\"": return "\\\""
            case "\n": return "\\n"
            case "\r": return "\\r"
            case "\t": return "\\t"
            default:
                // Invisible characters are spelled out, so a person can see them.
                switch scalar.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse: break
                case .spaceSeparator where scalar != " ": break
                default: return String(scalar)
                }
                return "\\u{\(String(scalar.value, radix: 16, uppercase: true))}"
            }
        }.joined() + "\""
    }

    // MARK: Reading

    /// Reads a script written by `source()`, its values edited or not. Anything
    /// outside that form is refused with its line.
    public init(source: String) throws {
        package = PackageParts()
        var reader = Reader(source)
        let decoder = JSONDecoder()

        try reader.expect("import \(Format.module)")
        var parameters: [String] = []
        if try reader.next() == "func \(Format.function)(" {
            while let line = try reader.item(until: ") -> PackageParts {") {
                guard line.hasSuffix(": String"), Self.isParameterName(String(line.dropLast(8))) else { throw reader.unexpected }
                parameters.append(String(line.dropLast(8)))
                guard Set(parameters).count == parameters.count else { throw reader.unexpected }
            }
        } else if reader.line != "func \(Format.function)() -> PackageParts {" {
            throw reader.unexpected
        }
        try reader.expect("PackageParts {")
        while try reader.next(directives: true) != "}" {
            guard reader.line.hasPrefix("// @") else { throw reader.unexpected }
            let text = reader.line.dropFirst(4)
            let name = String(text.prefix { $0 != " " }), body = Data(text.dropFirst(name.count).utf8)
            switch name {
            case "expect" where Format.canExpect:
                guard let text = try? decoder.decode(String.self, from: body) else { throw reader.failure(.malformedDirective) }
                expected.append(text)
            case "slot":
                // A key the target does not have is a misspelled one, which decoding would pass over.
                guard let target = try? decoder.decode(Format.Target.self, from: body),
                      let written = try? JSONSerialization.jsonObject(with: body) as? NSDictionary,
                      let known = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(target)) as? NSDictionary,
                      written == known else { throw reader.failure(.malformedDirective) }
                guard parameters.contains(target.name), !slotNames.contains(target.name) else {
                    throw reader.failure(.unboundSlot(target.name))
                }
                try Self.naming(target.name) { try add(target, value: nil) }
            case "part":
                guard let part = try? decoder.decode(CarriedPart.self, from: body), let data = part.data else {
                    throw reader.failure(.malformedDirective)
                }
                if let reason = package.add(PackageParts.Part(path: part.path, data: data)) { throw reader.failure(.badPart(reason)) }
            default:
                throw reader.failure(.unknownDirective(name))
            }
        }
        if let unbound = parameters.first(where: { !slotNames.contains($0) }) { throw reader.failure(.unboundSlot(unbound)) }
        try reader.expect("}")

        if try reader.next() == "let \(Format.constant) = \(Format.function)(" {
            while let line = try reader.item(until: ")") {
                guard let colon = line.range(of: ": ") else { throw reader.unexpected }
                let name = String(line[..<colon.lowerBound])
                guard parameters.contains(name), values[name] == nil else { throw reader.failure(.unknownValue(name)) }
                guard let value = Self.unquoted(line[colon.upperBound...]) else { throw reader.failure(.malformedString) }
                values[name] = value
            }
        } else if reader.line != "let \(Format.constant) = \(Format.function)()" {
            throw reader.unexpected
        }
        if let missing = parameters.first(where: { values[$0] == nil }) { throw reader.failure(.missingValue(missing)) }
        guard try reader.isAtEnd() else { throw reader.unexpected }
    }

    /// The lines of a script without blank ones and ordinary comments.
    private struct Reader {
        private let lines: [String]
        private(set) var number = 0
        private(set) var line = ""

        init(_ source: String) {
            // By byte, because a carriage return and a line feed make one Character.
            lines = source.utf8.split(separator: 10, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        }

        func failure(_ reason: ScriptReason) -> Failure { .script(line: number, reason: reason) }
        var unexpected: Failure { failure(.unexpectedLine) }

        private mutating func advance(directives: Bool) throws -> Bool {
            while number < lines.count {
                // Spaces, tabs and the carriage return of a CRLF file.
                line = lines[number].trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
                number += 1
                if line.isEmpty { continue }
                guard line.hasPrefix("//") else { return true }
                // A directive that is misplaced or misspelled must not pass for a comment.
                let comment = line.drop { $0 == "/" }.drop { $0 == " " || $0 == "\t" }
                guard comment.hasPrefix("@") else { continue }
                guard directives, line.hasPrefix("// @") else { throw unexpected }
                return true
            }
            return false
        }

        @discardableResult
        mutating func next(directives: Bool = false) throws -> String {
            guard try advance(directives: directives) else { throw failure(.incomplete) }
            return line
        }

        mutating func expect(_ text: String) throws {
            guard try next() == text else { throw unexpected }
        }

        /// The next entry of a list without its comma, or nil at `end`.
        mutating func item(until end: String) throws -> String? {
            try next() == end ? nil : line.hasSuffix(",") ? String(line.dropLast()) : line
        }

        mutating func isAtEnd() throws -> Bool { try !advance(directives: false) }
    }

    /// The value of a Swift string literal on one line, without interpolation.
    private static func unquoted(_ literal: Substring) -> String? {
        var scalars = literal.unicodeScalars[...]
        guard scalars.popFirst() == "\"" else { return nil }
        var out = String.UnicodeScalarView()
        while let scalar = scalars.popFirst() {
            if scalar == "\"" { return scalars.isEmpty ? String(out) : nil }
            guard scalar == "\\" else {
                out.append(scalar)
                continue
            }
            switch scalars.popFirst() {
            case "\\": out.append("\\")
            case "\"": out.append("\"")
            case "'": out.append("'")
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "t": out.append("\t")
            case "0": out.append("\0")
            case "u":
                guard scalars.popFirst() == "{", let end = scalars.firstIndex(of: "}"), let code = UInt32(String(scalars[..<end]), radix: 16),
                      let decoded = Unicode.Scalar(code) else { return nil }
                out.append(decoded)
                scalars = scalars[scalars.index(after: end)...]
            default: return nil
            }
        }
        return nil
    }
}
