import XCTest
@testable import ExaminedHuman

/// A simulated storage failure (Java's IOException in android/tests/DatabaseFilesTest.java).
private struct Failure: Error {}
/// The folder contract was broken: a file would have been replaced. Never an acceptable refusal.
private struct Violation: Error {}

private final class FakeFolder: DatabaseFolder {
    let db: String
    var files: [String: Data] = [:]
    var backup: FakeFolder?
    var reads = 0
    var fail = false
    var cleanup = false

    init(_ db: String) { self.db = db }

    func list() throws -> [String: FileEntry] {
        Dictionary(uniqueKeysWithValues: files.map { ($0.key, FileEntry(id: $0.key, size: Int64($0.value.count), modified: 1)) })
    }

    func read(_ name: String) throws -> Data {
        if name == db { reads += 1 }
        guard let data = files[name] else { throw Failure() }
        return data
    }

    func create(_ name: String, _ data: Data) throws {
        guard files[name] == nil else { throw Violation() }
        files[name] = data
    }

    func rename(_ from: String, _ to: String) throws {
        if fail && from.hasSuffix(".new") { throw Failure() }
        guard files[to] == nil, let data = files.removeValue(forKey: from) else { throw Violation() }
        files[to] = data
    }

    func remove(_ name: String) throws {
        if cleanup { throw Failure() }
        files[name] = nil
    }

    func backups() throws -> DatabaseFolder {
        if backup == nil { backup = FakeFolder(db) }
        return backup!
    }
}

/// A port of android/tests/DatabaseFilesTest.java: the same steps and expectations.
final class DatabaseFilesTests: XCTestCase {
    private let db = "Test.db"
    private let a256 = Data(count: 256), b512 = Data(count: 512)

    private func refuses(_ body: () throws -> Any, file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try body()
            XCTFail("Should have been rejected", file: file, line: line)
        } catch is Violation {
            XCTFail("The folder contract was broken", file: file, line: line)
        } catch {}
    }

    func testGuardFingerprintRollbackBackupAndRetention() throws {
        let f = FakeFolder(db)
        let files = DatabaseFiles(f)
        let (A, B) = (a256, b512)
        let a = DatabaseFiles.hash(A), b = DatabaseFiles.hash(B)
        let DB = db
        let created = try files.save(DB, expected: "", stamp: "", bytes: A, checksum: a, daily: false, keep: 0) {}
        XCTAssert(f.files.count == 1 && f.files[DB] == A && f.backup == nil)
        XCTAssertEqual(created.stamp, DB + ":256:1")
        XCTAssertEqual(created.warning, "")
        refuses { try files.save(DB, expected: "", stamp: "", bytes: B, checksum: b, daily: false, keep: 0) {} }
        refuses { try files.save(DB, expected: b, stamp: "", bytes: B, checksum: b, daily: false, keep: 0) {} }
        refuses { try files.save("../bad.db", expected: "", stamp: "", bytes: B, checksum: b, daily: false, keep: 0) {} }
        // A matching fingerprint skips only the early check: the copy moved aside is still hashed.
        refuses { try files.save(DB, expected: b, stamp: created.stamp, bytes: B, checksum: b, daily: false, keep: 0) {} }
        XCTAssert(f.files.count == 1 && f.files[DB] == A)
        for ext in ["-wal", "-journal"] {
            f.files[DB + ext] = A
            let reads = f.reads
            refuses { try files.read(DB) }
            refuses { try files.save(DB, expected: a, stamp: "", bytes: B, checksum: b, daily: false, keep: 0) {} }
            refuses { try files.save(DB, expected: a, stamp: created.stamp, bytes: B, checksum: b, daily: false, keep: 0) {} }
            XCTAssertEqual(reads, f.reads)
            f.files[DB + ext] = nil
        }
        f.files[DB + ".eh-other.old"] = B
        refuses { try files.save(DB, expected: a, stamp: created.stamp, bytes: B, checksum: b, daily: false, keep: 0) {} }
        XCTAssert(f.files[DB] == A && f.files[DB + ".eh-other.old"] != nil)
        f.files[DB + ".eh-other.old"] = nil
        refuses { try files.save(DB, expected: a, stamp: "", bytes: B, checksum: b, daily: false, keep: 0) { f.files[DB] = B } }
        XCTAssert(f.files[DB] == B && f.files.count == 1)
        f.files[DB] = A
        refuses { try files.save(DB, expected: a, stamp: "", bytes: B, checksum: b, daily: false, keep: 0) { throw Failure() } }
        XCTAssert(f.files.count == 1 && f.files[DB] == A)
        f.fail = true
        refuses { try files.save(DB, expected: a, stamp: "", bytes: B, checksum: b, daily: false, keep: 0) {} }
        XCTAssert(f.files.count == 1 && f.files[DB] == A)
        f.fail = false
        // Unchanged fingerprint: the saved file is read once, to verify it, and its new stamp is returned.
        var reads = f.reads
        let fast = try files.save(DB, expected: a, stamp: DB + ":256:1", bytes: B, checksum: b, daily: false, keep: 0) {}
        XCTAssert(f.reads == reads + 1 && f.files.count == 1 && f.files[DB] == B)
        XCTAssert(fast.stamp == DB + ":512:1" && fast.warning.isEmpty && fast.timings["swap"] != nil)
        // A touched but identical file passes the content check.
        reads = f.reads
        let touched = try files.save(DB, expected: b, stamp: "stale", bytes: A, checksum: a, daily: false, keep: 0) {}
        XCTAssert(f.reads == reads + 2 && f.files.count == 1 && f.files[DB] == A && touched.stamp == DB + ":256:1")
        let backup = try XCTUnwrap(try f.backups() as? FakeFolder)
        backup.files["unrelated.db"] = B
        backup.files["Test.before-daily-import-20200101000000000.db"] = B
        var result = try files.save(DB, expected: a, stamp: "", bytes: B, checksum: b, daily: true, keep: 1) {}
        XCTAssert(f.files.count == 1 && f.files[DB] == B)
        XCTAssert(backup.files.count == 2 && backup.files[result.backup] == A && backup.files["unrelated.db"] != nil)
        backup.cleanup = true
        Thread.sleep(forTimeInterval: 0.015)
        result = try files.save(DB, expected: b, stamp: "", bytes: A, checksum: a, daily: true, keep: 1) {}
        XCTAssert(!result.warning.isEmpty && f.files[DB] == A)
        // A failed cleanup of the copy moved aside keeps it and says so.
        f.cleanup = true
        result = try files.save(DB, expected: a, stamp: DB + ":256:1", bytes: B, checksum: b, daily: false, keep: 0) {}
        XCTAssert(result.warning.contains("needs review") && f.files[DB] == B && f.files.count == 2)
    }

    func testValidNames() {
        XCTAssertTrue(DatabaseFiles.validName("EH.db"))
        XCTAssertTrue(DatabaseFiles.validName("My journal.db"))
        XCTAssertFalse(DatabaseFiles.validName("My journal.sqlite"))
        XCTAssertFalse(DatabaseFiles.validName(" EH.db"))
        XCTAssertFalse(DatabaseFiles.validName("Test.before-daily-import-20200101000000000.db"))
        XCTAssertFalse(DatabaseFiles.validName("../EH.db"))
        XCTAssertFalse(DatabaseFiles.validName("EH.db-wal"))
        XCTAssertFalse(DatabaseFiles.validName("notes.md"))
        XCTAssertFalse(DatabaseFiles.validName(nil))
    }
}

/// The real folder on this device: exclusive creation and renames, listing, and the iCloud placeholder.
final class LocalFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("eh-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCreatesReadsRenamesAndNeverReplaces() throws {
        let folder = try LocalFolder(root)
        try folder.create("EH.db", Data("first".utf8))
        XCTAssertThrowsError(try folder.create("EH.db", Data("second".utf8)))
        XCTAssertEqual(try folder.read("EH.db"), Data("first".utf8))
        try folder.create("EH.db.new", Data("next".utf8))
        XCTAssertThrowsError(try folder.rename("EH.db.new", "EH.db"), "a rename must never replace a file")
        try folder.rename("EH.db.new", "EH.db.moved")
        XCTAssertEqual(try folder.read("EH.db.moved"), Data("next".utf8))
        try folder.remove("EH.db.moved")
        XCTAssertNil(try folder.list()["EH.db.moved"])
    }

    func testListsFilesBackupsAndPlaceholders() throws {
        let folder = try LocalFolder(root)
        try folder.create("EH.db", Data(count: 300))
        _ = try folder.backups()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Other"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent(".Cloud.db.icloud"))
        let entries = try folder.list()
        XCTAssertEqual(entries["EH.db"]?.size, 300)
        XCTAssertNotNil(entries[DatabaseFiles.backupsFolder])
        XCTAssertNil(entries["Other"])
        XCTAssertEqual(entries["Cloud.db"]?.size, -1, "a file still in iCloud has no size yet")
    }

    func testRejectsUnsafeNamesAndOtherProviders() throws {
        let folder = try LocalFolder(root)
        for name in ["", ".", "..", "a/b.db", "a\\b.db"] { XCTAssertThrowsError(try folder.child(name), name) }
        XCTAssertThrowsError(try LocalFolder(URL(fileURLWithPath: "/private/var/mobile/Library/CloudStorage/Drive/Vault")))
        XCTAssertThrowsError(try LocalFolder(URL(fileURLWithPath: "/var/mobile/Containers/Shared/AppGroup/X/File Provider Storage/Vault")))
    }

    func testBoundedReadsRefuseLargeFiles() throws {
        let file = root.appendingPathComponent("big.md")
        try Data(count: 1_048_577).write(to: file)
        XCTAssertThrowsError(try LocalFolder.readBounded(file, limit: 1_048_576)) { error in
            XCTAssertEqual((error as? HostError)?.message, "File exceeds the 1 MiB limit.")
        }
        XCTAssertEqual(try LocalFolder.readBounded(file, limit: 2_097_152).count, 1_048_577)
    }
}
