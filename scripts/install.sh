#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec /usr/bin/python3 - "$@" <<'PY'
import json, os, plistlib, sys, tempfile
from pathlib import Path

if sys.argv[1:] not in ([], ["--check"]):
    sys.exit("Usage: scripts/install.sh [--check]")
check = bool(sys.argv[1:])
root = Path.home() / ".config/cmux-next"
files = {}
for folder, names in {
    "themes": ["github-halftone.json", *sorted(p.name for p in Path("themes").glob("github-*.png"))],
    "agent-pane": ["theme.css"],
    "sidebar": ["cmux-app.json", "main.js", "catalog.json"],
    "monitor": ["monitor.py", "monitor.plist.in"],
}.items():
    for filename in names:
        src = Path(folder) / filename
        dst = root / ("customize" if folder in ("sidebar", "monitor") else folder)
        data = src.read_bytes()
        name = src.name
        if name == "monitor.plist.in":
            name = "monitor.plist"
            import xml.sax.saxutils as xml
            data = data.replace(b"@HOME@", xml.escape(str(Path.home())).encode())
            plistlib.loads(data)
        if name == "main.js":
            pin = Path(".local/pinned-project")
            if pin.exists():
                data = data.replace(b"null/* local pin */", json.dumps(pin.read_text().strip()).encode())
        if src.suffix == ".json":
            json.loads(data)
        files[dst / name] = data

changes = [p for p, data in files.items() if not p.is_file() or p.read_bytes() != data]
for p in changes:
    print(p)
    if check:
        continue
    p.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=p.parent, delete=False) as tmp:
        tmp.write(files[p])
    os.replace(tmp.name, p)
print(f"{len(files)} files, {len(changes)} {'different' if check else 'installed'}")
sys.exit(int(check and bool(changes)))
PY
