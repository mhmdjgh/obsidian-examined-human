import Foundation
import SQLite3

/// Read-only check of which days are validated, straight from the selected database, so a nudge never nags
/// about a day that was already examined on another device. Reads a private temporary copy and deletes it;
/// never writes to the person's folder. Skips (nil) whenever a SQLite WAL or journal sidecar has content,
/// because the main file alone may then be out of date, and while the file is still only in iCloud.
/// Mirrors android/kotlin/.../DbProbe.kt.
enum DbProbe {
    static func validatedDates() -> [String]? {
        guard let name = DeviceSettings.name, DatabaseFiles.validName(name),
              let folder = try? FolderAccess.shared.current(), let entries = try? folder.list(),
              let entry = entries[name], entry.size > 0 else { return nil }
        for side in [name + "-wal", name + "-journal"] {
            if let sidecar = entries[side], sidecar.size != 0 { return nil }
        }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID().uuidString).db")
        defer {
            for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy.path + suffix) }
        }
        guard let bytes = try? folder.read(name), (try? bytes.write(to: copy, options: .withoutOverwriting)) != nil else { return nil }
        return query(copy.path)
    }

    static func query(_ path: String) -> [String]? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        let review = rows(db, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='eh_daily_review'")
        guard let review else { return nil }
        let sql = review.isEmpty
            ? "SELECT DISTINCT note_date AS day FROM imported_notes"
            : "SELECT note_date AS day FROM imported_notes i WHERE NOT EXISTS(SELECT 1 FROM eh_daily_review r WHERE r.date=i.note_date) "
                + "UNION SELECT date AS day FROM eh_daily_review WHERE validated=1"
        return rows(db, sql)?.sorted()
    }

    /// The first column of every row as text, or nil when the statement fails.
    private static func rows(_ db: OpaquePointer?, _ sql: String) -> [String]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var out: [String] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return out }
            guard step == SQLITE_ROW else { return nil }
            if let text = sqlite3_column_text(statement, 0) { out.append(String(cString: text)) }
        }
    }
}
