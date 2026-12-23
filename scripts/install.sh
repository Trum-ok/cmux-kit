#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec /usr/bin/python3 - "$@" <<'PY'
import argparse, json, os, plistlib, subprocess, sys, tempfile
from pathlib import Path

parser = argparse.ArgumentParser(prog="scripts/install.sh")
parser.add_argument("--check", action="store_true")
parser.add_argument("--monitor-only", action="store_true")
args = parser.parse_args()
root = Path.home() / ".config/cmux-next"
binary = root / "customize/cmux-monitor"
with tempfile.TemporaryDirectory() as directory:
    built = Path(directory) / binary.name
    subprocess.run(["./scripts/build-monitor.sh", str(built)], check=True)
    files = {binary: built.read_bytes()}

template = Path("monitor/monitor.plist.in").read_bytes()
job = plistlib.loads(template)
job["ProgramArguments"][0] = job["ProgramArguments"][0].replace("@HOME@", str(Path.home()))
plist = Path.home() / "Library/LaunchAgents" / (job["Label"] + ".plist")
files[plist] = plistlib.dumps(job, sort_keys=False)
for folder, names in {
    "themes": ["github-halftone.json", *sorted(p.name for p in Path("themes").glob("github-*.png"))],
    "agent-pane": ["theme.css"],
    "sidebar": ["cmux-app.json", "main.js", "catalog.json"],
}.items():
    if args.monitor_only:
        continue
    for filename in names:
        src = Path(folder) / filename
        dst = root / ("customize" if folder == "sidebar" else folder)
        data = src.read_bytes()
        name = src.name
        if name == "main.js":
            pin = Path(".local/pinned-project")
            if pin.exists():
                data = data.replace(b"null/* local pin */", json.dumps(pin.read_text().strip()).encode())
        if src.suffix == ".json":
            json.loads(data)
        files[dst / name] = data

changes = [p for p, data in files.items()
           if not p.is_file() or p.read_bytes() != data or (p == binary and not os.access(p, os.X_OK))]
for p in changes:
    print(p)
    if args.check:
        continue
    p.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=p.parent, delete=False) as tmp:
        tmp.write(files[p])
        if p == binary:
            os.fchmod(tmp.fileno(), 0o700)
    os.replace(tmp.name, p)
print(f"{len(files)} files, {len(changes)} {'different' if args.check else 'installed'}")
sys.exit(int(args.check and bool(changes)))
PY
