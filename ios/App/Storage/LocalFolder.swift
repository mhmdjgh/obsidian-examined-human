import Darwin
import Foundation

/// The folder the person picked in Files: On My iPhone or iCloud Drive. It creates only the exact new names
/// asked for and never replaces a file, whether creating or renaming. Reads, writes, moves and deletes are
/// coordinated with other apps and with iCloud. The iOS counterpart of android/java/LocalFolder.java.
final class LocalFolder: DatabaseFolder {
    let url: URL

    init(_ url: URL) throws {
        try Self.requireLocal(url)
        self.url = url
    }

    /// Other storage providers cannot promise the no-replace renames and immediate reads a safe save relies on.
    static func requireLocal(_ url: URL) throws {
        let path = url.resolvingSymlinksInPath().path
        guard url.isFileURL, !path.contains("/File Provider Storage/"), !path.contains("/Library/CloudStorage/") else {
            throw HostError("Choose a folder in On My iPhone or iCloud Drive.")
        }
    }

    func child(_ name: String) throws -> URL {
        if name.isEmpty || name.contains("/") || name.contains("\\") || name.contains("\0") || name == "." || name == ".." {
            throw HostError("Invalid document name.")
        }
        return url.appendingPathComponent(name, isDirectory: false)
    }

    /// Files, plus the backup folder; other folders, links and special files are left out.
    func list() throws -> [String: FileEntry] {
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path)
        var result: [String: FileEntry] = [:]
        for raw in names {
            var name = raw
            var placeholder = false
            // iCloud Drive may list a file that is not on this iPhone yet as ".name.icloud". Its size is unknown.
            if raw.hasPrefix("."), raw.hasSuffix(".icloud"), raw.count > 8 {
                name = String(raw.dropFirst().dropLast(7))
                placeholder = true
            }
            var info = stat()
            guard lstat(url.appendingPathComponent(raw).path, &info) == 0 else { continue }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFDIR {
                guard name == DatabaseFiles.backupsFolder, !placeholder else { continue }
            } else if kind != S_IFREG {
                continue
            }
            if result[name] != nil { throw HostError("Unsupported or ambiguous file in this folder.") }
            let modified = Int64(info.st_mtimespec.tv_sec) * 1000 + Int64(info.st_mtimespec.tv_nsec) / 1_000_000
            result[name] = FileEntry(id: "\(name)@\(info.st_ino)", size: placeholder ? -1 : Int64(info.st_size), modified: modified)
        }
        return result
    }

    func read(_ name: String) throws -> Data { try Self.readBounded(child(name), limit: DatabaseFiles.limit) }

    static func readBounded(_ target: URL, limit: Int) throws -> Data {
        if !FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: target)
        }
        return try coordinate(reading: target) { url in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { throw HostError("File exceeds the \(limit / 1_048_576) MiB limit.") }
                data.append(chunk)
            }
            return data
        }
    }

    func create(_ name: String, _ data: Data) throws { try Self.createNew(child(name), data) }

    /// A new file under exactly this name (O_EXCL: an existing file is never touched), flushed to storage.
    static func createNew(_ target: URL, _ data: Data) throws {
        try coordinate(writing: target, options: []) { url in
            let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            guard fd >= 0 else {
                throw HostError(errno == EEXIST ? "Could not create the exact file name. Check the folder." : "Could not write the staged file.")
            }
            var complete = false
            defer {
                close(fd)
                if !complete { unlink(url.path) }
            }
            try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < buffer.count {
                    let written = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw HostError("Could not write the staged file. Check free space and retry.")
                    }
                    offset += written
                }
            }
            // F_FULLFSYNC asks the storage itself to flush; plain fsync where that is unsupported.
            if fcntl(fd, F_FULLFSYNC) != 0 && fsync(fd) != 0 { throw HostError("Could not write the staged file.") }
            complete = true
        }
    }

    // The caller checks the target name in its own folder listing; this never replaces a file either way.
    func rename(_ from: String, _ to: String) throws {
        let source = try child(from), target = try child(to)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var outcome: Result<Void, Error>?
        coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target, options: .forReplacing,
                               error: &coordinationError) { a, b in
            outcome = Result {
                try Self.renameExclusive(a.path, b.path)
                coordinator.item(at: a, didMoveTo: b)
            }
        }
        if let outcome { return try outcome.get() }
        throw coordinationError ?? HostError("The storage provider could not safely rename the file.")
    }

    /// RENAME_EXCL (0x4 in <stdio.h>) fails when the target exists. Where a volume lacks it, a hard link is
    /// just as exclusive.
    static func renameExclusive(_ from: String, _ to: String) throws {
        if renamex_np(from, to, 0x0000_0004) == 0 { return }
        let reason = errno
        if (reason == ENOTSUP || reason == EINVAL), link(from, to) == 0 {
            if unlink(from) == 0 { return }
            unlink(to)
        }
        throw HostError("The storage provider could not safely rename the file.")
    }

    func remove(_ name: String) throws {
        try Self.coordinate(writing: child(name), options: .forDeleting) { url in
            guard unlink(url.path) == 0 else { throw HostError("Cleanup failed.") }
        }
    }

    func backups() throws -> DatabaseFolder {
        let name = DatabaseFiles.backupsFolder
        let target = try child(name)
        if try list()[name] == nil {
            try Self.coordinate(writing: target, options: []) { url in
                if mkdir(url.path, 0o755) != 0 && errno != EEXIST { throw HostError("Could not create the backup folder.") }
            }
        }
        return try LocalFolder(target)
    }

    /// Where this folder is, as the Files app names it: "iCloud Drive/Obsidian/Vault", "On My iPhone/Vault".
    var displayPath: String {
        let parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if let i = parts.firstIndex(of: "Mobile Documents"), i + 1 < parts.count {
            var rest = Array(parts.dropFirst(i + 2))
            var root = "iCloud Drive"
            let container = parts[i + 1]
            if container != "com~apple~CloudDocs" {
                // An app's own iCloud folder, such as iCloud~md~obsidian/Documents: Files shows the app's name.
                if rest.first == "Documents" { rest.removeFirst() }
                let app = container.split(separator: "~").last.map(String.init) ?? container
                root += "/" + app.prefix(1).uppercased() + app.dropFirst()
            }
            return ([root] + rest).joined(separator: "/")
        }
        let own = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if let own, parts.starts(with: own) {
            return (["On My iPhone", "Examined Human"] + parts.dropFirst(own.count)).joined(separator: "/")
        }
        if let i = parts.firstIndex(of: "Documents"), i + 1 < parts.count {
            return (["On My iPhone"] + parts.dropFirst(i + 1)).joined(separator: "/")
        }
        return "On My iPhone/" + url.lastPathComponent
    }

    static func coordinate<T>(reading target: URL, _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var outcome: Result<T, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: target, options: [.withoutChanges], error: &coordinationError) { url in
            outcome = Result { try body(url) }
        }
        if let outcome { return try outcome.get() }
        throw coordinationError ?? HostError("The file could not be opened.")
    }

    static func coordinate(writing target: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var outcome: Result<Void, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: options, error: &coordinationError) { url in
            outcome = Result { try body(url) }
        }
        if let outcome { return try outcome.get() }
        throw coordinationError ?? HostError("Could not write to the folder.")
    }
}
