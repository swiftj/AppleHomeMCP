import Foundation

/// The recorder's database: every state change in the home, and the periods the
/// recorder was running.
///
/// Thread-safe: every call runs on one serial queue. Values reach SQL only as bound
/// parameters; the SQL text itself is assembled from constants in this file.
final class EventStore {
    /// 30 days, in seconds.
    static let defaultRetention: TimeInterval = 30 * 86_400
    /// The schema this version of the app writes. Stored in `PRAGMA user_version`.
    static let schemaVersion = 1

    /// The database file, or nil for an in-memory database.
    let path: String?

    private let connection: SQLiteConnection
    private let queue = DispatchQueue(label: "AppleHomeMCP.EventStore")
    private let clock: () -> Date
    private var retentionSeconds: TimeInterval
    private var session: (id: Int64, startedAt: Date, lastSeen: Date)?

    /// Opens or creates the database and brings its schema up to date.
    /// - Parameters:
    ///   - path: The database file. Missing parent folders are created. Nil keeps everything in memory.
    ///   - retention: How long `pruneExpired()` keeps events, in seconds.
    ///   - clock: The current time, injectable for tests.
    init(path: String?, retention: TimeInterval = EventStore.defaultRetention,
         clock: @escaping () -> Date = Date.init) throws {
        self.path = path
        self.clock = clock
        self.retentionSeconds = max(0, retention)
        if let path {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        connection = try SQLiteConnection(path: path)
        do {
            if path != nil {
                try connection.run("PRAGMA journal_mode = WAL", operation: "configure")
                try connection.run("PRAGMA synchronous = NORMAL", operation: "configure")
            }
            try migrate()
        } catch {
            connection.close()
            throw error
        }
    }

    /// Closes the database without ending the session, as a crash would. Later calls
    /// throw `RecorderError.closed`. Call `stopSession()` first for a clean stop.
    func close() {
        queue.sync {
            session = nil
            connection.close()
        }
    }

    // MARK: - Schema

    private static let migrations: [[String]] = [
        // Version 1
        [
            """
            CREATE TABLE events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                time INTEGER NOT NULL,
                kind TEXT NOT NULL,
                home TEXT COLLATE NOCASE,
                room TEXT COLLATE NOCASE,
                accessory_id TEXT COLLATE NOCASE,
                accessory_name TEXT,
                service TEXT COLLATE NOCASE,
                service_id TEXT,
                characteristic TEXT COLLATE NOCASE,
                old_type INTEGER NOT NULL DEFAULT 0,
                old_value,
                new_type INTEGER NOT NULL DEFAULT 0,
                new_value,
                source TEXT NOT NULL CHECK (source IN ('self', 'external'))
            )
            """,
            "CREATE INDEX events_time ON events (time, id)",
            "CREATE INDEX events_accessory_time ON events (accessory_id, time, id)",
            """
            CREATE TABLE sessions (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at INTEGER NOT NULL,
                last_seen_at INTEGER NOT NULL,
                stopped_at INTEGER
            )
            """,
            "CREATE INDEX sessions_started ON sessions (started_at)"
        ]
    ]

    /// `PRAGMA user_version` takes no bound parameter, so each version has its own constant statement.
    private static let setVersion = ["PRAGMA user_version = 1"]

    private func migrate() throws {
        var found = 0
        try connection.run("PRAGMA user_version", operation: "read schema version") { found = Int($0.int(0)) }
        guard found <= EventStore.schemaVersion else {
            throw RecorderError.unsupportedSchema(found: found, supported: EventStore.schemaVersion)
        }
        for version in found..<EventStore.schemaVersion {
            try connection.transaction(operation: "migrate") {
                for statement in EventStore.migrations[version] {
                    try connection.run(statement, operation: "migrate")
                }
                try connection.run(EventStore.setVersion[version], operation: "migrate")
            }
        }
    }

    // MARK: - Recording

    private static let insertSQL = """
        INSERT INTO events (time, kind, home, room, accessory_id, accessory_name, service, service_id,
                            characteristic, old_type, old_value, new_type, new_value, source)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """

    /// Stores one event and returns its row id. Any `id` on the event is ignored.
    @discardableResult
    func record(_ event: RecordedEvent) throws -> Int64 {
        try queue.sync { try insert(event) }
    }

    /// Stores several events in one transaction: all of them or none.
    @discardableResult
    func record(_ events: [RecordedEvent]) throws -> [Int64] {
        try queue.sync {
            try connection.transaction(operation: "record events") {
                try events.map(insert)
            }
        }
    }

    private func insert(_ event: RecordedEvent) throws -> Int64 {
        let old = EventStore.encode(event.oldValue)
        let new = EventStore.encode(event.newValue)
        try connection.run(EventStore.insertSQL, [
            .integer(RecorderDate.microseconds(event.time)),
            .text(event.kind.rawValue),
            .optional(event.home),
            .optional(event.room),
            .optional(event.accessoryID),
            .optional(event.accessoryName),
            .optional(event.service),
            .optional(event.serviceID),
            .optional(event.characteristic),
            .integer(old.type), old.value,
            .integer(new.type), new.value,
            .text(event.source.rawValue)
        ], operation: "record event", cached: true)
        return connection.lastInsertRowID
    }

    // MARK: - Sessions

    /// Marks the recorder as running from now. A session this store still has open is stopped first.
    func startSession() throws {
        try queue.sync {
            let now = clock()
            try endSession(at: now)
            let micros = RecorderDate.microseconds(now)
            try connection.run("INSERT INTO sessions (started_at, last_seen_at) VALUES (?, ?)",
                               [.integer(micros), .integer(micros)], operation: "start session", cached: true)
            session = (connection.lastInsertRowID, now, now)
        }
    }

    /// Notes that the recorder is still running. If the app dies without `stopSession()`,
    /// the session counts as covering up to its last heartbeat, so call this about once a minute.
    func heartbeat() throws {
        try queue.sync {
            guard let current = session else { return }
            let now = clock()
            try connection.run("UPDATE sessions SET last_seen_at = ? WHERE id = ?",
                               [.integer(RecorderDate.microseconds(now)), .integer(current.id)],
                               operation: "heartbeat", cached: true)
            session?.lastSeen = now
        }
    }

    /// Marks the recorder as stopped now. Does nothing when no session is open.
    func stopSession() throws {
        try queue.sync { try endSession(at: clock()) }
    }

    private func endSession(at time: Date) throws {
        guard let current = session else { return }
        let micros = RecorderDate.microseconds(time)
        try connection.run("UPDATE sessions SET last_seen_at = ?, stopped_at = ? WHERE id = ?",
                           [.integer(micros), .integer(micros), .integer(current.id)],
                           operation: "stop session", cached: true)
        session = nil
    }

    // MARK: - Querying events

    private static let eventColumns = """
        id, time, kind, home, room, accessory_id, accessory_name, service, service_id, characteristic,
        old_type, old_value, new_type, new_value, source
        """

    /// Events matching the filter, newest first. Events with the same time are ordered
    /// by row id, newest first, so a cursor never skips or repeats one of them.
    func events(filter: EventFilter = EventFilter()) throws -> EventPage {
        if let from = filter.from, let to = filter.to, from > to { throw RecorderError.invalidRange }

        var clauses: [String] = []
        var bindings: [SQLiteValue] = []
        func add(_ clause: String, _ values: SQLiteValue...) {
            clauses.append(clause)
            bindings.append(contentsOf: values)
        }
        if let deviceID = filter.deviceID { add("accessory_id = ?", .text(deviceID)) }
        if let home = filter.home { add("home = ?", .text(home)) }
        if let room = filter.room { add("room = ?", .text(room)) }
        if let kind = filter.kind { add("kind = ?", .text(kind.rawValue)) }
        if let service = filter.service { add("service = ?", .text(service)) }
        if let characteristic = filter.characteristic {
            add("characteristic = ?", .text(RecordedEvent.characteristicName(characteristic)))
        }
        if let source = filter.source { add("source = ?", .text(source.rawValue)) }
        if let from = filter.from { add("time >= ?", .integer(RecorderDate.microseconds(from))) }
        if let to = filter.to { add("time < ?", .integer(RecorderDate.microseconds(to))) }
        if let cursor = filter.cursor {
            let position = try EventStore.decodeCursor(cursor)
            add("(time, id) < (?, ?)", .integer(position.time), .integer(position.id))
        }

        let limit = min(max(filter.limit, 1), EventFilter.maximumLimit)
        // One row more than asked for shows whether another page follows.
        bindings.append(.integer(Int64(limit + 1)))
        let filterSQL = clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT \(EventStore.eventColumns) FROM events\(filterSQL) ORDER BY time DESC, id DESC LIMIT ?"

        var events: [RecordedEvent] = []
        try queue.sync {
            try connection.run(sql, bindings, operation: "query events") { events.append(EventStore.event(from: $0)) }
        }
        guard events.count > limit else { return EventPage(events: events, nextCursor: nil) }
        events.removeLast()
        return EventPage(events: events, nextCursor: events.last.map(EventStore.cursor))
    }

    /// One device's characteristic changes from `from` up to, not including, `to`.
    ///
    /// Count, minimum, maximum and last value cover every change in the period. Each
    /// characteristic lists at most `limitPerCharacteristic` values, the newest ones.
    /// Events of other kinds, such as reachability, are left to `events(filter:)`.
    func history(deviceID: String, from: Date, to: Date, limitPerCharacteristic: Int = 500) throws -> DeviceHistory {
        guard from <= to else { throw RecorderError.invalidRange }
        let sql = """
            SELECT \(EventStore.eventColumns) FROM events
            WHERE accessory_id = ? AND kind = ? AND time >= ? AND time < ?
            ORDER BY time, id
            """
        var rows: [RecordedEvent] = []
        try queue.sync {
            try connection.run(sql, [
                .text(deviceID), .text(EventKind.characteristic.rawValue),
                .integer(RecorderDate.microseconds(from)), .integer(RecorderDate.microseconds(to))
            ], operation: "query history", cached: true) { rows.append(EventStore.event(from: $0)) }
        }

        struct Key: Hashable {
            let service: String
            let serviceID: String
            let characteristic: String
        }
        var groups: [Key: [RecordedEvent]] = [:]
        for row in rows {
            // Names differing only in case are one characteristic, as they are in queries.
            let key = Key(service: (row.service ?? "").lowercased(), serviceID: row.serviceID ?? "",
                          characteristic: (row.characteristic ?? "").lowercased())
            groups[key, default: []].append(row)
        }

        let keep = max(limitPerCharacteristic, 0)
        let characteristics = groups
            .sorted { ($0.key.service, $0.key.serviceID, $0.key.characteristic) < ($1.key.service, $1.key.serviceID, $1.key.characteristic) }
            .compactMap { _, events -> CharacteristicHistory? in
                guard let newest = events.last else { return nil }
                let numbers = events.compactMap(\.newValue.numeric)
                return CharacteristicHistory(
                    service: newest.service,
                    serviceID: newest.serviceID,
                    characteristic: newest.characteristic ?? "",
                    points: events.suffix(keep).map { HistoryPoint(time: $0.time, value: $0.newValue, source: $0.source) },
                    count: events.count,
                    minimum: numbers.min(),
                    maximum: numbers.max(),
                    last: newest.newValue,
                    lastTime: newest.time,
                    truncated: events.count > keep)
            }
        return DeviceHistory(deviceID: deviceID, accessoryName: rows.last?.accessoryName,
                             from: from, to: to, characteristics: characteristics)
    }

    // MARK: - Status and coverage

    /// Whether the recorder is running and since when, how much is stored, and the retention.
    func status() throws -> RecorderStatus {
        try queue.sync {
            var count = 0
            var oldest: Date?
            var newest: Date?
            try connection.run("SELECT COUNT(*), MIN(time), MAX(time) FROM events", operation: "status", cached: true) { row in
                count = Int(row.int(0))
                oldest = row.optionalInt(1).map(RecorderDate.date(microseconds:))
                newest = row.optionalInt(2).map(RecorderDate.date(microseconds:))
            }
            var coverageFrom: Date?
            try connection.run("SELECT MIN(started_at) FROM sessions", operation: "status", cached: true) { row in
                coverageFrom = row.optionalInt(0).map(RecorderDate.date(microseconds:))
            }
            return RecorderStatus(
                isRunning: session != nil,
                runningSince: session?.startedAt,
                lastHeartbeat: session?.lastSeen,
                eventCount: count,
                oldestEvent: oldest,
                newestEvent: newest,
                coverageFrom: coverageFrom,
                databaseSizeBytes: try databaseSize(),
                retention: retentionSeconds,
                path: path,
                schemaVersion: EventStore.schemaVersion)
        }
    }

    /// The database file plus its write-ahead log, or the page total for an in-memory database.
    private func databaseSize() throws -> Int64 {
        if let path {
            let sizes = [path, path + "-wal"].compactMap {
                (try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber)?.int64Value
            }
            if !sizes.isEmpty { return sizes.reduce(0, +) }
        }
        var pages: Int64 = 0
        var pageSize: Int64 = 0
        try connection.run("PRAGMA page_count", operation: "status") { pages = $0.int(0) }
        try connection.run("PRAGMA page_size", operation: "status") { pageSize = $0.int(0) }
        return pages * pageSize
    }

    /// The periods between `from` and `to` when no recorder session was running, oldest first.
    ///
    /// A session that was never stopped (a crash, a kill) covers up to its last heartbeat.
    /// The session this store has open covers up to now. `to` is cut off at now, since
    /// the future is not a gap. Gaps shorter than `minimumDuration` seconds are left out.
    func gaps(from: Date, to: Date, minimumDuration: TimeInterval = 0) throws -> [CoverageGap] {
        guard from <= to else { throw RecorderError.invalidRange }
        return try queue.sync {
            let now = RecorderDate.microseconds(clock())
            let start = RecorderDate.microseconds(from)
            let end = min(RecorderDate.microseconds(to), now)
            guard start < end else { return [] }

            let openSessionID = session?.id
            var covered: [(start: Int64, end: Int64)] = []
            try connection.run(
                "SELECT id, started_at, last_seen_at, stopped_at FROM sessions WHERE started_at < ? ORDER BY started_at, id",
                [.integer(end)], operation: "query sessions", cached: true
            ) { row in
                var sessionEnd = row.optionalInt(3) ?? row.int(2)
                if row.isNull(3), row.int(0) == openSessionID { sessionEnd = max(sessionEnd, now) }
                // A session that died before its first heartbeat covers nothing and must not split a gap.
                if sessionEnd > start, sessionEnd > row.int(1) { covered.append((row.int(1), sessionEnd)) }
            }

            var gaps: [CoverageGap] = []
            func addGap(_ gapStart: Int64, _ gapEnd: Int64) {
                let gap = CoverageGap(from: RecorderDate.date(microseconds: gapStart),
                                      to: RecorderDate.date(microseconds: gapEnd))
                if gap.duration >= minimumDuration { gaps.append(gap) }
            }
            var position = start
            for period in covered {
                if position >= end { break }
                if period.start > position { addGap(position, min(period.start, end)) }
                position = max(position, period.end)
            }
            if position < end { addGap(position, end) }
            return gaps
        }
    }

    // MARK: - Retention

    /// How long `pruneExpired()` keeps events, in seconds. Never negative.
    var retention: TimeInterval {
        get { queue.sync { retentionSeconds } }
        set { queue.sync { retentionSeconds = max(0, newValue) } }
    }

    /// Deletes events older than `cutoff` and returns how many went. Sessions are kept:
    /// they are one small row per launch, and `gaps` stays truthful for any period.
    @discardableResult
    func prune(olderThan cutoff: Date) throws -> Int {
        try queue.sync {
            try connection.run("DELETE FROM events WHERE time < ?", [.integer(RecorderDate.microseconds(cutoff))],
                               operation: "prune", cached: true)
            return connection.changes
        }
    }

    /// Deletes events older than the retention period.
    @discardableResult
    func pruneExpired() throws -> Int {
        try prune(olderThan: clock().addingTimeInterval(-retention))
    }

    // MARK: - Encoding

    private enum ValueType: Int64 {
        case null = 0, bool, integer, double, string, data
    }

    /// A value as its type tag and the SQLite value stored beside it.
    private static func encode(_ value: RecordedValue) -> (type: Int64, value: SQLiteValue) {
        switch value {
        case .null: return (ValueType.null.rawValue, .null)
        case .bool(let bool): return (ValueType.bool.rawValue, .integer(bool ? 1 : 0))
        case .integer(let int): return (ValueType.integer.rawValue, .integer(Int64(int)))
        case .double(let double): return (ValueType.double.rawValue, .real(double))
        case .string(let string): return (ValueType.string.rawValue, .text(string))
        case .data(let data): return (ValueType.data.rawValue, .blob(data))
        }
    }

    private static func decode(type: Int64, value: SQLiteValue) -> RecordedValue {
        switch (ValueType(rawValue: type), value) {
        case (.bool, .integer(let number)): return .bool(number != 0)
        case (.integer, .integer(let number)): return .integer(Int(number))
        case (.double, .real(let number)): return .double(number)
        case (.double, .integer(let number)): return .double(Double(number))
        case (.string, .text(let text)): return .string(text)
        case (.data, .blob(let data)): return .data(data)
        default: return .null
        }
    }

    private static func event(from row: SQLiteRow) -> RecordedEvent {
        var event = RecordedEvent(
            id: row.int(0),
            time: RecorderDate.date(microseconds: row.int(1)),
            kind: EventKind(rawValue: row.text(2) ?? ""),
            home: row.text(3),
            room: row.text(4),
            accessoryID: row.text(5),
            accessoryName: row.text(6),
            service: row.text(7),
            serviceID: row.text(8),
            oldValue: decode(type: row.int(10), value: row.value(11)),
            newValue: decode(type: row.int(12), value: row.value(13)),
            source: EventSource(rawValue: row.text(14) ?? "") ?? .external)
        // Set directly: the stored name is already the canonical one.
        event.characteristic = row.text(9)
        return event
    }

    // MARK: - Cursors

    /// A cursor is the time and row id of the last event on the page: "<microseconds>:<id>".
    private static func cursor(after event: RecordedEvent) -> String {
        "\(RecorderDate.microseconds(event.time)):\(event.id ?? 0)"
    }

    private static func decodeCursor(_ cursor: String) throws -> (time: Int64, id: Int64) {
        let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let time = Int64(parts[0]), let id = Int64(parts[1]) else {
            throw RecorderError.invalidCursor(cursor)
        }
        return (time, id)
    }
}
