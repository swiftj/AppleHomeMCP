import XCTest
@testable import AppleHomeCore

final class ChangeLogTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChangeLogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("changes.jsonl")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    /// Entry number `index`, one second after the previous one.
    private func entry(_ index: Int, tool: String = "control_device") -> ChangeLogEntry {
        ChangeLogEntry(
            time: start.addingTimeInterval(TimeInterval(index)),
            tool: tool,
            deviceID: "DEVICE-\(index)",
            deviceName: "Lamp \(index)",
            service: "Lightbulb",
            characteristic: "Brightness",
            oldValue: .int(index),
            newValue: .int(index + 1),
            result: .success
        )
    }

    private func lines(of file: URL) throws -> [String] {
        String(decoding: try Data(contentsOf: file), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    // MARK: - Entries

    func testEntryRoundTripsWithEveryKindOfValue() throws {
        let values: [(JSONScalar, JSONScalar)] = [
            (.bool(false), .bool(true)),
            (.int(0), .int(100)),
            (.double(20.5), .double(21.25)),
            (.string("off"), .string("heat\n\"quoted\" / ünïcode")),
            (.null, .int(1))
        ]
        let log = ChangeLog(url: url)
        for (index, pair) in values.enumerated() {
            var entry = entry(index)
            entry.oldValue = pair.0
            entry.newValue = pair.1
            try log.append(entry)
        }

        let read = log.recent(limit: 10)
        XCTAssertEqual(read.count, values.count)
        for (index, pair) in values.enumerated() {
            let entry = read[values.count - 1 - index]
            XCTAssertEqual(entry.oldValue, pair.0)
            XCTAssertEqual(entry.newValue, pair.1)
            XCTAssertEqual(entry, self.entry(index).with(old: pair.0, new: pair.1))
        }
    }

    func testFailureAndRefusalEntriesKeepTheirError() throws {
        let log = ChangeLog(url: url)
        let failed = ChangeLogEntry(time: start, tool: "write_characteristic", deviceID: "D", deviceName: "Heater",
                                    service: "Thermostat", characteristic: "TargetTemperature",
                                    oldValue: .double(20), newValue: .double(22.5), result: .failed, error: "Device not reachable")
        let refused = ChangeLogEntry(time: start.addingTimeInterval(1), tool: "control_secure_device", deviceID: "LOCK-1",
                                     result: .refused, error: "Refused: not enabled")
        try log.append(failed)
        try log.append(refused)

        XCTAssertEqual(log.recent(limit: 5), [refused, failed])
        XCTAssertNil(log.recent(limit: 1)[0].deviceName)
        XCTAssertEqual(log.recent(limit: 1)[0].oldValue, .null)
    }

    func testEachEntryIsOneJSONLineWithEveryKey() throws {
        let log = ChangeLog(url: url)
        try log.append(ChangeLogEntry(time: start.addingTimeInterval(0.5), tool: "rename_device", result: .success))
        try log.append(entry(1))

        let lines = try lines(of: url)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[2], "", "the file ends with a newline")

        let first = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        XCTAssertEqual(Set(first.keys), ["time", "tool", "deviceId", "deviceName", "service", "characteristic",
                                         "oldValue", "newValue", "result", "error"])
        XCTAssertEqual(first["time"] as? String, "2027-01-15T08:00:00.500Z")
        XCTAssertEqual(first["tool"] as? String, "rename_device")
        XCTAssertEqual(first["result"] as? String, "success")
        XCTAssertTrue(first["deviceId"] is NSNull)
        XCTAssertTrue(first["oldValue"] is NSNull)
        XCTAssertTrue(first["error"] is NSNull)

        let second = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
        XCTAssertEqual(second["deviceId"] as? String, "DEVICE-1")
        XCTAssertEqual(second["deviceName"] as? String, "Lamp 1")
        XCTAssertEqual(second["newValue"] as? Int, 2)
    }

    func testDictionaryMatchesTheFileFormat() throws {
        let entry = entry(3)
        let dictionary = entry.dictionary
        XCTAssertTrue(JSONSerialization.isValidJSONObject(dictionary))
        let data = try JSONSerialization.data(withJSONObject: dictionary)
        XCTAssertEqual(try JSONDecoder().decode(ChangeLogEntry.self, from: data), entry)

        let bare = ChangeLogEntry(time: start, tool: "t", oldValue: .double(.nan), result: .refused).dictionary
        XCTAssertTrue(JSONSerialization.isValidJSONObject(bare))
        XCTAssertTrue(bare["oldValue"] is NSNull)
        XCTAssertTrue(bare["deviceId"] is NSNull)
    }

    func testTimesWithoutFractionalSecondsAreRead() throws {
        let line = #"{"time":"2027-01-15T08:00:00Z","tool":"control_device","result":"success"}"#
        let entry = try JSONDecoder().decode(ChangeLogEntry.self, from: Data(line.utf8))
        XCTAssertEqual(entry.time, start)
        XCTAssertEqual(entry.oldValue, .null)
        XCTAssertThrowsError(try JSONDecoder().decode(
            ChangeLogEntry.self, from: Data(#"{"time":"yesterday","tool":"t","result":"success"}"#.utf8)))
    }

    // MARK: - JSON scalars

    func testScalarFromAny() {
        XCTAssertEqual(JSONScalar(any: nil), .null)
        XCTAssertEqual(JSONScalar(any: NSNull()), .null)
        XCTAssertEqual(JSONScalar(any: true), .bool(true))
        XCTAssertEqual(JSONScalar(any: NSNumber(value: false)), .bool(false))
        XCTAssertEqual(JSONScalar(any: 1), .int(1))
        XCTAssertEqual(JSONScalar(any: NSNumber(value: 0)), .int(0))
        XCTAssertEqual(JSONScalar(any: 21.5), .double(21.5))
        XCTAssertEqual(JSONScalar(any: "on"), .string("on"))
        XCTAssertEqual(JSONScalar(any: Double.nan), .null)
        XCTAssertNil(JSONScalar(any: [1, 2]))
        XCTAssertNil(JSONScalar(any: ["a": 1]))
        XCTAssertNil(JSONScalar(any: Data([1])))

        // A boolean is never mistaken for a number, nor a number for a boolean.
        XCTAssertNotEqual(JSONScalar(any: true), .int(1))
        XCTAssertNotEqual(JSONScalar(any: 1), .bool(true))
        XCTAssertNotEqual(JSONScalar.string("1"), .int(1))
    }

    func testScalarNumbersCompareByValue() throws {
        XCTAssertEqual(JSONScalar.int(21), .double(21.0))
        XCTAssertEqual(JSONScalar.double(21.0), .int(21))
        XCTAssertNotEqual(JSONScalar.int(21), .double(21.5))

        let decoded = try JSONDecoder().decode([JSONScalar].self, from: Data("[null,true,1,1.5,\"x\",0,false]".utf8))
        XCTAssertEqual(decoded, [.null, .bool(true), .int(1), .double(1.5), .string("x"), .int(0), .bool(false)])
        guard case .bool = decoded[1], case .int = decoded[2], case .int = decoded[5], case .bool = decoded[6] else {
            return XCTFail("booleans and numbers must keep their kind")
        }
        XCTAssertThrowsError(try JSONDecoder().decode(JSONScalar.self, from: Data("[1]".utf8)))
    }

    // MARK: - Reading back

    func testMissingFilesGiveNoEntries() {
        let log = ChangeLog(url: url)
        XCTAssertEqual(log.recent(limit: 10), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testRecentIsNewestFirstAndHonoursTheLimit() throws {
        let log = ChangeLog(url: url)
        for index in 0..<5 { try log.append(entry(index)) }

        XCTAssertEqual(log.recent(limit: 2), [entry(4), entry(3)])
        XCTAssertEqual(log.recent(limit: 5), (0..<5).reversed().map { entry($0) })
        XCTAssertEqual(log.recent(limit: 50).count, 5)
        XCTAssertEqual(log.recent(limit: 0), [])
        XCTAssertEqual(log.recent(limit: -1), [])
    }

    func testBeforeIsExclusiveAndPagesThroughTheLog() throws {
        let log = ChangeLog(url: url)
        for index in 0..<7 { try log.append(entry(index)) }

        XCTAssertEqual(log.recent(limit: 10, before: entry(3).time), [entry(2), entry(1), entry(0)])
        XCTAssertEqual(log.recent(limit: 10, before: entry(0).time), [])
        XCTAssertEqual(log.recent(limit: 10, before: .distantFuture).count, 7)

        var pages: [[ChangeLogEntry]] = []
        var cursor: Date?
        while true {
            let page = log.recent(limit: 3, before: cursor)
            if page.isEmpty { break }
            pages.append(page)
            cursor = page[page.count - 1].time
        }
        XCTAssertEqual(pages.map(\.count), [3, 3, 1])
        XCTAssertEqual(pages.flatMap { $0 }, (0..<7).reversed().map { entry($0) })
    }

    func testAppendCreatesTheFolder() throws {
        let nested = directory.appendingPathComponent("a/b/changes.jsonl")
        let log = ChangeLog(url: nested)
        try log.append(entry(0))
        XCTAssertEqual(log.recent(limit: 1), [entry(0)])
    }

    func testASecondInstanceAppendsToTheSameFile() throws {
        try ChangeLog(url: url).append(entry(0))
        let reopened = ChangeLog(url: url)
        try reopened.append(entry(1))
        XCTAssertEqual(reopened.recent(limit: 5), [entry(1), entry(0)])
        XCTAssertEqual(try lines(of: url).count, 3)
    }

    func testDamagedLinesAreSkippedAndATornLastLineDoesNotSwallowTheNextEntry() throws {
        let log = ChangeLog(url: url)
        try log.append(entry(0))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json at all\n\n{\"time\":\"2027-01-15T08:00:0".utf8))
        try handle.close()

        try log.append(entry(1))
        XCTAssertEqual(log.recent(limit: 10), [entry(1), entry(0)])
    }

    // MARK: - Rotation

    func testRotationKeepsOneOldFileAndReadsAcrossBoth() throws {
        // Every line here is the same length, so the size limit is exact: three lines fit.
        let lineLength = try JSONEncoder().encode(entry(0)).count + 1
        XCTAssertEqual(try JSONEncoder().encode(entry(6)).count + 1, lineLength)

        let log = ChangeLog(url: url, maxBytes: lineLength * 3)
        XCTAssertEqual(log.rotatedURL.lastPathComponent, "changes.jsonl.1")

        for index in 0..<3 { try log.append(entry(index)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.rotatedURL.path), "exactly full is not over")
        XCTAssertEqual(try Data(contentsOf: url).count, lineLength * 3)

        try log.append(entry(3))
        XCTAssertEqual(try lines(of: log.rotatedURL).count, 4)
        XCTAssertEqual(try lines(of: url).count, 2)
        XCTAssertEqual(log.recent(limit: 10), [entry(3), entry(2), entry(1), entry(0)])
        XCTAssertEqual(log.recent(limit: 2), [entry(3), entry(2)])
        XCTAssertEqual(log.recent(limit: 10, before: entry(2).time), [entry(1), entry(0)])

        // A second rotation drops the oldest file: entries 0 to 2 are gone.
        for index in 4..<7 { try log.append(entry(index)) }
        XCTAssertEqual(log.recent(limit: 10), [entry(6), entry(5), entry(4), entry(3)])
        XCTAssertEqual(try lines(of: url).count, 2)
        XCTAssertEqual(try lines(of: log.rotatedURL).count, 4)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(),
                       ["changes.jsonl", "changes.jsonl.1"])
        XCTAssertLessThanOrEqual(try Data(contentsOf: url).count, log.maxBytes)
        XCTAssertLessThanOrEqual(try Data(contentsOf: log.rotatedURL).count, log.maxBytes)
    }

    func testALineLongerThanTheLimitIsStillWritten() throws {
        let log = ChangeLog(url: url, maxBytes: 10)
        try log.append(entry(0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.rotatedURL.path))
        try log.append(entry(1))
        XCTAssertEqual(log.recent(limit: 5), [entry(1), entry(0)])
        try log.append(entry(2))
        XCTAssertEqual(log.recent(limit: 5), [entry(2), entry(1)])
    }

    // MARK: - Threads

    func testConcurrentAppendsLoseNothingAndKeepLinesWhole() throws {
        let log = ChangeLog(url: url)
        let count = 200
        DispatchQueue.concurrentPerform(iterations: count) { index in
            try? log.append(self.entry(index))
            _ = log.recent(limit: 5)
        }

        let lines = try lines(of: url)
        XCTAssertEqual(lines.count, count + 1)
        let read = log.recent(limit: count * 2)
        XCTAssertEqual(read.count, count)
        XCTAssertEqual(Set(read.compactMap(\.deviceID)).count, count)
    }

    func testConcurrentAppendsAcrossRotationKeepEveryLineWhole() throws {
        let lineLength = try JSONEncoder().encode(entry(100)).count + 1
        let log = ChangeLog(url: url, maxBytes: lineLength * 1000)
        DispatchQueue.concurrentPerform(iterations: 300) { index in
            try? log.append(self.entry(100 + index))
        }
        XCTAssertEqual(log.recent(limit: 1000).count, 300)
    }
}

private extension ChangeLogEntry {
    func with(old: JSONScalar, new: JSONScalar) -> ChangeLogEntry {
        var copy = self
        copy.oldValue = old
        copy.newValue = new
        return copy
    }
}
