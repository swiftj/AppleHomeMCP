import Foundation

// Service UUIDs are taken from HAP-NodeJS, src/lib/definitions/ServiceDefinitions.ts
// (homebridge/HAP-NodeJS, branch `latest`). Rows are ordered by UUID.
//
// HAP gives Speaker and Television Speaker the same UUID (113). They are one entry
// here, named Speaker, and `TelevisionSpeaker` resolves to it by name. A speaker
// belongs to a TV when the Television service links to it, not by its type.
extension HAPCatalogue {
    static let services: [HAPServiceEntry] = [
        s("3E", "AccessoryInformation", "accessory_information", userFacing: false),
        s("40", "Fan", "fan"),
        s("41", "GarageDoorOpener", "garage_door"),
        s("43", "Lightbulb", "light"),
        s("44", "LockManagement", "lock_management", userFacing: false),
        s("45", "LockMechanism", "lock"),
        s("47", "Outlet", "outlet"),
        s("49", "Switch", "switch"),
        s("4A", "Thermostat", "thermostat"),
        s("7E", "SecuritySystem", "security_system"),
        s("7F", "CarbonMonoxideSensor", "sensor"),
        s("80", "ContactSensor", "sensor"),
        s("81", "Door", "door"),
        s("82", "HumiditySensor", "sensor"),
        s("83", "LeakSensor", "sensor"),
        s("84", "LightSensor", "sensor"),
        s("85", "MotionSensor", "sensor"),
        s("86", "OccupancySensor", "sensor"),
        s("87", "SmokeSensor", "sensor"),
        s("88", "StatefulProgrammableSwitch", "button"),
        s("89", "StatelessProgrammableSwitch", "button"),
        s("8A", "TemperatureSensor", "sensor"),
        s("8B", "Window", "window"),
        s("8C", "WindowCovering", "window_covering"),
        s("8D", "AirQualitySensor", "sensor"),
        s("96", "Battery", "battery"),
        s("97", "CarbonDioxideSensor", "sensor"),
        s("A2", "ProtocolInformation", "protocol_information", userFacing: false),
        s("B7", "Fanv2", "fan"),
        s("B9", "Slats", "slats"),
        s("BA", "FilterMaintenance", "filter"),
        s("BB", "AirPurifier", "air_purifier"),
        s("BC", "HeaterCooler", "heater_cooler"),
        s("BD", "HumidifierDehumidifier", "humidifier_dehumidifier"),
        s("CC", "ServiceLabel", "service_label", userFacing: false),
        s("CF", "IrrigationSystem", "irrigation_system"),
        s("D0", "Valve", "valve"),
        s("D7", "Faucet", "faucet"),
        s("D8", "Television", "tv"),
        s("D9", "InputSource", "input_source"),
        s("110", "CameraRTPStreamManagement", "camera", userFacing: false),
        s("112", "Microphone", "microphone"),
        s("113", "Speaker", "speaker", aliases: ["TelevisionSpeaker"]),
        s("121", "Doorbell", "doorbell"),
        s("204", "CameraRecordingManagement", "camera_recording", userFacing: false),
        s("21A", "CameraOperatingMode", "camera_operating_mode", userFacing: false),
        s("228", "SmartSpeaker", "smart_speaker"),
        s("22A", "WiFiTransport", "wifi_transport", userFacing: false),
        s("236", "FirmwareUpdate", "firmware_update", userFacing: false),
        s("237", "Diagnostics", "diagnostics", userFacing: false),
        s("239", "AccessoryRuntimeInformation", "runtime_information", userFacing: false),
        s("267", "AssetUpdate", "asset_update", userFacing: false),
        s("270", "AccessoryMetrics", "accessory_metrics", userFacing: false),
    ]

    private static func s(
        _ short: String,
        _ name: String,
        _ deviceType: String,
        aliases: [String] = [],
        userFacing: Bool = true
    ) -> HAPServiceEntry {
        HAPServiceEntry(
            uuid: HAPUUID.normalize(short),
            name: name,
            aliases: aliases,
            deviceType: deviceType,
            isUserFacing: userFacing
        )
    }
}
