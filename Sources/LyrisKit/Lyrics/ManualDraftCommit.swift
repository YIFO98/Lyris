import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A save plan is fixed *before* writing backups. An editor can move or
/// change a draft during that wait, even while the store's actor is busy.
/// Keep each displaced file until the whole plan has been verified.
struct ManualDraftCommit {
    struct Original {
        let file: URL
        let bytes: Data
    }

    let destination: URL
    let incoming: Data
    let replacing: Data?
    let retiring: [Original]

    private typealias Conflict = LyricsStore.ManualSaveConflictError
    private let fm = FileManager.default

    private func temporaryFile() -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(".lyris-\(UUID().uuidString).tmp")
    }

    static func matches(_ url: URL, _ bytes: Data) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        return (try? Data(contentsOf: url)) == bytes
    }

    /// Move a held file back only if the destination is still free.
    private static func moveExclusively(_ source: URL, to destination: URL) throws {
        #if canImport(Darwin)
        guard Darwin.renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST { throw Conflict.existingDraftChanged }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        #else
        // A link publishes the complete file in one step without replacing
        // an editor's new file. Both paths are on the same volume.
        do {
            try FileManager.default.linkItem(at: source, to: destination)
        } catch {
            if FileManager.default.fileExists(atPath: destination.path) { throw Conflict.existingDraftChanged }
            throw error
        }
        try? FileManager.default.removeItem(at: source)
        #endif
    }

    /// Never discard unknown bytes, even if another write also won the
    /// rollback race. A failed recovery leaves the original object in place.
    static func restore(_ held: URL, to original: URL) {
        do {
            try moveExclusively(held, to: original)
        } catch {
            let parent = original.deletingLastPathComponent()
            let folder = parent.deletingLastPathComponent()
                .appendingPathComponent("ManualBackups/Conflicts", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try moveExclusively(held, to: folder.appendingPathComponent(original.lastPathComponent + ".bak"))
            } catch {
                // The backup volume may itself be unavailable. Keep an
                // independent, visible copy outside the .lrc lookup namespace.
                let rescue = parent.appendingPathComponent("Recovered-\(UUID().uuidString).bak")
                try? moveExclusively(held, to: rescue)
            }
        }
    }

    func perform(validate: () throws -> Void) throws {
        let staging = temporaryFile()
        try incoming.write(to: staging, options: .atomic)
        var holdsIncoming = true
        var published = false
        var held: [(file: URL, prior: Original)] = []
        defer {
            // After a swap this name belongs to the user, not to the writer.
            if holdsIncoming { try? fm.removeItem(at: staging) }
        }

        func hold(_ prior: Original) throws {
            let file = temporaryFile()
            do {
                try fm.moveItem(at: prior.file, to: file)
            } catch {
                guard fm.fileExists(atPath: prior.file.path) else { throw Conflict.existingDraftChanged }
                throw error
            }
            held.append((file, prior))
            guard Self.matches(file, prior.bytes) else { throw Conflict.existingDraftChanged }
        }

        do {
            for prior in retiring { try hold(prior) }

            #if canImport(Darwin)
            if let replacing {
                guard Darwin.renamex_np(staging.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                    let code = errno
                    if code == ENOENT { throw Conflict.existingDraftChanged }
                    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
                holdsIncoming = false
                published = true
                held.append((staging, Original(file: destination, bytes: replacing)))
                guard Self.matches(staging, replacing) else { throw Conflict.existingDraftChanged }
            }
            #else
            // Foundation has no cross-platform exchange primitive. Quarantine
            // and check the actual file before the exclusive publish below.
            if let replacing { try hold(Original(file: destination, bytes: replacing)) }
            #endif

            if !published {
                try Self.moveExclusively(staging, to: destination)
                holdsIncoming = false
                published = true
            }
            try validate()
            guard Self.matches(destination, incoming),
                  held.allSatisfy({ Self.matches($0.file, $0.prior.bytes) }) else {
                throw Conflict.existingDraftChanged
            }
        } catch {
            if published {
                // Withdraw only this attempt. Put a third writer's edit back
                // before restoring older objects so the newest edit wins.
                let withdrawn = temporaryFile()
                if (try? fm.moveItem(at: destination, to: withdrawn)) != nil {
                    if Self.matches(withdrawn, incoming) {
                        try? fm.removeItem(at: withdrawn)
                    } else {
                        Self.restore(withdrawn, to: destination)
                    }
                }
            }
            for item in held.reversed() { Self.restore(item.file, to: item.prior.file) }
            throw error
        }

        // Every item here matched the preflight bytes that were backed up
        // (or identical to the new file). No unverified object is cleaned up.
        for item in held { try? fm.removeItem(at: item.file) }
    }
}
