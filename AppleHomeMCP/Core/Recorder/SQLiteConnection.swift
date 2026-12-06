import Foundation
import SQLite3

/// A value bound to a statement parameter or read from a result column.
enum SQLiteValue: Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)

    static func optional(_ text: String?) -> SQLiteValue {
        text.map(SQLiteValue.text) ?? .null
    }
}

/// One row of a result, read by column index.
struct SQLiteRow {
    fileprivate let statement: OpaquePointer

    func isNull(_ column: Int32) -> Bool {
        sqlite3_column_type(statement, column) == SQLITE_NULL
    }

    func int(_ column: Int32) -> Int64 {
        sqlite3_column_int64(statement, column)
    }

    func optionalInt(_ column: Int32) -> Int64? {
        isNull(column) ? nil : int(column)
    }

    func text(_ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    /// The column in whichever storage class SQLite holds it.
    func value(_ column: Int32) -> SQLiteValue {
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, column))
        case SQLITE_TEXT:
            return .text(text(column) ?? "")
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let bytes = sqlite3_column_blob(statement, column) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default:
            return .null
        }
    }
}

/// A thin wrapper over one SQLite connection. Values reach SQL only as bound
/// parameters. Not thread-safe: `EventStore` serialises every call.
final class SQLiteConnection {
    private var handle: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]

    /// Tells SQLite to copy bound text and blobs before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens the file at `path`, creating it if needed, or a private in-memory database for nil.
    init(path: String?) throws {
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(path ?? ":memory:", &opened, flags, nil)
        guard code == SQLITE_OK, let opened else {
            let detail = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(opened)
            throw RecorderError.database(operation: "open", code: code, detail: detail)
        }
        handle = opened
        sqlite3_busy_timeout(opened, 5000)
    }

    deinit {
        close()
    }

    var isOpen: Bool { handle != nil }

    func close() {
        for statement in cache.values {
            sqlite3_finalize(statement)
        }
        cache.removeAll()
        if let handle {
            sqlite3_close(handle)
        }
        handle = nil
    }

    /// Rows changed by the last insert, update or delete.
    var changes: Int {
        handle.map { Int(sqlite3_changes($0)) } ?? 0
    }

    var lastInsertRowID: Int64 {
        handle.map { sqlite3_last_insert_rowid($0) } ?? 0
    }

    /// Runs one statement. `sql` must be text fixed in the source; every value goes
    /// through `bindings`. With `cached`, the prepared statement is kept for reuse.
    func run(_ sql: String, _ bindings: [SQLiteValue] = [], operation: String, cached: Bool = false,
             row: ((SQLiteRow) throws -> Void)? = nil) throws {
        guard let handle else { throw RecorderError.closed }
        let statement = try prepare(sql, operation: operation, cached: cached)
        defer {
            if cached {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            } else {
                sqlite3_finalize(statement)
            }
        }

        for (offset, value) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(statement, index)
            case .integer(let number):
                code = sqlite3_bind_int64(statement, index, number)
            case .real(let number):
                code = sqlite3_bind_double(statement, index, number)
            case .text(let text):
                code = sqlite3_bind_text(statement, index, text, -1, SQLiteConnection.transient)
            case .blob(let data):
                code = data.withUnsafeBytes { buffer in
                    // A zero-length blob has no base address; bind an empty blob, not NULL.
                    buffer.baseAddress == nil
                        ? sqlite3_bind_zeroblob(statement, index, 0)
                        : sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), SQLiteConnection.transient)
                }
            }
            guard code == SQLITE_OK else { throw failure(handle, operation: operation, code: code) }
        }

        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_ROW {
                try row?(SQLiteRow(statement: statement))
            } else if code == SQLITE_DONE {
                return
            } else {
                throw failure(handle, operation: operation, code: code)
            }
        }
    }

    /// Runs `body` inside a transaction, rolling back if it throws.
    func transaction<T>(operation: String, _ body: () throws -> T) throws -> T {
        try run("BEGIN IMMEDIATE", operation: operation, cached: true)
        do {
            let result = try body()
            try run("COMMIT", operation: operation, cached: true)
            return result
        } catch {
            try? run("ROLLBACK", operation: operation, cached: true)
            throw error
        }
    }

    private func prepare(_ sql: String, operation: String, cached: Bool) throws -> OpaquePointer {
        guard let handle else { throw RecorderError.closed }
        if cached, let statement = cache[sql] { return statement }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            throw failure(handle, operation: operation, code: code)
        }
        if cached { cache[sql] = statement }
        return statement
    }

    private func failure(_ handle: OpaquePointer, operation: String, code: Int32) -> RecorderError {
        .database(operation: operation, code: code, detail: String(cString: sqlite3_errmsg(handle)))
    }
}
