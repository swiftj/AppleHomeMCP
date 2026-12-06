# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP).

AppleHomeMCP is a Mac Catalyst app that exposes Apple Home to MCP clients such as Claude Code and Claude Desktop. It talks to HomeKit directly: no Homebridge, no Home Assistant, no cloud service.

This is a fork of [coalsi/HomeMCPBridge](https://github.com/coalsi/HomeMCPBridge) by Corey Silvia, extended towards full Apple Home coverage. [ROADMAP.md](ROADMAP.md) describes the plan; the fork is HomeKit-only, so upstream's Govee and Scrypted plugins have been removed.

## Status

Groundwork is done, and generic characteristic access (`get_accessory`, `read_characteristic`, `write_characteristic`) is in place on top of the 11 tools inherited from upstream. Scenes, TVs, climate, automations, batch control, the safety gate and the event log are planned; their HomeKit-free logic is being built first and is not yet reachable through tools.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode, and an Apple developer team whose provisioning profile carries the HomeKit entitlement (see "Signing constraint" in [ROADMAP.md](ROADMAP.md))
- Devices set up in the Apple Home app, on a Mac signed in to the same iCloud account

## Building

1. Open `AppleHomeMCP.xcodeproj` in Xcode.
2. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your Apple developer team ID in it. That file is git-ignored, so your team ID stays out of the repository. Change the bundle identifier in Signing & Capabilities if yours differs from `com.swiftj.AppleHomeMCP`.
3. Select "My Mac (Mac Catalyst)" and build and run (Cmd+R).
4. Approve the HomeKit permission prompt on first launch. A process started by an MCP client cannot show that prompt, so launch the app once from Finder or Xcode first.

To check that the code compiles without signing:

```bash
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build
```

An unsigned build compiles but cannot run: macOS terminates it on its first HomeKit call.

Unit tests for the HomeKit-free core run with `swift test`. After a signed build, `scripts/smoke.py` pipes `initialize`, `tools/list` and read-only tool calls through the app and checks the replies.

## Configuration

Add the app's binary to your MCP configuration (`.mcp.json`, or the Claude Desktop config):

```json
{
  "mcpServers": {
    "homekit": {
      "command": "/Applications/AppleHomeMCP.app/Contents/MacOS/AppleHomeMCP",
      "args": []
    }
  }
}
```

The Settings tab in the app shows this snippet with the path of the running copy.

## MCP tools

This table is generated from the app's tool registry by `scripts/update-tool-docs.py`; do not edit it by hand.

<!-- tools:start -->
| Tool | Risk tier | Description |
| --- | --- | --- |
| `list_devices` | Read | List all HomeKit devices with their ids, names, rooms, types, source, and reachability status. Devices with several controllable services also list them under 'services'. |
| `list_rooms` | Read | List all rooms in all HomeKit homes. |
| `get_device_state` | Read | Get the current state of a HomeKit device (on/off, brightness, color, etc.). Address it by id, or by name with optional room and home. An ambiguous name returns the candidates. |
| `control_device` | Secure | Control a HomeKit device. Address it by id, or by name with optional room and home. Actions: on, off, toggle, brightness (0-100), color ({hue, saturation}), lock, unlock, open, close. |
| `list_homes` | Read | List all HomeKit homes configured on this Mac. |
| `get_accessory` | Read | One accessory in full: every service and characteristic with its value read from the device, format, unit, range, step, valid values and whether it is readable, writable and notifying, plus manufacturer, model and firmware. Address it by id, or by name with optional room and home. Values that could not be read are the cached ones, marked cached. |
| `read_characteristic` | Read | Read one or more characteristics fresh from the device, by catalogue name (such as Brightness) or UUID. If the device cannot be reached, the cached value is returned and marked cached. |
| `write_characteristic` | Control | Write one characteristic after validating the value against the device's own format, range, step and valid values; returns the previous, requested and read-back values. Booleans accept true, 1 or "on"; enums accept their label. Locks, garage doors, doors and security systems are refused. |
| `list_cameras` | Read | List all HomeKit cameras. |
| `capture_snapshot` | Read | Capture a snapshot from a HomeKit camera. Returns base64-encoded JPEG image. |
| `list_motion_sensors` | Read | List all motion sensors, occupancy sensors, and doorbells in HomeKit. |
| `get_motion_state` | Read | Get the current motion detection state of a sensor. |
| `subscribe_events` | Read | Enable motion event buffering. Events will be stored and can be retrieved with get_pending_events. |
| `get_pending_events` | Read | Get buffered motion/doorbell events. Use this to poll for new motion events. |
<!-- tools:end -->

Device tools take `id` (from `list_devices`), or `name` with optional `room` and `home`. A name that matches more than one device returns the candidates instead of picking one. A device with several controllable services lists them under `services` in `list_devices`, and one is chosen with the `service` argument.

`control_device` handles lightbulbs, switches, outlets, fans, garage doors and locks. `write_characteristic` reaches any other writable characteristic by name or UUID, validates the value against the device's own range, step and valid values, and refuses locks, garage doors, doors and security systems until the safety gate exists. Failed calls come back with `isError: true` and a JSON body containing `error` and `success: false`.

## MCPPost (event broadcasting)

MCPPost sends sensor events (motion, occupancy, doorbell, contact) to an HTTP endpoint you configure in the MCPPost tab. This is the only path by which the app sends home activity off the Mac.

```json
{
  "event_id": "uuid",
  "event_type": "motion|occupancy|doorbell|contact",
  "source": "HomeKit",
  "timestamp": "2024-01-18T21:00:00Z",
  "sensor": { "name": "Front Door Motion", "id": "sensor-uuid", "room": "Hallway", "home": "Home" },
  "data": { "detected": true }
}
```

Contact sensors send `"state": "open"` and `"isOpen": true` in `data` instead of `detected`.

## Source layout

| Folder | Contents |
| --- | --- |
| `AppleHomeMCP/App` | App and scene delegates, launch handling |
| `AppleHomeMCP/Core` | HomeKit-free logic, tested through `Package.swift` |
| `AppleHomeMCP/MCP` | MCP server: JSON-RPC over stdin/stdout, tool list and dispatch |
| `AppleHomeMCP/HomeKit` | HomeKit manager, cameras |
| `AppleHomeMCP/Events` | Motion and contact sensors, MCPPost |
| `AppleHomeMCP/UI` | Settings window, sidebar, menu bar |
| `AppleHomeMCP/Support` | Activity log, app settings |

The Xcode project uses a folder-synchronized group, so a new `.swift` file under `AppleHomeMCP/` joins the target without a project edit.

## Troubleshooting

- **No devices found.** Check the devices exist in the Home app, that HomeKit permission was granted, and restart the app.
- **Device not reachable.** Check that it is powered, on the network, and reachable in the Home app.
- **MCP not connecting.** The app must be running, and the path in the MCP config must match the installed copy. Restart the MCP client after changing its config.

## License

MIT License. See [LICENSE](LICENSE); the original copyright notice is retained.
