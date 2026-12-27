#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
export PYTHONDONTWRITEBYTECODE=1
export PATH="$tmp/bin:$PATH"
mkdir -p "$HOME" "$tmp/bin" "$tmp/repo/scripts" "$tmp/repo/monitor"
cp scripts/install.sh "$tmp/repo/scripts/"
cp monitor/monitor.plist.in "$tmp/repo/monitor/"
cd "$tmp/repo"
mkdir -p themes sidebar agent-pane .local node_modules/.bin
touch node_modules/.bin/tsc
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/npm"
printf '#!/bin/sh\necho "monitor" > "$1"\n' > scripts/build-monitor.sh
chmod +x "$tmp/bin/npm" scripts/build-monitor.sh
for file in themes/github-halftone.json sidebar/cmux-app.json sidebar/catalog.json; do
    echo '{}' > "$file"
done
echo '/* chat */' > agent-pane/theme.css
echo 'const pinnedProject = /* local pin */ null;' > sidebar/main.js

root="$HOME/.config/cmux-next"
sidebar="$root/customize/main.js"
expect_changes() {
    status=0
    ./scripts/install.sh --check "$@" > "$tmp/check" || status=$?
    test "$status" = 1
    grep -Eq ', [1-9][0-9]* different$' "$tmp/check"
}
update() {
    expect_changes "$@"
    ./scripts/install.sh "$@" > /dev/null
    ./scripts/install.sh --check "$@" > /dev/null
}
expect_changes
test ! -e "$root"
for option in --check ""; do
    if ./scripts/install.sh --monitor-only $option > "$tmp/output" 2>&1; then
        exit 1
    fi
    grep -q "Missing sidebar catalog.json" "$tmp/output"
    test ! -e "$root"
done
mkdir -p "$root/customize"
cp sidebar/catalog.json "$root/customize/"
update --monitor-only
test -x "$root/customize/cmux-monitor"
test ! -e "$sidebar"

# Legacy installation, then a second worktree without its own pin.
echo 'folders.set(key,{pinned:name==="legacy"})' > "$sidebar"
update
grep -Fq '/* local pin */ "legacy";' "$sidebar"
printf '%s\n' 'project "A"' > .local/pinned-project
update
grep -Fq '/* local pin */ "project \"A\"";' "$sidebar"
rm .local/pinned-project
./scripts/install.sh --check > /dev/null
: > .local/pinned-project
update
cmp sidebar/main.js "$sidebar"

# Force a late failure after overwriting one file and adding another.
echo 'old' > "$root/agent-pane/theme.css"
rm "$root/customize/catalog.json"
echo 'old monitor' > "$root/customize/cmux-monitor"
mkdir "$root/customize/catalog.json"
expect_changes
if ./scripts/install.sh > "$tmp/output" 2>&1; then
    exit 1
fi
grep -q 'Expected a file' "$tmp/output"
grep -q '^old$' "$root/agent-pane/theme.css"
rmdir "$root/customize/catalog.json"
cp -R "$HOME" "$tmp/before"
cat > "$tmp/sitecustomize.py" <<'PY'
import os
from pathlib import Path
replace = os.replace
def fail_last(src, dst):
    if Path(dst).name == "cmux-monitor":
        assert (Path(dst).parent / "catalog.json").is_file()
        assert (Path(dst).parent.parent / "agent-pane/theme.css").read_text() == "/* chat */\n"
        raise OSError("injected monitor failure")
    replace(src, dst)
os.replace = fail_last
PY
expect_changes
if PYTHONPATH="$tmp" ./scripts/install.sh > "$tmp/output" 2>&1; then
    exit 1
fi
grep -q 'injected monitor failure' "$tmp/output"
diff -r "$tmp/before" "$HOME"
update
echo 'Installer tests passed'
