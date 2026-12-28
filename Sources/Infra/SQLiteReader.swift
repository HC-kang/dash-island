import CryptoKit
import Foundation
import SQLite3

/// Read-only access to databases another process writes. Callers get the raw
/// handles and close them with `defer`: a wrapper that closed in `deinit` could
/// be released while a statement still reads.
enum SQLiteReader {
    /// Nil when the file cannot be opened. Close with `sqlite3_close`.
    static func open(_ file: URL, busyMilliseconds: Int32) -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let db = handle
        else {
            // SQLite hands out a handle even when opening fails.
            if let handle { sqlite3_close(handle) }
            return nil
        }
        sqlite3_busy_timeout(db, busyMilliseconds)
        return db
    }

    /// Nil when the query does not fit the schema. End with `sqlite3_finalize`.
    static func prepare(_ db: OpaquePointer, _ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        return sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK ? statement : nil
    }

    /// SQLite copies the bound text before the call returns.
    static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    @discardableResult
    static func bind(_ statement: OpaquePointer, _ index: Int32, _ text: String) -> Bool {
        sqlite3_bind_text(statement, index, text, -1, transient) == SQLITE_OK
    }

    static func bind(_ statement: OpaquePointer, _ index: Int32, _ date: Date) {
        sqlite3_bind_double(statement, index, date.timeIntervalSince1970)
    }

    /// Nil for NULL, for invalid UTF-8, and for text with a NUL inside.
    static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let bytes = sqlite3_column_text(statement, column),
              let value = String(validatingCString: UnsafeRawPointer(bytes).assumingMemoryBound(to: CChar.self)),
              value.utf8.count == sqlite3_column_bytes(statement, column)
        else { return nil }
        return value
    }

    /// Input, output, cache write and cache read, in four columns from `column`.
    static func tokens(_ statement: OpaquePointer, from column: Int32) -> UsageTokens {
        UsageTokens(input: sqlite3_column_int64(statement, column),
                    output: sqlite3_column_int64(statement, column + 1),
                    cacheWrite: sqlite3_column_int64(statement, column + 2),
                    cacheRead: sqlite3_column_int64(statement, column + 3))
    }
}

extension Data {
    /// Lowercase hex. Saved as keys in the collector database, the usage archive
    /// and Keychain service names, so the form must not change.
    var sha256Hex: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

extension URL {
    /// No part of this path is a link to somewhere else.
    var isFreeOfSymlinks: Bool {
        resolvingSymlinksInPath().standardizedFileURL.path == standardizedFileURL.path
    }
}
