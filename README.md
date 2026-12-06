# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP).

AppleHomeMCP is an MCP server that exposes Apple Home to MCP clients such as Claude Desktop and Claude Code. It talks to HomeKit directly: no Homebridge, no Home Assistant, no cloud service. It has no window, menu bar item or Dock icon; the Home app is the interface to your home, and the MCP client's tool permissions decide what an assistant may do.

This is a fork of [coalsi/HomeMCPBridge](https://github.com/coalsi/HomeMCPBridge) by Corey Silvia, extended towards full Apple Home coverage. [ROADMAP.md](ROADMAP.md) describes the plan; the fork is HomeKit-only and has no interface, so upstream's Govee and Scrypted plugins, settings window and MCPPost have been removed.

## Status

Working today: the device, camera and motion tools inherited from upstream, generic characteristic access (`get_accessory`, `read_characteristic`, `write_characteristic`), a separate tool for locks, garage doors, doors and alarms, and a change log. Scenes, TVs, climate, automations, batch control and the event history are planned; their HomeKit-free logic exists and is tested, but is not yet reachable through tools. Packaging as a Claude Desktop extension is not done yet.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode, and an Apple developer team whose provisioning profile carries the HomeKit entitlement (see "Signing constraint" in [ROADMAP.md](ROADMAP.md))
- Devices set up in the Apple Home app, on a Mac signed in to the same iCloud account

## Building

1. Open `AppleHomeMCP.xcodeproj` in Xcode.
2. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and put your Apple developer team ID in it. That file is git-ignored, so your team ID stays out of the repository. Change the bundle identifier in Signing & Capabilities if yours differs from `com.swiftj.AppleHomeMCP`.
3. Select "My Mac (Mac Catalyst)" and build and run (Cmd+R).
4. Approve the HomeKit permission prompt on first launch. A process started by an MCP client cannot show that prompt, so launch the app once from Finder or Xcode first. Nothing else appears: started without an MCP client, the app exits as soon as HomeKit has answered.

To check that the code compiles without signing:

```bash
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build
```

An unsigned build compiles but cannot run: macOS terminates it on its first HomeKit call.

Unit tests for the HomeKit-free core run with `swift test`. After a signed build, `scripts/smoke.py` pipes `initialize`, `tools/list` and read-only tool calls through the app and checks the replies, including one fresh read from a device.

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

The process runs for as long as the client keeps it open and exits when the client disconnects.

## MCP tools

This table is generated from the app's tool registry by `scripts/update-tool-docs.py`; do not edit it by hand.

<!-- tools:start -->
| Tool | Risk tier | Description |
| --- | --- | --- |
| `list_devices` | Read | List all HomeKit devices with their ids, names, rooms, types, source, and reachability status. Devices with several controllable services also list them under 'services'. |
| `list_rooms` | Read | List all rooms in all HomeKit homes. |
| `get_device_state` | Read | Get the current state of a HomeKit device (on/off, brightness, color, etc.). Address it by id, or by name with optional room and home. An ambiguous name returns the candidates. |
| `control_device` | Control | Control a HomeKit device. Address it by id, or by name with optional room and home. Actions: on, off, toggle, brightness (0-100), color ({hue, saturation}). Locks, garage doors, doors and security systems need control_secure_device. |
| `list_homes` | Read | List all HomeKit homes configured on this Mac. |
| `get_accessory` | Read | One accessory in full: every service and characteristic with its value read from the device, format, unit, range, step, valid values and whether it is readable, writable and notifying, plus manufacturer, model and firmware. Address it by id, or by name with optional room and home. Values that could not be read are the cached ones, marked cached. |
| `read_characteristic` | Read | Read one or more characteristics fresh from the device, by catalogue name (such as Brightness) or UUID. If the device cannot be reached, the cached value is returned and marked cached. |
| `write_characteristic` | Control | Write one characteristic after validating the value against the device's own format, range, step and valid values; returns the previous, requested and read-back values. Booleans accept true, 1 or "on"; enums accept their label. Locks, garage doors, doors and security systems are refused: use control_secure_device for those. |
| `control_secure_device` | Secure | The only tool that operates locks, garage doors, doors and security systems. Takes the device id (not a name) and one action: lock, unlock, open, close, arm_home, arm_away, arm_night or disarm. Returns the previous, requested and read-back state. |
| `get_change_log` | Read | Every write this server has made or refused, newest first: time, tool, device, characteristic, old and new value, result and error. |
| `list_cameras` | Read | List all HomeKit cameras. |
| `capture_snapshot` | Read | Capture a snapshot from a HomeKit camera. Returns base64-encoded JPEG image. |
| `list_motion_sensors` | Read | List all motion sensors, occupancy sensors, and doorbells in HomeKit. |
| `get_motion_state` | Read | Get the current motion detection state of a sensor. |
| `subscribe_events` | Read | Enable motion event buffering. Events will be stored and can be retrieved with get_pending_events. |
| `get_pending_events` | Read | Get buffered motion/doorbell events. Use this to poll for new motion events. |
<!-- tools:end -->

Device tools take `id` (from `list_devices`), or `name` with optional `room` and `home`. A name that matches more than one device returns the candidates instead of picking one. A device with several controllable services lists them under `services` in `list_devices`, and one is chosen with the `service` argument.

`control_device` handles lightbulbs, switches, outlets and fans. `write_characteristic` reaches any other writable characteristic by name or UUID. Locks, garage doors, doors and security systems go through `control_secure_device` only (see Safety). Failed calls come back with `isError: true` and a JSON body containing `error` and `success: false`.

## Safety

The server has no settings of its own. What an assistant may do is decided in the MCP client, per tool, and the server is built so that those permissions mean something:

- `control_secure_device` is the only tool that can lock or unlock a lock, open or close a garage door or door, or arm or disarm a security system. It takes the device id, never a name. Every other tool refuses those devices and says which tool to use. Set this tool to ask every time in your client.
- Each tool is annotated as read-only or not, so a client can allow the read-only ones wholesale.
- `write_characteristic` validates every value against the device's own range, step and valid values before writing, and reports the value it read back.
- Every write, and every refused write, is appended to `~/Library/Application Support/AppleHomeMCP/changes.jsonl` and can be read with `get_change_log`.
- Writes are capped at 60 per minute; set `APPLEHOMEMCP_WRITES_PER_MINUTE` in the server's environment to change that.

Nothing leaves the Mac except through the MCP client.

## Source layout

| Folder | Contents |
| --- | --- |
| `AppleHomeMCP/App` | App delegate, the invisible window HomeKit requires, launch handling |
| `AppleHomeMCP/Core` | HomeKit-free logic, tested through `Package.swift` |
| `AppleHomeMCP/MCP` | MCP server: JSON-RPC over stdin/stdout, tool list and dispatch |
| `AppleHomeMCP/HomeKit` | HomeKit manager, cameras |
| `AppleHomeMCP/Events` | Motion and contact sensors |
| `AppleHomeMCP/Support` | Logging to stderr |

The Xcode project uses a folder-synchronized group, so a new `.swift` file under `AppleHomeMCP/` joins the target without a project edit.

## Troubleshooting

- **No devices found.** Check the devices exist in the Home app, that HomeKit permission was granted, and restart the app.
- **Device not reachable.** Check that it is powered, on the network, and reachable in the Home app.
- **MCP not connecting.** The client starts the app itself; the path in the MCP config must match the built copy. Restart the MCP client after changing its config. With a free Personal Team the signing profile expires after 7 days: rebuild when the server stops starting.

## License

MIT License. See [LICENSE](LICENSE); the original copyright notice is retained.
