import Foundation
import SQLite3

/// Minimal read-only SQLite access over the system `libsqlite3`.
///
/// Several desktop apps (Cursor, VS Code forks) keep their signed-in session
/// in a `state.vscdb`, which is an ordinary SQLite file. Reading it needs no
/// keychain prompt and no third-party dependency — just a single-column
/// lookup, which is all this wraps.
enum SQLiteRead {
    /// SQLite wants this sentinel to mark a transient string it must copy.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Runs a query and returns every row as an array of column strings.
    /// Numeric columns come back as their text form; callers parse.
    /// `immutable: false` reads a copy that has its `-wal` beside it, which the
    /// immutable URI would not look at.
    static func rows(inFile path: String, query: String, immutable: Bool = true) -> [[String?]] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        let uri = immutable ? "file:\(path)?immutable=1" : "file:\(path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        var out: [[String?]] = []
        let columns = Int(sqlite3_column_count(statement))
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [String?] = []
            for index in 0..<columns {
                if let raw = sqlite3_column_text(statement, Int32(index)) {
                    row.append(String(cString: raw))
                } else {
                    row.append(nil)
                }
            }
            out.append(row)
        }
        return out
    }

    /// Like `rows`, but every column comes back as raw bytes, for tables that
    /// keep binary blobs a text read would cut at the first zero byte.
    static func blobRows(inFile path: String, query: String, immutable: Bool = true) -> [[Data?]] {
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        let uri = immutable ? "file:\(path)?immutable=1" : "file:\(path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
        else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        var out: [[Data?]] = []
        let columns = Int(sqlite3_column_count(statement))
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Data?] = []
            for index in 0..<columns {
                let column = Int32(index)
                if sqlite3_column_type(statement, column) == SQLITE_NULL {
                    row.append(nil)
                } else if let raw = sqlite3_column_blob(statement, column) {
                    row.append(Data(bytes: raw, count: Int(sqlite3_column_bytes(statement, column))))
                } else {
                    row.append(Data())
                }
            }
            out.append(row)
        }
        return out
    }

    /// Opens `path` read-only and returns the first column of the first row,
    /// for a query bound with a single text parameter. nil on any failure —
    /// a locked or absent database must degrade, never throw.
    static func firstString(inFile path: String, query: String, bind: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        var db: OpaquePointer?
        // A live app holds a write lock; open read-only and over the immutable
        // URI so a WAL-mode file opens without needing its sidecar files.
        let uri = "file:\(path)?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }

        sqlite3_bind_text(statement, 1, bind, -1, transient)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let raw = sqlite3_column_text(statement, 0)
        else { return nil }
        return String(cString: raw)
    }
}
