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

# Exercise the monitor loop against a virtual clock and a fixed topology.
# The first confirmation returns another click even though focus is unchanged.
sed -n '/^private func monitor(/,/^}/p' monitor/monitor.swift >> "$tmp/main.swift"
cat >> "$tmp/main.swift" <<'SWIFT'

enum ProcessInfo { static let processInfo = Clock() }
final class Clock { var systemUptime = 1.0 }
enum Thread {
    static func sleep(forTimeInterval delay: Double) {
        precondition(delay > 0 && delay <= 0.021)
        ProcessInfo.processInfo.systemUptime += delay
    }
}
struct Installation { func check() {} }
let installation: Installation? = nil
func reading(_ cpu: inout [UInt32]) throws -> String { "0,0" }
struct Cache {
    let version = 0, repos = [String: String](), chats = [String: [String: String]]()
    func request(_ sessions: Set<String>, now: Double) -> Cache { self }
}
let metadata = Cache()
let viewsRequest = 2, snapshotRequest = 1
var views = 0, snapshotsRead = [Int](), publications = [Int]()
var lastMethod = 0
struct SampleChannel {
    struct Unsupported: Error {}
    static func discover(_ session: String) throws -> SampleChannel? { fatalError("No session") }
}
func connectToApp() throws -> (Int32, Bool) { (-1, false) }
func runBatch(_ fd: Int32, _ actions: [[String: Any]], buffer: inout [UInt8]) throws {
    fatalError("The simulated app only supports the CLI")
}
func exchange(_ fd: Int32, _ method: Int, buffer: inout [UInt8]) throws -> Data {
    defer { lastMethod = method }
    if method == viewsRequest {
        views += 1
        if views == 24 { throw Failure.socket }
        return Data([views < 3 ? 0 : views < 17 ? 1 : 2])
    }
    precondition(lastMethod == viewsRequest)
    snapshotsRead.append(views)
    let topology = #"""
    {"result":{"topology":{
      "workspaces":[{"id":"a","screens":[]},{"id":"b","screens":[]}],
      "windows":[{"id":"w","workspaces":["a","b"]}]
    }}}
    """#
    return Data(topology.utf8)
}
func sidebarRevisions(_ data: Data) throws -> [Int] { [Int(data[0])] }
func publish(_ usage: String?, _ focus: Selection, _ repos: [String: String]?,
             chats: [String: [String: String]], dryRun: Bool, samples: SampleChannel?) throws -> [Navigation] {
    publications.append(views)
    if publications.count == 2 { return [Navigation(window: "w", space: "b", chat: nil, host: nil)] }
    if publications.count == 3 { return [Navigation(window: "w", space: "a", chat: nil, host: nil)] }
    return []
}
events = []
var cpu = [UInt32]()
do { try monitor(&cpu, dryRun: false) } catch Failure.socket {}
precondition(events == ["select b", "select a"])
precondition(publications == [1, 3, 5, 7, 17])
precondition(snapshotsRead.prefix(9) == [1, 3, 4, 5, 6, 7, 8, 9, 10])
precondition(!snapshotsRead.contains(12) && snapshotsRead.contains(15))
// A direct switch changes the revision without queuing a monitor action.
precondition(snapshotsRead.contains(18) && snapshotsRead.contains(19) && !snapshotsRead.contains(23))
print("Monitor polling checks passed")
SWIFT
xcrun swiftc monitor/Navigation.swift "$tmp/main.swift" -o "$tmp/test-monitor"
"$tmp/test-monitor"
