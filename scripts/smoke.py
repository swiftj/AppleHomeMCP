#!/usr/bin/env python3
"""Stdio smoke test for a signed AppleHomeMCP build.

Pipes initialize, tools/list and read-only tool calls through the app binary
and checks the replies. It never calls a tool that writes to a device.

Usage: scripts/smoke.py [path/to/AppleHomeMCP.app]
With no argument, the newest Debug build in Xcode's DerivedData is used.
"""
import glob, json, os, subprocess, sys, threading

EXPECTED_TOOLS = {
    "list_devices", "list_rooms", "get_device_state", "control_device", "list_homes",
    "get_accessory", "read_characteristic", "write_characteristic",
    "get_change_log",
    "control_devices", "get_devices_state",
    "get_climate_state", "set_climate",
    "list_scenes", "get_scene", "run_scene", "create_scene", "update_scene", "delete_scene",
    "list_automations", "get_automation", "set_automation_enabled", "create_automation", "update_automation", "delete_automation",
    "rename_device", "move_device", "manage_room", "list_zones", "manage_zone", "list_groups", "manage_group",
    "list_tvs", "get_tv_state", "set_tv_power", "set_tv_input", "send_tv_key", "set_tv_volume",
    "list_cameras", "capture_snapshot",
    "get_events", "get_device_history", "get_recorder_status",
    "list_motion_sensors", "get_motion_state", "subscribe_events", "get_pending_events",
}
READ_ONLY_CALLS = ["list_homes", "list_rooms", "list_devices", "list_cameras", "list_motion_sensors", "list_scenes", "list_automations", "list_zones", "list_groups", "list_tvs", "get_events"]
TIMEOUT = 45  # the server only starts once HomeKit has delivered its homes


def find_app():
    pattern = os.path.expanduser(
        "~/Library/Developer/Xcode/DerivedData/AppleHomeMCP-*/Build/Products/Debug-maccatalyst/AppleHomeMCP.app")
    apps = sorted(glob.glob(pattern), key=os.path.getmtime, reverse=True)
    if not apps:
        sys.exit("No build found. Build in Xcode first, or pass the .app path.")
    return apps[0]


def main():
    app = sys.argv[1] if len(sys.argv) > 1 else find_app()
    binary = os.path.join(app, "Contents", "MacOS", "AppleHomeMCP")
    proc = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True)
    timer = threading.Timer(TIMEOUT * (len(READ_ONLY_CALLS) + 2), proc.kill)
    timer.start()
    failures = []
    devices = []

    def rpc(msg_id, method, params=None):
        msg = {"jsonrpc": "2.0", "id": msg_id, "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        if not line:
            sys.exit(f"FAIL: no reply to {method} (exit code {proc.poll()}). "
                     "An unsigned build, or one without HomeKit permission, aborts on its first HomeKit call.")
        reply = json.loads(line)
        if reply.get("id") != msg_id:
            failures.append(f"{method}: reply id {reply.get('id')!r}, expected {msg_id!r}")
        return reply

    try:
        init = rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                     "clientInfo": {"name": "smoke", "version": "0"}})
        info = init.get("result", {}).get("serverInfo", {})
        print(f"initialize: {info.get('name')} {info.get('version')}, "
              f"protocol {init.get('result', {}).get('protocolVersion')}")

        listed = rpc(2, "tools/list").get("result", {}).get("tools", [])
        tools = {t["name"] for t in listed}
        if any("readOnlyHint" not in t.get("annotations", {}) for t in listed):
            failures.append("tools/list: a tool has no readOnlyHint annotation")
        print(f"tools/list: {len(tools)} tools")
        if tools != EXPECTED_TOOLS:
            failures.append(f"tools/list: missing {sorted(EXPECTED_TOOLS - tools)}, "
                            f"unexpected {sorted(tools - EXPECTED_TOOLS)}")

        for i, name in enumerate(READ_ONLY_CALLS, start=3):
            reply = rpc(i, "tools/call", {"name": name, "arguments": {}})
            try:
                payload = json.loads(reply["result"]["content"][0]["text"])
            except (KeyError, IndexError, ValueError) as e:
                failures.append(f"{name}: malformed result ({e})")
                continue
            if "error" in payload:
                failures.append(f"{name}: {payload['error']}")
            print(f"{name}: count={payload.get('count')}")
            if name == "list_devices":
                devices = payload.get("devices", [])

        # A fresh read proves HomeKit still serves device access: it refuses an app that
        # is not in the foreground state, which the windowless launch has to preserve.
        target = next((d for d in devices if d.get("reachable")), None)
        if target is None:
            print("fresh read: skipped, no reachable device")
        else:
            reply = rpc(100, "tools/call", {"name": "read_characteristic", "arguments": {
                "id": target["id"], "service": "AccessoryInformation", "characteristic": "Name"}})
            read = json.loads(reply["result"]["content"][0]["text"])["characteristics"][0]
            print(f"fresh read: cached={read.get('cached')} error={read.get('readError') or read.get('error')}")
            if read.get("cached") is not False:
                failures.append(f"fresh read failed: {read.get('readError') or read.get('error')}")
    finally:
        timer.cancel()
        proc.kill()

    if failures:
        print("\nFAIL")
        for f in failures:
            print("  " + f)
        sys.exit(1)
    print("\nPASS")


if __name__ == "__main__":
    main()
