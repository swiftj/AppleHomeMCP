# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP).

AppleHomeMCP is an MCP server that exposes Apple Home to MCP clients such as Claude Desktop and Claude Code. It talks to HomeKit directly: no Homebridge, no Home Assistant, no cloud service. It has no window, menu bar item or Dock icon; the Home app is the interface to your home, and the MCP client's tool permissions decide what an assistant may do.

This is a fork of [coalsi/HomeMCPBridge](https://github.com/coalsi/HomeMCPBridge) by Corey Silvia, extended towards full Apple Home coverage. [ROADMAP.md](ROADMAP.md) describes the plan; the fork is HomeKit-only and has no interface, so upstream's Govee and Scrypted plugins, settings window and MCPPost have been removed.

## Status

Working today: device listing, state and control for every common HomeKit device type (lights, switches, outlets, locks, garage doors, doors, windows and blinds, fans, security systems, valves, speakers, sensors, battery), generic characteristic access (`get_accessory`, `read_characteristic`, `write_characteristic`), scenes (list, inspect, run, create, edit, delete), automations (list, inspect, enable and disable, create, edit, delete), televisions, climate, batch control and batch state, cameras, housekeeping (renaming and moving devices; rooms, zones and service groups), an event history of every change in the home (recorded while the app runs), and a change log. It can be packaged as a Claude Desktop extension (see below).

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

## Claude Desktop extension

`scripts/package-extension.py` makes a signed Release build and packs it, with `extension/manifest.json`, into `dist/AppleHomeMCP.mcpb`:

```bash
scripts/package-extension.py
```

It needs Node (for `npx @anthropic-ai/mcpb`) and the signing setup from "Building". Install the bundle by double-clicking it, or in Claude Desktop under Settings, Extensions, Advanced settings, Install Extension. Tool permissions for the 47 tools are then set per tool in the extension's settings.

- Launch the app once from Finder or Xcode before the first use, so macOS can show the HomeKit permission prompt.
- The bundle contains the signed app, so it runs only on Macs its provisioning profile covers. With a free Personal Team that is the Mac it was built on, for the 7 days the profile lasts; after that, run the script again and reinstall.
- The bundle itself is not signed (`mcpb sign`), so Claude Desktop shows it as unverified.

## Configuration

Without the extension, add the app's binary to your MCP configuration (`.mcp.json`, or the Claude Desktop config):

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
| `list_devices` | Read | List HomeKit devices: id, name, room, home, type, reachability, manufacturer, model, battery where the device reports one, and each of its services with the actions control_device accepts for it. Optional filters: room, home, type (such as lock, light, window_covering, sensor), reachable and low_battery. |
| `list_rooms` | Read | List all rooms in all HomeKit homes. |
| `get_device_state` | Read | The current state of one device, read fresh: every readable value of each of its services by name, with enums decoded (lockCurrentState: secured, currentDoorState: closing, currentPosition: 40), the actions each service accepts, and battery. Address it by id, or by name with optional room and home; give 'service' for one service only. An ambiguous name returns the candidates. |
| `control_device` | Control | Control one device and read the result back. Address it by id, or by name with optional room and home. Actions: on, off, toggle; brightness (0-100), color ({hue, saturation}), color_temperature (lights); lock, unlock (locks); open, close (garage doors, doors, windows, blinds); position (0-100), stop, tilt (blinds, windows, doors); speed (0-100), direction, oscillate (fans); arm_home, arm_away, arm_night, disarm (security systems); duration in seconds (valves); volume, mute, unmute (speakers); or characteristic, with 'characteristic' and 'value'. list_devices shows which actions each device accepts. |
| `list_homes` | Read | List all HomeKit homes configured on this Mac. |
| `get_accessory` | Read | One accessory in full: every service and characteristic with its value read from the device, format, unit, range, step, valid values and whether it is readable, writable and notifying, plus manufacturer, model and firmware. Address it by id, or by name with optional room and home. Values that could not be read are the cached ones, marked cached. |
| `read_characteristic` | Read | Read one or more characteristics fresh from the device, by catalogue name (such as Brightness) or UUID. If the device cannot be reached, the cached value is returned and marked cached. |
| `write_characteristic` | Control | Write one characteristic after validating the value against the device's own format, range, step and valid values; returns the previous, requested and read-back values. Booleans accept true, 1 or "on"; enums accept their label. |
| `list_scenes` | Read | Every scene in each home: id, name, built-in or user, action count and when it last ran. |
| `get_scene` | Read | What a scene does and whether it would work now: each action's device, room, characteristic and target value, with the current value read from the device and flags for unreachable devices, values already at target and mismatches. Actions that are not characteristic writes are listed as opaque. |
| `run_scene` | Control | Run a scene, then read each target back and report which actions took effect. |
| `create_scene` | Configure | Create a scene from a list of device, characteristic and value entries. Values are validated like write_characteristic before anything is created. With dry_run, returns what would be created. |
| `update_scene` | Configure | Change a scene: rename it, add or retarget actions ('set'), or remove actions ('remove', by actionId from get_scene or by device and characteristic). Actions not mentioned are left alone. With dry_run, returns what would change. |
| `delete_scene` | Configure | Delete a user scene. Built-in scenes cannot be deleted. |
| `list_automations` | Read | Every automation in each home: id, name, enabled, a one-line description of what starts it, the scenes it runs and when it last fired. |
| `get_automation` | Read | One automation in full: its trigger events (device values, times, sunrise or sunset, people arriving or leaving), end events, conditions, days, and each scene it runs with that scene's actions. Automations converted to shortcuts in the Home app show no actions. |
| `set_automation_enabled` | Configure | Enable or disable an automation, and report its state before and after. |
| `create_automation` | Configure | Create an automation that runs one or more existing scenes at a time of day, at sunrise or sunset (with an offset), when a device value changes to a given value, or when people arrive or leave. Everything is validated before anything is created. With dry_run, returns what would be created. Optional: a 'condition' limiting when it runs (night, day, a time window, device values) and 'end_after_seconds' to undo its actions after a time. Presence automations need location access for the home. |
| `update_automation` | Configure | Change an existing automation: rename it, replace what starts it ('trigger'), set or remove the time after which its actions are undone (the Home app's "Turn off after"), change the days it runs, set or remove its condition, and add or remove scenes. Fields not given are left alone. Setting a condition replaces every condition the automation had. Changes are made in place; when HomeKit refuses one (it can for automations made in the Home app), or to turn a timer into another kind, give recreate: true: a replacement is built first, switched off, then the original is deleted and the replacement takes its name and enabled state. Recreating copies the automation's own actions into a new scene, gets a new id, and needs 'condition' given again if it had one. With dry_run, returns what would change. |
| `delete_automation` | Configure | Delete an automation. The scenes it ran are kept, except one the automation owned itself. |
| `rename_device` | Configure | Rename an accessory together with its services that carry the same name (the Home app shows the service name), or one service alone when 'service' is given. Returns the old and new names. Siri and anything that refers to the device by name follow the new name; ids do not change. |
| `move_device` | Configure | Move an accessory to another room of its home. Returns the old and new rooms. 'default' as the room means the home's default room. |
| `manage_room` | Configure | Create, rename or delete a room. Deleting a room moves its accessories to the home's default room and takes it out of its zones; the result (and a dry run) says how many accessories move and which. |
| `list_zones` | Read | Every zone (a named set of rooms, such as Upstairs) in each home, with its rooms. |
| `manage_zone` | Configure | Create a zone (optionally with rooms), rename or delete one, or add and remove rooms. Deleting a zone leaves its rooms and devices alone. |
| `list_groups` | Read | Every service group (services controlled as one in the Home app) in each home, with its services, their devices and rooms. |
| `manage_group` | Configure | Create a service group (optionally with services), rename or delete one, or add and remove services. Each service is given as a device (id, or name with optional room) and, when the device has several services, 'service'. Deleting a group leaves its devices alone. |
| `list_tvs` | Read | Every television in each home: id, name, room, whether it is reachable, power and current input, from the values HomeKit has cached. |
| `get_tv_state` | Read | One television's state, read fresh from the device: power, current input, the inputs it offers, the remote keys it accepts, and what its speaker can do (step, absolute volume, mute). |
| `set_tv_power` | Control | Turn a television on or off, and read the result back. |
| `set_tv_input` | Control | Switch a television to one of its inputs, by the input's name or identifier from get_tv_state, and read the result back. |
| `send_tv_key` | Control | Press a remote key on a television: arrow_up, arrow_down, arrow_left, arrow_right, select, back, exit, play_pause, information, rewind, fast_forward, next_track, previous_track. Short forms such as up, ok and info are accepted. A key press cannot be read back. |
| `set_tv_volume` | Control | Change a television's volume through its speaker: up or down in steps, set to an absolute level where the TV allows it, or mute and unmute. get_tv_state says which of these the TV supports. |
| `control_devices` | Control | Change many devices in one call and get each outcome. Select with 'ids' or 'devices', or with a 'filter' by room, zone, home and type, and give one 'action' for all; or give 'actions', a list of different device and action pairs. Writes run in parallel and each is read back; one failure does not stop the others. With dry_run, returns the resolved devices and planned writes without sending anything. |
| `get_devices_state` | Read | The state of many devices in one call, read in parallel: select with 'ids' or 'devices', or with a 'filter' by room, zone, home and type. An unreachable or slow device is still listed, with the values HomeKit has cached. |
| `get_climate_state` | Read | The state of a thermostat, heater-cooler, humidifier or air purifier, read fresh: mode, what it is doing now, current and target temperature (Celsius and Fahrenheit), heating and cooling thresholds, humidity, fan speed, swing and display units. With no device given, returns every climate device. |
| `set_climate` | Control | Change a thermostat, heater-cooler, humidifier or air purifier: any of mode, target temperature, heating and cooling thresholds, target humidity, fan speed and swing. Only the fields given are written, each is read back, and a field the device does not have is listed as missing. Values are checked against the device's own range and step first; one invalid value stops the whole call. With dry_run, returns the planned writes without sending anything. |
| `get_change_log` | Read | Every write this server has made or refused, newest first: time, tool, device, characteristic, old and new value, result and error. |
| `list_cameras` | Read | List all HomeKit cameras. |
| `capture_snapshot` | Read | Capture a snapshot from a HomeKit camera. Returns base64-encoded JPEG image. |
| `get_events` | Read | What changed in the home, newest first, from the recorder's history: characteristic changes with old and new values, devices going unreachable, accessories added or removed, and scene and automation runs. Each event is tagged 'self' (a write this server made) or 'external' (the Home app, Siri, an automation, the device). Filter by device, room, home, service, characteristic, kind, source and period. Events exist only for times the app was running; 'gaps' lists the times inside the period when it was not. |
| `get_device_history` | Read | One device's changes over a period (default the last 24 hours): for each characteristic, its values with times and who caused them, how many changes there were, the last value, and the minimum and maximum for numbers. 'gaps' lists the times inside the period when nothing was being recorded. |
| `get_recorder_status` | Read | Whether the event recorder is running and since when, how many events it holds and from when, the database size, how long events are kept, and the gaps in coverage over the last 7 days. Events are recorded only while the app runs. |
| `list_motion_sensors` | Read | List the motion sensors, occupancy sensors, contact sensors and doorbells in HomeKit. |
| `get_motion_state` | Read | Whether a motion or occupancy sensor detects something right now, read fresh. Address it by id or name. |
| `subscribe_events` | Read | Kept for older clients: events are now always recorded while the app runs, so there is nothing to subscribe to. Returns whether recording is on. Use get_events or get_pending_events to read them. |
| `get_pending_events` | Read | Recent motion, occupancy, contact and doorbell events, oldest first. Kept for older clients; get_events covers every kind of change. |
<!-- tools:end -->

Device tools take `id` (from `list_devices`), or `name` with optional `room` and `home`. A name that matches more than one device returns the candidates instead of picking one. A device with several controllable services lists them under `services` in `list_devices`, and one is chosen with the `service` argument.

`control_device` handles lightbulbs, switches, outlets, fans, locks, garage doors, doors and security systems. `write_characteristic` reaches any other writable characteristic by name or UUID. Failed calls come back with `isError: true` and a JSON body containing `error` and `success: false`.

## Automations

`create_automation` builds an automation that runs existing scenes. Make the scene first with `create_scene`.

- **Triggers:** a time of day, sunrise or sunset with an offset, a device value (motion detected, a lock unlocking), or presence (someone arrives or leaves, the first person arrives, the last person leaves).
- **Conditions:** `"night"`, `"day"`, a time window (`after` and/or `before`, each sunrise, sunset or HH:MM), device values that must hold (`devices`), or a window and device values together. Everything given must be true.
- **Turn off after:** `end_after_seconds` undoes the automation's actions after that time.

A light that comes on for three minutes when the doorbell sees motion after dark:

```json
{
  "name": "Doorbell Motion Light",
  "trigger": {"type": "characteristic", "name": "Doorbell", "characteristic": "MotionDetected", "value": true},
  "scenes": ["Front Door Light On"],
  "condition": "night",
  "end_after_seconds": 180
}
```

A scene that runs when the last person leaves, only if the front door is unlocked:

```json
{
  "name": "Left Unlocked",
  "trigger": {"type": "presence", "event": "last_leaves"},
  "scenes": ["Lock Up"],
  "condition": {"devices": [{"name": "Front Door", "characteristic": "LockCurrentState", "value": "unsecured"}]}
}
```

`update_automation` changes an automation in place: name, trigger, days, condition, turn-off time and scenes. HomeKit refuses some in-place changes, in particular adding a sunrise or sunset condition to an automation that was saved without one. For those, pass `recreate: true`:

1. A replacement is built with the result, switched off.
2. The original is deleted. If either step fails, the replacement is removed and the original is left as it was.
3. The replacement takes the original's name and enabled state. It has a new id.

Recreating copies the automation's own actions (the ones the Home app attaches directly) into a new scene named after it. It refuses before changing anything when it cannot copy a part: existing conditions must be given again (HomeKit only returns them as text), as must a presence trigger, and actions that are not device values (media playback) cannot be copied.

Limits set by HomeKit: automations converted to shortcuts show no actions, location (geofence) triggers cannot be created, and event automations need a home hub to run.

## Permissions

The server adds no restrictions of its own: it can do whatever HomeKit lets an app do, including locking and unlocking doors, opening garage doors and arming or disarming alarms. What an assistant may do is decided in the MCP client, per tool. Each tool is annotated as read-only or not, so a client can allow the read-only ones wholesale and ask before the rest.

`write_characteristic` validates every value against the device's own range, step and valid values before writing, and reports the value it read back. Every write is appended to `~/Library/Application Support/AppleHomeMCP/changes.jsonl` and can be read with `get_change_log`.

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
- **"Request not handled."** HomeKit's own refusal, passed through as it is. Seen when adding a sunset-to-sunrise condition to an existing automation (use `update_automation` with `recreate: true`), and when a second copy of the server, started from a shell, tried to delete an automation the copy run by Claude Desktop then deleted without trouble.
- **A new scene or automation is "not found" straight after it was made.** Another copy of the server made it; each copy learns of the change from HomeKit a few seconds later. Try again.
- **A camera does not show as type `camera`.** HomeKit hides the camera stream from third-party apps, so a camera's `type` comes from its other services. `list_devices` with type `camera` still finds it, and it carries `camera: true`.
- **MCP not connecting.** The client starts the app itself; the path in the MCP config must match the built copy. Restart the MCP client after changing its config. With a free Personal Team the signing profile expires after 7 days: rebuild when the server stops starting.

## License

MIT License. See [LICENSE](LICENSE); the original copyright notice is retained.
