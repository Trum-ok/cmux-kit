#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/cmux-kit-transport.XXXXXXXX)
trap 'rm -rf "$tmp"' EXIT

# Run the production clients against a private socket. Any unexpected CLI
# fallback, including replay after a lost acknowledgement, fails the test.
cat > "$tmp/main.swift" <<'SWIFT'
import Darwin
import Foundation

enum Failure: Error { case response, command, socket, sidebarPaused }
let cmux = "mock"
func run(_ executable: String, _ args: [String], timeout: Int, input: Data? = nil) throws -> Data {
    let path = CommandLine.arguments[1]
    if args == ["identify", "--json"] {
        return try JSONSerialization.data(withJSONObject: ["socket_path": path, "methods": ["action.batch"]])
    }
    precondition(args == ["--json", "daemon", "status"])
    return try JSONSerialization.data(withJSONObject: ["socket": path])
}

do {
    _ = try SampleChannel.discover("other")
    fatalError("Accepted a different session")
} catch Failure.response {}
let legacy = try SampleChannel.discover("home")
precondition(legacy == nil)
let samples = try SampleChannel.discover("home")!
let requests = try samples.publish("10,20")
precondition(requests.count == 1 && requests[0].chat == "c")
do {
    _ = try samples.publish("30,40")
    fatalError("Expected a paused sidebar")
} catch Failure.sidebarPaused {}
do {
    _ = try samples.publish("50,60")
    fatalError("Expected an unavailable operation")
} catch is SampleChannel.Unsupported {}

let (fd, supported) = try connectToApp()
defer { close(fd) }
precondition(supported && fcntl(fd, F_GETFD) & FD_CLOEXEC != 0)
var buffer = [UInt8](repeating: 0, count: 32)
let ops: [[String: Any]] = [["action": "goToWorkspace", "args": ["workspace": "a"]],
                             ["action": "tab.focus", "target": "tab_c"]]
try runBatch(fd, ops, buffer: &buffer)
do {
    try runBatch(fd, ops, buffer: &buffer)
    fatalError("Accepted an unrelated response")
} catch Failure.socket {}
SWIFT

xcrun swiftc monitor/Navigation.swift monitor/Transport.swift "$tmp/main.swift" -o "$tmp/test"
python3 - "$tmp" <<'PY'
import json, socket, subprocess, sys
from pathlib import Path

tmp = Path(sys.argv[1])
path = str(tmp / "socket")
server = socket.socket(socket.AF_UNIX)
server.bind(path)
server.listen()
server.settimeout(5)

def connection():
    sock, _ = server.accept()
    sock.settimeout(5)
    return sock.makefile("rwb", buffering=0)

def reply(stream, request, ok=True, **fields):
    stream.write(json.dumps(dict(id=request["id"], ok=ok, **fields)).encode() + b"\n")

proc = subprocess.Popen([tmp / "test", path])
try:
    for index, capabilities in enumerate((["apps-v1"], [], ["apps-v1"])):
        stream = connection()
        request = json.loads(stream.readline())
        assert request["cmd"] == "identify"
        reply(stream, request, data=dict(session_id="home", capabilities=capabilities))
        if index < 2:
            assert stream.readline() == b""
    for n, usage in enumerate(["10,20", "30,40", "50,60"]):
        request = json.loads(stream.readline())
        assert request["cmd"] == "apps-run" and request["app"] == "local/customize"
        assert request["op"] == "local.customize.sample" and request["args"] == {"usage": usage}
        if n == 0:
            reply(stream, request, data=dict(value=dict(ok=True, navigation='[{"window":"w","chat":"c"}]')))
        elif n == 1:
            reply(stream, request, False, error="Paused: this app used too much time")
        else:
            reply(stream, request, False, error_code="apps.op.unknown")
    app = connection()
    keys = set()
    for n in range(2):
        request = json.loads(app.readline())
        assert request["method"] == "action.batch"
        params = request["params"]
        assert params["after"] == "sync" and params["wait"] is True
        assert params["ops"] == [dict(action="goToWorkspace", args=dict(workspace="a"), origin="script"),
                                 dict(action="tab.focus", target="tab_c", origin="script")]
        keys.add(params["idempotency_key"])
        reply(app, request if not n else dict(id="unrelated"), result={})
    assert len(keys) == 2 and proc.wait(timeout=5) == 0
    assert app.readline() == b""
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait()
print("Transport checks passed")
PY
