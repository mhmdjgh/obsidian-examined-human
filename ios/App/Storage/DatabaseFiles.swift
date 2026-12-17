import CryptoKit
import Foundation

/// A failure whose message the page shows as it is. Anything else becomes the generic storage message.
struct HostError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// One file in the chosen folder. The fingerprint changes when the file is replaced, resized or touched.
struct FileEntry: Equatable {
    let id: String
    let size: Int64
    let modified: Int64
    var fingerprint: String { "\(id):\(size):\(modified)" }
}

/// The folder operations DatabaseFiles needs. Implementations create only the exact name requested and never
/// replace an existing file, whether creating or renaming.
protocol DatabaseFolder {
    func list() throws -> [String: FileEntry]
    func read(_ name: String) throws -> Data
    func create(_ name: String, _ data: Data) throws
    func rename(_ from: String, _ to: String) throws
    func remove(_ name: String) throws
    func backups() throws -> DatabaseFolder
}

/// Only the folder the person chose; no path supplied by a note or SQL result is accepted.
/// A line-for-line port of android/java/DatabaseFiles.java (same rules, steps and messages): keep them in step.
final class DatabaseFiles {
    static let limit = 64 * 1024 * 1024
    static let backupsFolder = ".examined-human-backups"

    final class Saved {
        var backup = ""
        var warning = ""
        /// Fingerprint of the file as saved, so the page can skip re-reading it.
        var stamp = ""
        /// Milliseconds per step, for opt-in profiling in the page.
        private(set) var timings: [String: Int] = [:]
        private var mark = DispatchTime.now().uptimeNanoseconds

        func lap(_ step: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            timings[step] = Int((now - mark) / 1_000_000)
            mark = now
        }
    }

    struct Loaded {
        let bytes: Data
        let stamp: String
    }

    private static let changed = "The database changed since you opened it. Refresh and review the edit again."
    private static let raced = "Another writer changed this file. Inspect the folder before retrying."
    private let folder: DatabaseFolder

    init(_ folder: DatabaseFolder) { self.folder = folder }

    static func validName(_ name: String?) -> Bool {
        guard let name, name.utf16.count <= 180, name == javaTrim(name) else { return false }
        return matches("\\A[^/\\\\:*?\"<>|\\x00-\\x1F\\x7F]+\\.db\\z", name)
            && !matches("\\A.*\\.before-daily-import-\\d{17}\\.db\\z", name)
    }

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func guardFile(_ name: String, ownRollback: String = "") throws -> FileEntry? {
        try Self.guardFile(folder.list(), name, ownRollback)
    }

    /// Rejects a pending SQLite write, a foreign interrupted save or a case mismatch in one folder listing.
    private static func guardFile(_ entries: [String: FileEntry], _ name: String, _ ownRollback: String) throws -> FileEntry? {
        guard validName(name) else { throw HostError("Choose a local file ending in .db.") }
        for (file, item) in entries {
            if file.lowercased() == name.lowercased() && file != name { throw HostError("Use the exact database name.") }
            let wal = file.lowercased() == (name + "-wal").lowercased()
            let journal = file.lowercased() == (name + "-journal").lowercased()
            if (wal || journal) && (item.size < 0 || item.size > (wal ? 32 : 0)) {
                throw HostError("SQLite has a pending write. Close the other app and refresh. Leave journal and WAL files in place.")
            }
            if file.hasPrefix(name + ".eh-") && file.hasSuffix(".old") && file != ownRollback {
                throw HostError("An interrupted save left \(file) in your folder. Preserve both files and check them before continuing.")
            }
        }
        return entries[name]
    }

    func fingerprint(_ name: String) throws -> String {
        guard let entry = try guardFile(name) else { throw HostError("File unavailable. Choose the folder and database again.") }
        return entry.fingerprint
    }

    /// Reads the file while its fingerprint stays the same, and returns that fingerprint.
    func load(_ name: String) throws -> Loaded {
        let before = try fingerprint(name)
        let bytes = try folder.read(name)
        let after = try fingerprint(name)
        guard before == after else { throw HostError("The file changed while opening. Refresh and retry.") }
        return Loaded(bytes: bytes, stamp: after)
    }

    func read(_ name: String) throws -> Data { try load(name).bytes }

    // The folder creates only the exact name requested and never replaces a file.
    private static func createVerified(_ target: DatabaseFolder, _ name: String, _ bytes: Data, _ hash: String) throws {
        try target.create(name, bytes)
        guard try Self.hash(target.read(name)) == hash else { throw HostError("Could not verify the new file. The database was not replaced.") }
    }

    /// Nothing can lock out other writers or atomically replace a file in a shared folder, so: stage beside the
    /// original, verify, then two renames. A crash leaves a recoverable original. `stamp` is the fingerprint the
    /// page last opened or saved; when it still matches, the early content check is skipped, but the copy moved
    /// aside is always hashed against `expected` before the new file takes its place.
    func save(_ name: String, expected: String, stamp: String, bytes: Data, checksum: String, daily: Bool, keep: Int,
              checkNote: () throws -> Void) throws -> Saved {
        let result = Saved()
        guard bytes.count <= Self.limit, bytes.count >= 100, Self.hash(bytes) == checksum else {
            throw HostError("The staged database is incomplete.")
        }
        if expected.isEmpty {
            if try guardFile(name) != nil { throw HostError("That file already exists. Choose another name.") }
        } else {
            guard let current = try guardFile(name) else { throw HostError("File unavailable. Choose the folder and database again.") }
            if current.fingerprint != stamp, try Self.hash(read(name)) != expected { throw HostError(Self.changed) }
        }
        result.lap("check")
        var backups: DatabaseFolder?
        if daily && !expected.isEmpty {
            let target = try folder.backups()
            backups = target
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(identifier: "UTC")
            format.dateFormat = "yyyyMMddHHmmssSSS"
            result.backup = String(name.dropLast(3)) + ".before-daily-import-" + format.string(from: Date()) + String(name.suffix(3))
            let original = try read(name)
            guard Self.hash(original) == expected else { throw HostError("Database changed before backup.") }
            try Self.createVerified(target, result.backup, original, expected)
            result.lap("backup")
        }
        let prefix = name + ".eh-" + UUID().uuidString.lowercased()
        let temp = prefix + ".new", old = prefix + ".old"
        var moved = false
        var aside: FileEntry?
        var entries: [String: FileEntry]
        do {
            try Self.createVerified(folder, temp, bytes, checksum)
            try checkNote()
            result.lap("stage")
            if !expected.isEmpty {
                try folder.rename(name, old)
                moved = true
            }
            // Only our own .old may exist during this swap, and it must hold exactly the reviewed bytes.
            entries = try folder.list()
            if try Self.guardFile(entries, name, old) != nil { throw HostError(Self.raced) }
            if moved {
                aside = entries[old]
                guard aside != nil, try Self.hash(folder.read(old)) == expected else { throw HostError(Self.raced) }
            }
            result.lap("aside")
            try folder.rename(temp, name)
            entries = try folder.list()
            guard let saved = try Self.guardFile(entries, name, old), saved.size == Int64(bytes.count),
                  try Self.hash(folder.read(name)) == checksum else {
                throw HostError("The saved database did not pass verification.")
            }
            result.stamp = saved.fingerprint
            result.lap("swap")
        } catch {
            if moved {
                do {
                    if try folder.list()[name] != nil { throw HostError("") }
                    try folder.rename(old, name)
                } catch {
                    throw HostError("Save interrupted. The original is \(old). Keep it and inspect the folder before retrying.")
                }
            }
            // Only our own staged file is eligible.
            if (try? folder.list()[temp]) != nil, let staged = try? folder.read(temp), Self.hash(staged) == checksum {
                try? folder.remove(temp)
            }
            throw error
        }
        if moved {
            // Remove the copy moved aside only while it is still the file whose content was verified above.
            let still = entries[old]
            do {
                guard let still, let aside, still.size == aside.size, still.modified == aside.modified else { throw HostError("") }
                try folder.remove(old)
            } catch {
                result.warning = "Saved. The recovery file \(old) needs review."
            }
            result.lap("cleanup")
        }
        if let backups, keep > 0 {
            do {
                let stem = NSRegularExpression.escapedPattern(for: String(name.dropLast(3)))
                let suffix = NSRegularExpression.escapedPattern(for: String(name.suffix(3)))
                let pattern = "\\A" + stem + "\\.before-daily-import-\\d{17}" + suffix + "\\z"
                let files = try backups.list().keys.filter { Self.matches(pattern, $0, caseInsensitive: false) && $0 != result.backup }
                    .sorted(by: >)
                if files.count > keep - 1 { for file in files[(keep - 1)...] { try backups.remove(file) } }
            } catch {
                result.warning += " Saved. Older Daily backups could not all be removed."
            }
        }
        return result
    }

    static func matches(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return false }
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// java.lang.String.trim(): strips every character up to U+0020 from both ends.
    static func javaTrim(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { $0.value > 32 }), let last = scalars.lastIndex(where: { $0.value > 32 }) else { return "" }
        return String(scalars[first...last])
    }
}
