#!/usr/bin/env python3
"""Regenerates the tool table in README.md from the app's tool registry.

Usage: scripts/update-tool-docs.py [path/to/AppleHomeMCP.app]
With no argument, the newest Debug build in Xcode's DerivedData is used.
An unsigned build works: --tools-markdown exits before HomeKit is touched.
"""
import glob, os, subprocess, sys

START, END = "<!-- tools:start -->", "<!-- tools:end -->"
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

if len(sys.argv) > 1:
    app = sys.argv[1]
else:
    apps = sorted(glob.glob(os.path.expanduser(
        "~/Library/Developer/Xcode/DerivedData/AppleHomeMCP-*/Build/Products/Debug-maccatalyst/AppleHomeMCP.app")),
        key=os.path.getmtime, reverse=True)
    if not apps:
        sys.exit("No build found. Build first, or pass the .app path.")
    app = apps[0]

table = subprocess.run([os.path.join(app, "Contents", "MacOS", "AppleHomeMCP"), "--tools-markdown"],
                       capture_output=True, text=True, check=True).stdout.strip()
if not table.startswith("| Tool |"):
    sys.exit("Unexpected output from --tools-markdown:\n" + table[:300])

path = os.path.join(root, "README.md")
text = open(path).read()
if START not in text or END not in text:
    sys.exit(f"README.md is missing the {START} / {END} markers.")
before, rest = text.split(START, 1)
_, after = rest.split(END, 1)
open(path, "w").write(f"{before}{START}\n{table}\n{END}{after}")
print(f"README.md updated: {len(table.splitlines()) - 2} tools")
