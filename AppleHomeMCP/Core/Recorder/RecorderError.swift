import Foundation

/// Everything the event recorder can fail with. Like `AddressingError`, each case
/// gives a message and JSON-serialisable extra fields for the tool result.
enum RecorderError: Error, Equatable, LocalizedError {
    /// SQLite refused an operation. `operation` names the step, never the SQL's parameters.
    case database(operation: String, code: Int32, detail: String)
    /// The file was written by a newer version of the app.
    case unsupportedSchema(found: Int, supported: Int)
    /// A paging cursor that this store did not issue.
    case invalidCursor(String)
    /// `from` is later than `to`.
    case invalidRange
    /// The store was closed.
    case closed

    var message: String {
        switch self {
        case .database(let operation, let code, let detail):
            return "Event database error during \(operation) (SQLite \(code)): \(detail)"
        case .unsupportedSchema(let found, let supported):
            return "The event database has schema version \(found); this version of the app supports up to \(supported)"
        case .invalidCursor:
            return "Invalid cursor: pass the 'nextCursor' of an earlier result unchanged"
        case .invalidRange:
            return "'from' must not be later than 'to'"
        case .closed:
            return "The event database is closed"
        }
    }

    /// Extra fields for the error result. Always JSON-serialisable.
    var fields: [String: Any] {
        switch self {
        case .database(_, let code, _):
            return ["sqliteCode": Int(code)]
        case .unsupportedSchema(let found, let supported):
            return ["schemaVersion": found, "supportedSchemaVersion": supported]
        case .invalidCursor(let cursor):
            return ["cursor": cursor]
        case .invalidRange, .closed:
            return [:]
        }
    }

    var errorDescription: String? { message }
}
