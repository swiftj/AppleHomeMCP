import Foundation

/// A tool argument the event tools could not read.
struct EventQueryError: Error, LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// Turns tool arguments into an `EventFilter` and a time range.
enum EventQuery {
    /// An ISO 8601 time, with or without fractional seconds. Nil when absent.
    static func date(_ key: String, in arguments: [String: Any]) throws -> Date? {
        guard let raw = arguments[key], !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw EventQueryError(message: "'\(key)' must be an ISO 8601 time") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: trimmed) ?? ISO8601DateFormatter().date(from: trimmed) { return date }
        throw EventQueryError(message: "'\(key)' must be an ISO 8601 time such as 2026-12-06T09:30:00Z")
    }

    /// A length of time such as `45s`, `30m`, `2h` or `7d`, in seconds.
    static func duration(_ text: String) throws -> TimeInterval {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86_400, "w": 604_800]
        guard let unit = trimmed.last, let scale = units[unit], let amount = Double(trimmed.dropLast()), amount > 0, amount.isFinite else {
            throw EventQueryError(message: "'last' must be a number and a unit: 45s, 30m, 2h, 7d or 1w")
        }
        return amount * scale
    }

    /// The period a call asks for: `last` counts back from now; otherwise `from` and `to`.
    /// Either end may be nil when the caller gave neither it nor a default.
    static func range(_ arguments: [String: Any], now: Date = Date(), defaultSpan: TimeInterval? = nil) throws -> (from: Date?, to: Date?) {
        if let raw = arguments["last"], !(raw is NSNull) {
            guard let text = raw as? String else { throw EventQueryError(message: "'last' must be text such as 2h") }
            guard arguments["from"] == nil || arguments["from"] is NSNull else {
                throw EventQueryError(message: "Give 'last' or 'from', not both")
            }
            return (now.addingTimeInterval(-(try duration(text))), try date("to", in: arguments))
        }
        var from = try date("from", in: arguments)
        let to = try date("to", in: arguments)
        if from == nil, let defaultSpan { from = (to ?? now).addingTimeInterval(-defaultSpan) }
        if let from, let to, from > to { throw RecorderError.invalidRange }
        return (from, to)
    }

    private static func string(_ key: String, in arguments: [String: Any]) throws -> String? {
        guard let raw = arguments[key], !(raw is NSNull) else { return nil }
        guard let text = raw as? String else { throw EventQueryError(message: "'\(key)' must be a string") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Reads `room`, `home`, `kind`, `service`, `characteristic`, `source`, `from`, `to`,
    /// `last`, `limit` and `cursor`. The device is resolved by the caller.
    static func filter(_ arguments: [String: Any], deviceID: String?, now: Date = Date()) throws -> EventFilter {
        let (from, to) = try range(arguments, now: now)
        var filter = EventFilter(deviceID: deviceID, home: try string("home", in: arguments), room: try string("room", in: arguments),
                                 from: from, to: to, cursor: try string("cursor", in: arguments))
        if let kind = try string("kind", in: arguments) { filter.kind = EventKind(rawValue: kind.lowercased()) }
        if let service = try string("service", in: arguments) {
            filter.service = HAPCatalogue.service(named: service)?.name ?? service
        }
        if let characteristic = try string("characteristic", in: arguments) { filter.characteristic = characteristic }
        if let source = try string("source", in: arguments) {
            guard let parsed = EventSource(rawValue: source.lowercased()) else {
                throw EventQueryError(message: "'source' must be self or external")
            }
            filter.source = parsed
        }
        if let raw = arguments["limit"], !(raw is NSNull) {
            guard let number = raw as? NSNumber, !MCPJSON.isBoolean(number), let limit = Int(exactly: number.doubleValue), limit > 0 else {
                throw EventQueryError(message: "'limit' must be a whole number above zero")
            }
            filter.limit = limit
        }
        return filter
    }
}
