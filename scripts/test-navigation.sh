#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

// Link the real navigation code against a recorder so no live windows change.
let cmux = "mock"
enum Failure: Error { case response, socket }
var events = [String]()
func run(_ executable: String, _ arguments: [String], timeout: Int, input: Data? = nil) throws -> Data {
    precondition(executable == cmux)
    if let input {
        let actions = try JSONSerialization.jsonObject(with: input) as! [[String: Any]]
        precondition(actions.map { $0["action"] as! String } == ["goToWorkspace"])
        let target = (actions[0]["args"] as! [String: String])["workspace"]!
        events.append("select \(target)")
    } else if arguments[2] == "moveWorkspaceToWindow" {
        precondition(arguments == ["action", "run", "moveWorkspaceToWindow", "--target", arguments[4],
                                   "--window", arguments[6], "--wait"])
        events.append("move \(arguments[4]) to \(arguments[6])")
    } else {
        precondition(arguments == ["action", "run", "workspace.newBelow", "--target", "b", "--wait"])
        events.append("protect b")
    }
    return Data()
}

func snapshot(_ remaining: [String]) throws -> Selection {
    events.append("snapshot")
    let windows: [[String: Any]] = [
        ["id": "source", "workspaces": remaining],
        ["id": "left", "workspaces": remaining.contains("a") ? ["c"] : ["c", "a"]],
        ["id": "right", "workspaces": ["d"]]
    ]
    let workspaces: [[String: Any]] = ["a", "b", "c", "d"].map { ["id": $0, "screens": []] }
    let tree = ["workspaces": workspaces, "windows": windows]
    return try Selection(JSONSerialization.data(withJSONObject: ["result": ["topology": tree]]))
}

// A second move would close the source window if it used the first snapshot.
let json = #"[{"space":"a","window":"left"},{"space":"b","window":"right"}]"#
let requests = try JSONDecoder().decode([Navigation].self, from: Data(json.utf8))
var snapshots = [["a", "b"], ["b"]]
try Navigation.perform(requests) { try snapshot(snapshots.removeFirst()) }
precondition(events == ["snapshot", "move a to left", "select a", "snapshot", "protect b", "move b to right", "select b"])

// If a refresh fails, reconnect instead of acting on the last known state.
events = []
do {
    try Navigation.perform(requests) {
        guard events.isEmpty else { throw Failure.socket }
        return try snapshot(["a", "b"])
    }
    fatalError("Expected a socket error")
} catch Failure.socket {
    precondition(events == ["snapshot", "move a to left", "select a"])
}
print("Navigation checks passed")
SWIFT
xcrun swiftc monitor/Navigation.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
