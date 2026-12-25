import Foundation

extension PackageScript {
    public struct RenderResult: Equatable, Sendable {
        /// Nil when nothing was written, because the comparison failed.
        public let written: String?
        /// Nil when no comparison was asked for, which is not the same as passing one.
        public let verified: Bool?
        /// The parts that differ from the document compared with.
        public let differingParts: [String]
        /// The parts the slots changed.
        public let filledParts: [String]
    }

    /// Runs the script at `script` and writes the document to `output`.
    ///
    /// With `reference`, nothing is written unless every part equals the
    /// reference's. The reference is read before anything is written, so it may be
    /// the output itself. The output appears complete or not at all.
    public static func render(script: URL, to output: URL, verifyAgainst reference: URL? = nil,
                              overwrite: Bool = false) throws -> RenderResult {
        let files = FileManager.default
        for input in [script] + (reference.map { [$0] } ?? []) where !files.fileExists(atPath: input.path) {
            throw Failure.fileNotFound(input.path)
        }
        try checkOutput(output, overwrite: overwrite)
        guard output.resolvingSymlinksInPath().standardizedFileURL != script.resolvingSymlinksInPath().standardizedFileURL else {
            throw Failure.outputIsInput(output.path)
        }
        guard let source = String(data: try Data(contentsOf: script), encoding: .utf8) else {
            throw Failure.script(line: 1, reason: .notUTF8)
        }
        let parsed = try PackageScript(source: source)
        let filled = try parsed.filled()
        let filledParts = filled.differences(from: parsed.package)
        if let reference {
            let differing = filled.differences(from: try package(at: reference))
            guard differing.isEmpty else {
                return RenderResult(written: nil, verified: false, differingParts: differing, filledParts: filledParts)
            }
        }

        try write(filled, to: output, overwrite: overwrite)
        return RenderResult(written: output.path, verified: reference == nil ? nil : true, differingParts: [], filledParts: filledParts)
    }

    /// Reads a package, putting `url` in what it throws.
    public static func package(at url: URL) throws -> PackageParts {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.fileNotFound(url.path) }
        do {
            return try PackageParts(contentsOf: url)
        } catch let reason as PackageReason {
            throw Failure.unreadablePackage(path: url.path, reason: reason)
        }
    }

    /// Refuses an output that is there, unless `overwrite`, or is not a file.
    static func checkOutput(_ output: URL, overwrite: Bool) throws {
        // Without following a link, which would write somewhere else.
        guard let type = (try? FileManager.default.attributesOfItem(atPath: output.path))?[.type] as? FileAttributeType else { return }
        guard type == .typeRegular else { throw Failure.outputNotAFile(output.path) }
        guard overwrite else { throw Failure.outputExists(output.path) }
    }

    /// Writes `package` to `output`, complete or not at all.
    public static func write(_ package: PackageParts, to output: URL, overwrite: Bool = false) throws {
        try checkOutput(output, overwrite: overwrite)
        let files = FileManager.default
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).opc-tmp")
        defer { try? files.removeItem(at: temporary) }
        do {
            try package.write(to: temporary)
        } catch {
            throw Failure.writeFailed(output.path)
        }
        // What was written is what is meant, whatever the zip library did.
        guard try PackageParts(contentsOf: temporary) == package else { throw Failure.writeFailed(output.path) }
        if overwrite, let existing = try? files.attributesOfItem(atPath: output.path) {
            // rename(2) replaces the file, so carry over the old one's permissions.
            if let permissions = existing[.posixPermissions] {
                try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
            guard rename(temporary.path, output.path) == 0 else { throw Failure.writeFailed(output.path) }
        } else {
            do {
                // Fails when a file has appeared there in the meantime.
                try files.moveItem(at: temporary, to: output)
            } catch {
                throw Failure.writeFailed(output.path)
            }
        }
    }
}
