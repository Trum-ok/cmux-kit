#!/usr/bin/python3
"""Report local Mac usage and cmux window focus without recording history."""
import json
import re
import socket
import ctypes as c
from pathlib import Path
import subprocess
import time
import os
import sys

cmux = "/Applications/cmux NIGHTLY.app/Contents/Resources/bin/cmux"
lib = c.CDLL("/usr/lib/libSystem.B.dylib")
host = lib.mach_host_self()
pages = int(subprocess.check_output(["/usr/sbin/sysctl","-n","hw.memsize"])) // os.sysconf("SC_PAGE_SIZE")

def stats(kind):
    words = (c.c_uint32 * 64)()
    count = c.c_uint32(len(words))
    if lib.host_statistics64(host,kind,words,c.byref(count)) != 0:
        raise OSError("host_statistics64")
    return words[:count.value]

def read(old):
    ticks = stats(3)
    delta = [(a-b) % 2**32 for a,b in zip(ticks,old)]
    cpu = 100 * (1-delta[2]/max(sum(delta),1))
    vm = stats(4)
    # vm_statistics64 in 32-bit words: wired + internal - purgeable + compressor.
    ram = 100 * (vm[3]+vm[35]-vm[22]+vm[32]) / pages
    return ticks, f"{round(cpu)},{min(100,max(0,round(ram)))}"

def focus(stream):
    # workspace.list reports the daemon selection independently of macOS window focus.
    stream.write(b'{"id":1,"method":"snapshot.get","params":{}}\n')
    stream.flush()
    tree = json.loads(stream.readline())["result"]["topology"]
    selected = tree.get("focus") or {}
    tab = selected.get("tab")
    chat = next((t.get("agent_session") for w in tree["workspaces"]
                 if w["id"] == selected.get("workspace")
                 for screen in w["screens"] for pane in screen["panes"]
                 for t in pane["tabs"] if t["id"] == tab), None)
    return [selected.get("workspace"), chat]


def repository_name(url):
    # Only expose the owner and repository, never credentials or query parameters.
    match = re.fullmatch(r"(?:https?://|ssh://|git://)?(?:[^/@]+@)?[^/:?#]+[/:]"
                         r"(?:(?:[0-9]+)/)?([\w.-]+/[\w.-]+)/?", url.strip())
    return re.sub(r"\.git$", "", match[1]) if match else None


def repositories():
    agents = json.loads(subprocess.check_output([cmux, "agent", "list", "--json"],
                        timeout=3, stderr=subprocess.DEVNULL))
    paths = {a["cwd"] for a in agents if a.get("cwd") and not a.get("machine")}
    result = {}
    for path in paths:
        if not path.startswith("/") or not (Path(path) / ".git").exists():
            continue
        try:
            url = subprocess.check_output(["/usr/bin/git", "-C", path, "config", "--local",
                                           "--no-includes", "--get", "remote.origin.url"],
                                          timeout=1, stderr=subprocess.DEVNULL, text=True)
        except (OSError, UnicodeError, subprocess.SubprocessError):
            continue
        name = repository_name(url)
        if name:
            result[path] = name
    return result


def emit(value):
    subprocess.run([cmux, "macmeters", "sample", value, "--json"], check=True,
                   timeout=4, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run():
    source = Path(__file__)
    original = source.read_bytes()
    old = stats(3)
    time.sleep(1)
    if "--once" in sys.argv:
        print(read(old)[1])
        return
    repos, refresh = {}, 0
    while source.exists() and source.with_name("catalog.json").exists():
        try:
            path = json.loads(subprocess.check_output([cmux, "identify", "--json"],
                              timeout=3, stderr=subprocess.DEVNULL))["socket_path"]
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(2)
                client.connect(path)
                last, deadline = None, 0
                with client.makefile("rwb") as stream:
                    while True:
                        current = focus(stream)
                        now = time.monotonic()
                        due = now >= deadline
                        if due:
                            # Restore the saved monitor immediately when a preview rolls back.
                            if not source.exists() or not source.with_name("catalog.json").exists():
                                return
                            if source.read_bytes() != original:
                                os.execv(sys.executable, [sys.executable, "-B", str(source)])
                            old, usage = read(old)
                            deadline = now + 5
                            if now >= refresh:
                                refresh = now + 60
                                try:
                                    repos = repositories()
                                except (OSError, ValueError, subprocess.SubprocessError):
                                    pass
                        if due or current != last:
                            emit(json.dumps([usage if due else None, *current, repos if due else None], separators=(",", ":")))
                            last = current
                        time.sleep(max(0, 0.1 - (time.monotonic() - now)))
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
            time.sleep(3)


if __name__ == "__main__":
    run()
