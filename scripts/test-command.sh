#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cat > "$temp/main.swift" <<'SWIFT'
import Darwin
import Foundation

func expectTimeout(_ script: String, input: Data? = nil) throws {
    let start = ProcessInfo.processInfo.systemUptime
    do {
        _ = try run("/bin/sh", ["-c", script], timeout: 1, input: input)
        fatalError("Timed out command returned successfully")
    } catch Failure.command {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        precondition((0.95..<2).contains(elapsed), "Unexpected timeout after \(elapsed) s")
    }
}

// Both directions exceed the kernel buffer. A synchronous write before
// draining the reader would block when the child writes first.
let payload = Data(repeating: 0x61, count: 1024 * 1024)
let output = try run("/bin/sh", ["-c", "head -c 1048576 /dev/zero; cat"], timeout: 3, input: payload)
precondition(output == Data(count: payload.count) + payload)

do {
    _ = try run("/bin/sh", ["-c", "echo 'cmux: apps.host: Paused: this app used too much time' >&2; exit 1"],
                timeout: 1, checkSidebar: true)
    fatalError("Expected a sidebar error")
} catch Failure.sidebarPaused {}

try expectTimeout("trap '' TERM; exec sleep 5")
try expectTimeout("sleep 5 & exit 0")
try expectTimeout("exec 0<&- 1>&-; exec sleep 5")
try expectTimeout("exec sleep 5", input: payload)
let recovered = try run("/bin/echo", ["ok"], timeout: 1)
precondition(recovered == Data("ok\n".utf8))
print("Monitor command checks passed")
SWIFT
xcrun swiftc monitor/Command.swift "$temp/main.swift" -o "$temp/test-command"
"$temp/test-command"
