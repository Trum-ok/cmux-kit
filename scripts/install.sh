#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
exec /usr/bin/python3 - "$@" <<'PY'
import argparse, json, os, plistlib, re, shutil, subprocess, sys, tempfile
from pathlib import Path

parser = argparse.ArgumentParser(prog="scripts/install.sh")
parser.add_argument("--check", action="store_true")
parser.add_argument("--monitor-only", action="store_true")
args = parser.parse_args()
if not args.monitor_only:
    if not Path("node_modules/.bin/tsc").is_file():
        sys.exit("Run npm ci before building the sidebar.")
    subprocess.run(["npm", "run", "--silent", "build"], check=True)

root = Path.home() / ".config/cmux-next"
binary = root / "customize/cmux-monitor"
if args.monitor_only and not binary.with_name("catalog.json").is_file():
    sys.exit("Missing sidebar catalog.json. Run a full installation before using --monitor-only.")
with tempfile.TemporaryDirectory() as directory:
    built = Path(directory) / binary.name
    subprocess.run(["./scripts/build-monitor.sh", str(built)], check=True)
    files = {binary: built.read_bytes()}

template = Path("monitor/monitor.plist.in").read_bytes()
job = plistlib.loads(template)
job["ProgramArguments"][0] = job["ProgramArguments"][0].replace("@HOME@", str(Path.home()))
plist = Path.home() / "Library/LaunchAgents" / (job["Label"] + ".plist")
files[plist] = plistlib.dumps(job, sort_keys=False)


def pinned_project(installed):
    pin = Path(".local/pinned-project")
    if pin.is_file():
        return pin.read_text().strip() or None
    if not installed.is_file():
        return None
    # A new worktree lacks .local. Read only the JSON literal, never execute JS.
    source = installed.read_text()
    match = re.search(r"^const pinnedProject = (?:/\* local pin \*/ )?|pinned:name===", source, re.M)
    if not match:
        return None
    value, _ = json.JSONDecoder().raw_decode(source, match.end())
    if value is not None and not isinstance(value, str):
        sys.exit("Invalid installed project pin")
    return value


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
            marker = b"/* local pin */ null"
            if data.count(marker) != 1:
                sys.exit("Expected one local pin marker in sidebar/main.js")
            pin = pinned_project(dst / name)
            data = data.replace(marker, b"/* local pin */ " + json.dumps(pin).encode())
        if src.suffix == ".json":
            json.loads(data)
        files[dst / name] = data


def install(paths):
    staged = {}
    replaced = []
    try:
        # Stage and back up every file on its destination filesystem first.
        for path in paths:
            if path.exists() and not path.is_file():
                sys.exit(f"Expected a file at {path}")
            path.parent.mkdir(parents=True, exist_ok=True)
            stage = Path(tempfile.mkdtemp(dir=path.parent))
            staged[path] = stage
            (stage / "new").write_bytes(files[path])
            (stage / "new").chmod(0o700 if path == binary else 0o600)
            if path.exists() or path.is_symlink():
                os.link(path, stage / "old", follow_symlinks=False)
        # Replace the monitor last. Its running instance watches for a new inode.
        for path in sorted(paths, key=lambda p: p == binary):
            os.replace(staged[path] / "new", path)
            replaced.append(path)
    except BaseException:
        for path in reversed(replaced):
            backup = staged[path] / "old"
            try:
                if backup.exists() or backup.is_symlink():
                    os.replace(backup, path)
                else:
                    path.unlink()
            except OSError as error:
                print(f"Could not restore {path}: {error}. Kept {staged.pop(path)}", file=sys.stderr)
        raise
    finally:
        for stage in staged.values():
            try:
                shutil.rmtree(stage)
            except OSError as error:
                print(f"Could not remove staging directory {stage}: {error}", file=sys.stderr)


changes = [p for p, data in files.items()
           if not p.is_file() or p.read_bytes() != data or (p == binary and not os.access(p, os.X_OK))]
for p in changes:
    print(p)
if not args.check:
    install(changes)
print(f"{len(files)} files, {len(changes)} {'different' if args.check else 'installed'}")
sys.exit(int(args.check and bool(changes)))
PY
