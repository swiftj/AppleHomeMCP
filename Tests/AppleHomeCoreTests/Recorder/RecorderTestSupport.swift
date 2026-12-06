import XCTest
@testable import AppleHomeCore

/// A clock the test moves by hand.
final class TestClock {
    var now: Date

    init(_ now: Date = RecorderFixtures.start) {
        self.now = now
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    var read: () -> Date {
        { self.now }
    }
}

enum RecorderFixtures {
    /// An arbitrary whole second to count from.
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    static let lamp = "11111111-AAAA-4000-8000-000000000001"
    static let sensor = "22222222-BBBB-4000-8000-000000000002"

    static func change(at seconds: TimeInterval, device: String = lamp, name: String = "Lamp",
                       room: String? = "Living Room", service: String? = "Lightbulb", serviceID: String? = "svc-1",
                       characteristic: String = "PowerState", old: RecordedValue = .bool(false),
                       new: RecordedValue = .bool(true), source: EventSource = .external) -> RecordedEvent {
        RecordedEvent(time: at(seconds), kind: .characteristic, home: "Home", room: room,
                      accessoryID: device, accessoryName: name, service: service, serviceID: serviceID,
                      characteristic: characteristic, oldValue: old, newValue: new, source: source)
    }
}

/// A folder under the system temporary directory that the test creates and removes.
final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppleHomeCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func path(_ name: String) -> String {
        url.appendingPathComponent(name).path
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
