import Foundation

/// How a write ended.
enum ChangeOutcome: String, Codable, CaseIterable {
    /// The device accepted the write.
    case success
    /// The write was attempted and failed.
    case failed
    /// The safety gate refused the write before it reached the device.
    case refused
}

/// One line of the change log: a write the server made or refused.
struct ChangeLogEntry: Equatable {
    var time: Date
    var tool: String
    var deviceID: String?
    var deviceName: String?
    var service: String?
    var characteristic: String?
    var oldValue: JSONScalar
    var newValue: JSONScalar
    var result: ChangeOutcome
    var error: String?

    init(time: Date, tool: String, deviceID: String? = nil, deviceName: String? = nil,
         service: String? = nil, characteristic: String? = nil,
         oldValue: JSONScalar = .null, newValue: JSONScalar = .null,
         result: ChangeOutcome, error: String? = nil) {
        self.time = time
        self.tool = tool
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.service = service
        self.characteristic = characteristic
        self.oldValue = oldValue
        self.newValue = newValue
        self.result = result
        self.error = error
    }

    /// The entry as a JSON object for `get_change_log`, with the same keys as the file.
    var dictionary: [String: Any] {
        [
            "time": ChangeLogEntry.string(from: time),
            "tool": tool,
            "deviceId": deviceID ?? NSNull(),
            "deviceName": deviceName ?? NSNull(),
            "service": service ?? NSNull(),
            "characteristic": characteristic ?? NSNull(),
            "oldValue": oldValue.jsonValue,
            "newValue": newValue.jsonValue,
            "result": result.rawValue,
            "error": error ?? NSNull()
        ]
    }

    // MARK: - Time format

    /// ISO 8601 in UTC with milliseconds, for example 2026-12-06T09:30:00.250Z.
    static func string(from date: Date) -> String {
        fractionalFormatter.string(from: date)
    }

    /// Reads the format `string(from:)` writes, and ISO 8601 without fractional seconds.
    static func date(from string: String) -> Date? {
        fractionalFormatter.date(from: string) ?? wholeSecondFormatter.date(from: string)
    }

    private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let wholeSecondFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

extension ChangeLogEntry: Codable {
    private enum CodingKeys: String, CodingKey {
        case time, tool
        case deviceID = "deviceId"
        case deviceName, service, characteristic, oldValue, newValue, result, error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let timeString = try container.decode(String.self, forKey: .time)
        guard let time = ChangeLogEntry.date(from: timeString) else {
            throw DecodingError.dataCorruptedError(forKey: .time, in: container, debugDescription: "Not an ISO 8601 time: \(timeString)")
        }
        self.time = time
        tool = try container.decode(String.self, forKey: .tool)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID)
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName)
        service = try container.decodeIfPresent(String.self, forKey: .service)
        characteristic = try container.decodeIfPresent(String.self, forKey: .characteristic)
        oldValue = try container.decodeIfPresent(JSONScalar.self, forKey: .oldValue) ?? .null
        newValue = try container.decodeIfPresent(JSONScalar.self, forKey: .newValue) ?? .null
        result = try container.decode(ChangeOutcome.self, forKey: .result)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }

    /// Every key is written on every line, with null where there is no value.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ChangeLogEntry.string(from: time), forKey: .time)
        try container.encode(tool, forKey: .tool)
        try container.encode(deviceID, forKey: .deviceID)
        try container.encode(deviceName, forKey: .deviceName)
        try container.encode(service, forKey: .service)
        try container.encode(characteristic, forKey: .characteristic)
        try container.encode(oldValue, forKey: .oldValue)
        try container.encode(newValue, forKey: .newValue)
        try container.encode(result, forKey: .result)
        try container.encode(error, forKey: .error)
    }
}

/// An append-only JSON Lines file of the writes the server made. Thread-safe.
///
/// When a line would take the file past `maxBytes`, the file is renamed to `rotatedURL`
/// (replacing the previous rotated file) and a new one is started, so at most two files
/// and roughly twice `maxBytes` are kept.
final class ChangeLog: @unchecked Sendable {
    static let defaultMaxBytes = 1_000_000

    let url: URL
    /// `url` with ".1" appended.
    let rotatedURL: URL
    let maxBytes: Int
    private let lock = NSLock()

    init(url: URL, maxBytes: Int = ChangeLog.defaultMaxBytes) {
        self.url = url
        self.rotatedURL = url.appendingPathExtension("1")
        self.maxBytes = max(1, maxBytes)
    }

    /// Adds one line, rotating first if the line would not fit. Creates the folder and
    /// the file as needed. A single line longer than `maxBytes` is still written.
    func append(_ entry: ChangeLogEntry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(ChangeLog.newline)

        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        if size > 0 && size + line.count > maxBytes {
            if manager.fileExists(atPath: rotatedURL.path) {
                try manager.removeItem(at: rotatedURL)
            }
            try manager.moveItem(at: url, to: rotatedURL)
        }

        guard manager.fileExists(atPath: url.path) else {
            try line.write(to: url)
            return
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            // A crash can leave a half-written last line; start on a fresh one so only that line is lost.
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([ChangeLog.newline]) {
                try handle.write(contentsOf: Data([ChangeLog.newline]))
            }
        }
        try handle.write(contentsOf: line)
    }

    /// The latest entries, newest first, from the current file and then the rotated one.
    /// Order is the order of writing. With `before`, only entries whose time is strictly
    /// earlier are returned; pass the time of the last entry of one page to get the next.
    /// Lines that cannot be decoded are skipped.
    func recent(limit: Int, before: Date? = nil) -> [ChangeLogEntry] {
        guard limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }

        var entries: [ChangeLogEntry] = []
        let decoder = JSONDecoder()
        for file in [url, rotatedURL] {
            guard let data = try? Data(contentsOf: file) else { continue }
            for line in data.split(separator: ChangeLog.newline).reversed() {
                guard let entry = try? decoder.decode(ChangeLogEntry.self, from: Data(line)) else { continue }
                if let before, entry.time >= before { continue }
                entries.append(entry)
                if entries.count == limit { return entries }
            }
        }
        return entries
    }

    private static let newline = UInt8(ascii: "\n")
}
