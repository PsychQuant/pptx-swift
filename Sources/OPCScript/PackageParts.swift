import Foundation
import ZIPFoundation

/// Why a file is not a package that can be read.
public enum PackageReason: Error, Equatable, Sendable {
    case notAZip
    case damagedPart(String)
    case duplicateName(String)
    case unsafeName(String)
    case link(String)
    case tooLarge
    /// The file lists more parts than can be read: it is damaged or encrypted.
    case unreadableParts(read: Int, listed: Int)
}

/// The parts of an OPC package in the order the file stores them, as raw bytes.
///
/// Only names and contents are kept. How the zip container was packed
/// (compression, timestamps) is not, so two packages with equal parts are equal
/// here even when the files differ.
public struct PackageParts: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public let path: String
        public var data: Data

        public init(path: String, data: Data) {
            self.path = path
            self.data = data
        }
    }

    public private(set) var parts: [Part] = []

    /// Far beyond any real document; a stop for files built to exhaust memory.
    static let maximumPartCount = 50_000
    static let maximumPartBytes = 512 * 1024 * 1024
    static let maximumTotalBytes = 2 * 1024 * 1024 * 1024

    public init() {}

    /// Throws a `PackageReason`.
    public init(contentsOf url: URL) throws {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw PackageReason.notAZip
        }
        // The archive stops without a word at an entry it cannot read.
        guard let listed = try Self.listedEntryCount(of: url) else { throw PackageReason.notAZip }
        let entries = Array(archive)
        guard entries.count == listed else { throw PackageReason.unreadableParts(read: entries.count, listed: listed) }
        var total = 0
        for entry in entries where entry.type != .directory {
            guard entry.type == .file else {
                throw PackageReason.link(entry.path)
            }
            var data = Data()
            do {
                _ = try archive.extract(entry) { chunk in
                    data.append(chunk)
                    total += chunk.count
                    guard data.count <= Self.maximumPartBytes, total <= Self.maximumTotalBytes else {
                        throw PackageReason.tooLarge
                    }
                }
            } catch let error as PackageReason {
                throw error
            } catch {
                throw PackageReason.damagedPart(entry.path)
            }
            if let reason = add(Part(path: entry.path, data: data)) {
                throw reason
            }
        }
    }

    /// How many entries the end of the zip's central directory states.
    private static func listedEntryCount(of url: URL) throws -> Int? {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        func number(at position: Int, _ size: Int) -> Int? {
            guard position >= 0, position <= bytes.count - size else { return nil }
            return Int(exactly: (0..<size).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64(bytes[bytes.startIndex + position + $1]) })
        }
        // It is the last record, followed by a comment of at most 65,535 bytes.
        let last = bytes.count - 22
        guard last >= 0, let end = stride(from: last, through: max(0, last - 0xFFFF), by: -1).first(where: { number(at: $0, 4) == 0x0605_4B50 }),
              let count = number(at: end + 10, 2) else { return nil }
        // Zip64 keeps the number in a record that a locator just before points to.
        guard number(at: end - 20, 4) == 0x0706_4B50, let record = number(at: end - 12, 8), number(at: record, 4) == 0x0606_4B50 else { return count }
        return number(at: record + 32, 8)
    }

    public subscript(path: String) -> Data? {
        get { index[path].map { parts[$0].data } }
        set {
            guard let position = index[path], let newValue else { return }
            parts[position].data = newValue
        }
    }

    private var index: [String: Int] = [:]

    /// Appends a part; returns why it cannot be part of a package, if so.
    public mutating func add(_ part: Part) -> PackageReason? {
        guard !part.path.isEmpty, !part.path.hasPrefix("/"), !part.path.contains("\\"), !part.path.contains("\0"),
              !part.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { ["", ".", ".."].contains($0) })
        else { return .unsafeName(part.path) }
        guard index[part.path] == nil else { return .duplicateName(part.path) }
        guard parts.count < Self.maximumPartCount else { return .tooLarge }
        index[part.path] = parts.count
        parts.append(part)
        return nil
    }

    /// The names of the parts that are not the same in both, sorted. The order
    /// the parts are stored in means nothing in a package and does not count.
    public func differences(from other: PackageParts) -> [String] {
        Set(index.keys).union(other.index.keys).filter { self[$0] != other[$0] }.sorted()
    }

    /// Writes a new zip at `url`, which must not exist.
    public func write(to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for part in parts {
            // One date for every entry, so the same parts always give the same file.
            try archive.addEntry(with: part.path, type: .file, uncompressedSize: Int64(part.data.count),
                                 modificationDate: Date(timeIntervalSince1970: 315_619_200), compressionMethod: .deflate) { position, size in
                let start = part.data.startIndex + Int(position)
                return part.data.subdata(in: start..<start + size)
            }
        }
    }
}

// MARK: - Relationships

extension PackageParts {
    public struct Relationship: Equatable, Sendable {
        public let id: String
        public let type: String
        /// The part it leads to.
        public let part: String
    }

    /// The relationships to other parts of `part`, or of the package itself for
    /// "". Nil when there are none or they cannot be read.
    public func relationships(of part: String) -> [Relationship]? {
        let split = part.lastIndex(of: "/").map { part.index(after: $0) } ?? part.startIndex
        guard let data = self["\(part[..<split])_rels/\(part[split...]).rels"], let tree = try? XMLRangeTree(data) else { return nil }
        return tree.root.children.compactMap { element in
            guard element.attributes["TargetMode"] != "External", let id = element.attributes["Id"],
                  let target = element.attributes["Target"] else { return nil }
            return Relationship(id: id, type: element.attributes["Type"] ?? "", part: Self.resolve(target, from: part))
        }
    }

    /// The part a document opens with: the presentation, workbook or document.
    public var mainPart: String? {
        relationships(of: "")?.first { $0.type.hasSuffix("/officeDocument") }?.part
    }

    private static func resolve(_ target: String, from part: String) -> String {
        var components = target.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
        for component in (target.removingPercentEncoding ?? target).split(separator: "/") where component != "." {
            if component == ".." { _ = components.popLast() } else { components.append(String(component)) }
        }
        return components.joined(separator: "/")
    }
}
