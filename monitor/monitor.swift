import Darwin
import Foundation

let cmux = "/Applications/cmux NIGHTLY.app/Contents/Resources/bin/cmux"
private let decoder = JSONDecoder()

private func connectToApp() throws -> Int32 {
    struct Identity: Decodable { let socket_path: String }
    let info = try decoder.decode(Identity.self, from: run(cmux, ["identify", "--json"], timeout: 3))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(info.socket_path.utf8) + [0]
    guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.socket }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.socket }
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    var yes: Int32 = 1
    let timeoutSize = socklen_t(MemoryLayout<timeval>.size)
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connected = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addr in
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, timeoutSize) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, timeoutSize) == 0 &&
            connect(fd, addr, length) == 0
        }
    }
    guard connected else { close(fd); throw Failure.socket }
    return fd
}

private let viewsRequest = Data("{\"id\":2,\"method\":\"apps.views\",\"params\":{}}\n".utf8)
private let snapshotRequest = Data("{\"id\":1,\"method\":\"snapshot.get\",\"params\":{}}\n".utf8)

private func exchange(_ fd: Int32, _ request: Data, buffer: inout [UInt8]) throws -> Data {
    let sent = request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    guard sent == request.count else { throw Failure.socket }
    var data = Data()
    while data.count < 16 * 1024 * 1024 {
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard n > 0 else { throw Failure.socket }
        data.append(buffer, count: n)
        if buffer[n - 1] == 10 { return data }
    }
    throw Failure.response
}

private func sidebarRevisions(_ data: Data) throws -> [Int] {
    struct View: Decodable { let app: String; let surface: String; let revision: Int? }
    struct Result: Decodable { let views: [View] }
    struct Response: Decodable { let result: Result }
    return try decoder.decode(Response.self, from: data).result.views
        .filter { $0.app == "local/customize" && $0.surface == "sidebarList" }.compactMap(\.revision)
}

private func publish(_ usage: String?, _ focus: Selection, _ repos: [String: String]?,
                     chats: [String: [String: String]], dryRun: Bool) throws -> [Navigation] {
    let details = focus.chat.flatMap { chats[$0] }
    let windows: [[String: Any]] = focus.windows.map { window in
        let id = focus.session(in: window)
        return ["id": window.id, "space": window.workspace as Any, "chat": id as Any,
                "details": id.flatMap { chats[$0] } as Any, "workspaces": window.workspaces]
    }
    let sample: [Any] = [usage as Any, focus.workspace as Any, focus.chat as Any,
                         repos as Any, details as Any, windows]
    let data = try JSONSerialization.data(withJSONObject: sample, options: .sortedKeys)
    if dryRun {
        if let usage, let repos {
            print("\(usage) (\(repos.count) repositories)")
            fflush(stdout)
        }
        return []
    }
    let output = try run(cmux, ["macmeters", "sample", String(decoding: data, as: UTF8.self), "--json"],
                timeout: 4, checkSidebar: true)
    struct Value: Decodable { let navigation: String? }
    struct Reply: Decodable { let value: Value }
    guard let json = try decoder.decode(Reply.self, from: output).value.navigation else { return [] }
    return try decoder.decode([Navigation].self, from: Data(json.utf8))
}

// Persist the cooldown across socket reconnects, including failed reload attempts.
private struct SidebarRecovery {
    private var nextAttempt = 0.0

    mutating func recover(now: TimeInterval) {
        guard now >= nextAttempt else { return }
        nextAttempt = now + 300
        do {
            _ = try run(cmux, ["ext", "reload", "local/customize", "--json"], timeout: 8)
            NSLog("Reloaded local/customize after a sidebar time limit")
        } catch {
            NSLog("Could not reload local/customize after a sidebar time limit")
        }
    }
}

// The installer replaces the executable atomically. Re-exec the new inode
// on the next sample, even if cmux is currently disconnected.
private struct Installation {
    let path = CommandLine.arguments[0]
    let inode: ino_t

    init() {
        var info = stat()
        guard stat(path, &info) == 0 else { exit(1) }
        inode = info.st_ino
    }

    func check() {
        let catalog = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("catalog.json")
        var info = stat()
        guard stat(path, &info) == 0, FileManager.default.fileExists(atPath: catalog.path) else { exit(0) }
        if info.st_ino != inode {
            execv(path, CommandLine.unsafeArgv)
            exit(1)
        }
    }
}

private let metadata = Metadata()

private func monitor(_ cpu: inout [UInt32], dryRun: Bool) throws {
    let fd = try connectToApp()
    defer { close(fd) }
    var buffer = [UInt8](repeating: 0, count: 16384)
    var previous: Data?
    var last: Selection?
    var revisions = [Int]()
    var nextSnapshot = 0.0
    var confirm = false
    var confirmUntil = 0.0
    var deadline = 0.0
    var generation = -1
    while true {
        let now = ProcessInfo.processInfo.systemUptime
        try autoreleasepool {
            // cmux can serve stale pane focus until it processes a UI request.
            // Drain the views reply first, but use only the snapshot for selection.
            let views = try exchange(fd, viewsRequest, buffer: &buffer)
            let current = try sidebarRevisions(views)
            let due = now >= deadline
            // A pending click changes the sidebar revision before focus moves.
            // Keep the full topology on its slower cadence while idle.
            // Direct workspace switches also change the highlight before the
            // host can report focus. Recheck briefly even without a queued action.
            if last != nil && current != revisions { confirmUntil = now + 0.08 }
            let changed = current != revisions || metadata.version != generation || confirm
            revisions = current
            confirm = false
            guard due || changed || now >= nextSnapshot || now < confirmUntil else { return }
            let data = try exchange(fd, snapshotRequest, buffer: &buffer)
            nextSnapshot = now + 0.1
            guard due || changed || data != previous else { return }
            let focus = try Selection(data)
            previous = data
            guard due || changed || focus != last else { return }
            var usage: String?
            if due {
                installation?.check()
                usage = try reading(&cpu)
                deadline = now + 5
            }
            let sessions = focus.windows.compactMap(focus.session) + [focus.chat].compactMap { $0 }
            let cached = metadata.request(Set(sessions), now: now)
            let requests = try publish(usage, focus, due || cached.version != generation ? cached.repos : nil,
                                       chats: cached.chats, dryRun: dryRun)
            generation = cached.version
            try Navigation.perform(requests) {
                _ = try exchange(fd, viewsRequest, buffer: &buffer)
                return try Selection(exchange(fd, snapshotRequest, buffer: &buffer))
            }
            last = focus
            if !requests.isEmpty {
                // Run one normal cycle immediately so its reply can carry another
                // click. A late focus change gets a short burst of snapshot checks.
                confirm = true
                confirmUntil = ProcessInfo.processInfo.systemUptime + 0.08
            }
        }
        if confirm { continue }
        let delay = now + 0.02 - ProcessInfo.processInfo.systemUptime
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }
}

private let arguments = Array(CommandLine.arguments.dropFirst())
private let installation = arguments == ["--service"] ? Installation() : nil

@main
private struct Monitor {
    static func main() throws {
        guard arguments.isEmpty || [["--once"], ["--dry-run"], ["--service"]].contains(arguments) else { exit(2) }
        var cpu = try ticks()
        sleep(1)
        if arguments == ["--once"] {
            print(try reading(&cpu))
        } else {
            var recovery = SidebarRecovery()
            while true {
                installation?.check()
                do { try monitor(&cpu, dryRun: arguments == ["--dry-run"]) }
                catch Failure.sidebarPaused {
                    if installation != nil { recovery.recover(now: ProcessInfo.processInfo.systemUptime) }
                    sleep(3)
                }
                catch { sleep(3) }
            }
        }
    }
}
