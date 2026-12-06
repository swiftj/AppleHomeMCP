import Foundation
@testable import AppleHomeCore

/// Type UUIDs the batch tests need beyond `FakeType`, as HomeKit spells them.
enum BatchFakeType {
    static let lock = HAPUUID.normalize("45")
    static let garage = HAPUUID.normalize("41")
    static let securitySystem = HAPUUID.normalize("7E")
    static let outlet = HAPUUID.normalize("47")
    static let motionSensor = HAPUUID.normalize("85")
    static let lockCurrent = HAPUUID.normalize("1D")
    static let lockTarget = HAPUUID.normalize("1E")
    static let doorTarget = HAPUUID.normalize("32")
    static let securityTarget = HAPUUID.normalize("67")
    static let motionDetected = HAPUUID.normalize("22")
}

struct BatchBoom: Error {}

/// A characteristic whose write (and optionally read) takes a while, for timeout tests.
final class SlowCharacteristic: CharacteristicModel {
    let id = UUID().uuidString
    let typeUUID: String
    var value: Any?
    let properties = CharacteristicProperties(readable: true, writable: true, notifying: true)
    let metadata: CharacteristicMetadata?
    let writeDelay: TimeInterval
    let readDelay: TimeInterval
    private(set) var writes: [Any?] = []

    init(_ type: String, value: Any?, metadata: CharacteristicMetadata? = nil,
         writeDelay: TimeInterval = 0, readDelay: TimeInterval = 0) {
        self.typeUUID = type
        self.value = value
        self.metadata = metadata
        self.writeDelay = writeDelay
        self.readDelay = readDelay
    }

    func read() async throws -> Any? {
        if readDelay > 0 { try await Task.sleep(nanoseconds: UInt64(readDelay * 1_000_000_000)) }
        return value
    }

    func write(_ value: Any?) async throws {
        if writeDelay > 0 { try await Task.sleep(nanoseconds: UInt64(writeDelay * 1_000_000_000)) }
        writes.append(value)
        self.value = value
    }
}

/// A light with a power and a brightness characteristic the test can inspect.
struct FakeLight {
    let accessory: FakeAccessory
    let power: FakeCharacteristic
    let level: FakeCharacteristic

    init(_ name: String, room: FakeRoom, on: Bool = true, brightness: Int = 80, reachable: Bool = true) {
        power = .power(on)
        level = FakeCharacteristic(FakeType.brightness, value: brightness,
                                   metadata: .init(format: "int", units: "percentage", minimum: 0, maximum: 100, step: 1))
        accessory = FakeAccessory(name, room: room, isReachable: reachable, services: [
            .info(), FakeService(name, type: FakeType.lightbulb, isPrimary: true, characteristics: [power, level])
        ])
    }
}

/// A lock whose target state the test can check was never written.
struct FakeLock {
    let accessory: FakeAccessory
    let target: FakeCharacteristic

    init(_ name: String, room: FakeRoom) {
        target = FakeCharacteristic(BatchFakeType.lockTarget, value: 1, metadata: .init(format: "uint8", validValues: [0, 1]))
        let current = FakeCharacteristic(BatchFakeType.lockCurrent, value: 1,
                                         properties: .init(readable: true, writable: false, notifying: true),
                                         metadata: .init(format: "uint8"))
        accessory = FakeAccessory(name, room: room, services: [
            .info(), FakeService(name, type: BatchFakeType.lock, isPrimary: true, characteristics: [current, target])
        ])
    }
}
