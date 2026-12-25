import Foundation

/// Keeps text runs that hold only white space through `XMLDocument`.
///
/// macOS's `XMLDocument` drops a text node that is nothing but white space,
/// whatever its parse options (measured for Word in ooxml-swift's
/// `WhitespaceOverlay`). PowerPoint writes such runs all the time: a space
/// between a bold and a plain word is its own `<a:r><a:t> </a:t></a:r>`, so
/// reading it back as an empty run joined the two words.
///
/// The text is marked before parsing and the mark is taken off wherever the
/// text, or the XML around it, leaves the parsed document.
enum BlankText {
    /// U+10FFFD, the last private-use character: valid in XML and with no
    /// meaning of its own. It only counts as the mark when nothing but white
    /// space follows it in the same element.
    static let mark = "\u{10FFFD}"

    private static let blankTextElement = try! NSRegularExpression(
        pattern: #"(<(?:[A-Za-z_][\w.\-]*:)?t(?:\s[^<>]*)?(?<!/)>)([ \t\r\n]+)(?=</(?:[A-Za-z_][\w.\-]*:)?t\s*>)"#)
    private static let markedTextElement = try! NSRegularExpression(
        pattern: #"(<(?:[A-Za-z_][\w.\-]*:)?t(?:\s[^<>]*)?(?<!/)>)\x{10FFFD}([ \t\r\n]+)(?=</(?:[A-Za-z_][\w.\-]*:)?t\s*>)"#)

    private static let declaredEncoding = try! NSRegularExpression(
        pattern: #"^\x{FEFF}?<\?xml\s[^>]*?\bencoding\s*=\s*["']([^"']*)["']"#)

    /// `xml` with every white-space-only `t` element marked. A document in
    /// another encoding than UTF-8, the only one PowerPoint writes, is returned
    /// as it is; one that only declares another would read the mark's bytes as
    /// other characters.
    static func protected(_ xml: Data) -> Data {
        guard let text = String(data: xml, encoding: .utf8) else { return xml }
        let start = NSRange(text.startIndex..., in: text)
        if let declaration = declaredEncoding.firstMatch(in: text, range: start),
           let name = Range(declaration.range(at: 1), in: text), text[name].lowercased() != "utf-8" { return xml }
        let marked = blankTextElement.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1\(mark)$2")
        return Data(marked.utf8)
    }

    /// The content of a `t` element without the mark.
    static func restored(_ text: String) -> String {
        guard text.unicodeScalars.first == mark.unicodeScalars.first else { return text }
        let rest = text.unicodeScalars.dropFirst()
        guard !rest.isEmpty, rest.allSatisfy({ " \t\r\n".unicodeScalars.contains($0) }) else { return text }
        return String(String.UnicodeScalarView(rest))
    }

    /// Serialized XML without the mark.
    static func restored(inXML xml: String) -> String {
        guard xml.unicodeScalars.contains(mark.unicodeScalars.first!) else { return xml }
        return markedTextElement.stringByReplacingMatches(
            in: xml, range: NSRange(xml.startIndex..., in: xml), withTemplate: "$1$2")
    }
}
