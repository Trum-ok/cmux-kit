#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

let cmux = "mock"
let started = DispatchSemaphore(value: 0)
let release = DispatchSemaphore(value: 0)
func run(_ executable: String, _ arguments: [String], timeout: Int) throws -> Data {
    if arguments[1] == "list" {
        started.signal()
        precondition(release.wait(timeout: .now() + 2) == .success)
        return Data("[]".utf8)
    }
    let match = ["sessionId": arguments[2], "title": "Test"]
    return try JSONSerialization.data(withJSONObject: ["matches": [match]])
}

func waitFor(_ version: Int) {
    let start = ProcessInfo.processInfo.systemUptime
    while metadata.version < version {
        precondition(ProcessInfo.processInfo.systemUptime - start < 2)
        usleep(1000)
    }
}

let metadata = Metadata()
precondition(metadata.request(["a"], now: 1).version == 0)
precondition(started.wait(timeout: .now() + 2) == .success)
// The monitor must still be able to read the cache while Git is blocked.
precondition(metadata.request(["b"], now: 2).version == 0)
release.signal()
waitFor(1)
let first = metadata.request(["b"], now: 3)
precondition(first.chats["a"]?["title"] == "Test")
waitFor(2)
let second = metadata.request(["b"], now: 4)
precondition(second.chats["b"]?["title"] == "Test")
print("Metadata checks passed")
SWIFT
xcrun swiftc monitor/Metadata.swift "$tmp/main.swift" -o "$tmp/test-metadata"
"$tmp/test-metadata"
