import Foundation

extension PresentationScript {
    public struct RenderResult: Equatable, Sendable {
        /// Nil when nothing was written, because the comparison failed.
        public let written: String?
        /// Nil when no comparison was asked for, which is not the same as passing one.
        public let verified: Bool?
        /// The parts that differ from the presentation compared with.
        public let differingParts: [String]
        /// The parts the slots changed.
        public let filledParts: [String]
    }

    /// Runs the script at `script` and writes the presentation to `output`.
    ///
    /// With `reference`, nothing is written unless every part equals the
    /// reference's. The reference is read before anything is written, so it may be
    /// the output itself. The output appears complete or not at all.
    public static func render(script: URL, to output: URL, verifyAgainst reference: URL? = nil,
                              overwrite: Bool = false) throws -> RenderResult {
        let files = FileManager.default
        for input in [script] + (reference.map { [$0] } ?? []) where !files.fileExists(atPath: input.path) {
            throw PresentationScriptError.fileNotFound(input.path)
        }
        // Without following a link, which would write somewhere else.
        if let type = (try? files.attributesOfItem(atPath: output.path))?[.type] as? FileAttributeType {
            guard type == .typeRegular else { throw PresentationScriptError.outputNotAFile(output.path) }
            guard overwrite else { throw PresentationScriptError.outputExists(output.path) }
            guard output.resolvingSymlinksInPath().standardizedFileURL != script.resolvingSymlinksInPath().standardizedFileURL else {
                throw PresentationScriptError.outputIsInput(output.path)
            }
        }
        guard let source = String(data: try Data(contentsOf: script), encoding: .utf8) else {
            throw PresentationScriptError.script(line: 1, reason: .notUTF8)
        }
        let parsed = try PresentationScript(source: source)
        let filled = try parsed.filled()
        let filledParts = filled.differences(from: parsed.package)
        if let reference {
            let differing = filled.differences(from: try PackageParts(contentsOf: reference))
            guard differing.isEmpty else {
                return RenderResult(written: nil, verified: false, differingParts: differing, filledParts: filledParts)
            }
        }

        let temporary = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pptx-tmp")
        defer { try? files.removeItem(at: temporary) }
        do {
            try filled.write(to: temporary)
        } catch {
            throw PresentationScriptError.writeFailed(output.path)
        }
        // What was written is what is meant, whatever the zip library did.
        guard try PackageParts(contentsOf: temporary) == filled else { throw PresentationScriptError.writeFailed(output.path) }
        if overwrite, let existing = try? files.attributesOfItem(atPath: output.path) {
            // rename(2) replaces the file, so carry over the old one's permissions.
            if let permissions = existing[.posixPermissions] {
                try? files.setAttributes([.posixPermissions: permissions], ofItemAtPath: temporary.path)
            }
            guard rename(temporary.path, output.path) == 0 else { throw PresentationScriptError.writeFailed(output.path) }
        } else {
            do {
                // Fails when a file has appeared there in the meantime.
                try files.moveItem(at: temporary, to: output)
            } catch {
                throw PresentationScriptError.writeFailed(output.path)
            }
        }
        return RenderResult(written: output.path, verified: reference == nil ? nil : true, differingParts: [], filledParts: filledParts)
    }
}
