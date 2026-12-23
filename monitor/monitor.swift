import Darwin
import Foundation

private let cmux = "/Applications/cmux NIGHTLY.app/Contents/Resources/bin/cmux"
private let host = mach_host_self()
private let decoder = JSONDecoder()
private enum Failure: Error { case statistics, command, socket, response, sidebarPaused }

private func ticks() throws -> [UInt32] {
    var cpu = host_cpu_load_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &cpu) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard status == KERN_SUCCESS else { throw Failure.statistics }
    let (user, system, idle, nice) = cpu.cpu_ticks
    return [user, system, idle, nice]
}

private func reading(_ previous: inout [UInt32]) throws -> String {
    let current = try ticks()
    let delta = zip(current, previous).map { Double($0 &- $1) }
    let total = delta.reduce(0, +)
    let busy = total - delta[Int(CPU_STATE_IDLE)]
    var vm = vm_statistics64_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &vm) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_VM_INFO64, $0, &count)
        }
    }
    guard status == KERN_SUCCESS else { throw Failure.statistics }
    previous = current
    let used = Double(vm.wire_count) + Double(vm.internal_page_count)
             - Double(vm.purgeable_count) + Double(vm.compressor_page_count)
    let ram = 100 * used * Double(vm_kernel_page_size) / Double(ProcessInfo.processInfo.physicalMemory)
    let cpu = 100 * busy / max(1, total)
    return "\(Int(cpu.rounded(.toNearestOrEven))),\(Int(min(100, max(0, ram)).rounded(.toNearestOrEven)))"
}

private func run(_ executable: String, _ arguments: [String], timeout: Int,
                 checkSidebar: Bool = false) throws -> Data {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    task.standardOutput = pipe
    if checkSidebar {
        task.standardError = pipe
    } else {
        task.standardError = FileHandle.nullDevice
    }
    try task.run()
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(timeout)) { [weak task] in
        if let task, task.isRunning { task.terminate() }
    }
    let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        if checkSidebar && String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            == "cmux: apps.host: Paused: this app used too much time" {
            throw Failure.sidebarPaused
        }
        throw Failure.command
    }
    return output
}

// Only capture owner/repo, never credentials or query parameters.
private let origin = try! NSRegularExpression(
    pattern: #"^(?:https?://|ssh://|git://)?(?:[^/@]+@)?[^/:?#]+[/:](?:[0-9]+/)?([\w.-]+/[\w.-]+)/?$"#)

private func repositoryName(_ url: String) -> String? {
    let line = url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let match = origin.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
          let range = Range(match.range(at: 1), in: line) else { return nil }
    let name = line[range]
    return String(name.hasSuffix(".git") ? name.dropLast(4) : name)
}

private func repositories() throws -> [String: String] {
    struct Agent: Decodable { let machine: String?; let cwd: String? }
    let agents = try decoder.decode([Agent].self, from: run(cmux, ["agent", "list", "--json"], timeout: 3))
    let paths = Set(agents.filter { ($0.machine ?? "").isEmpty }.compactMap(\.cwd))
    var result = [String: String]()
    for path in paths where path.hasPrefix("/") && FileManager.default.fileExists(atPath: path + "/.git") {
        let args = ["-C", path, "config", "--local", "--no-includes", "--get", "remote.origin.url"]
        guard let data = try? run("/usr/bin/git", args, timeout: 1),
              let url = String(data: data, encoding: .utf8) else { continue }
        result[path] = repositoryName(url)
    }
    return result
}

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

private struct Selection: Equatable {
    let workspace: String?
    let chat: String?

    init(_ data: Data) throws {
        struct Tab: Decodable { let id: String; let agent_session: String? }
        struct Pane: Decodable { let tabs: [Tab] }
        struct Screen: Decodable { let panes: [Pane] }
        struct Workspace: Decodable { let id: String; let screens: [Screen] }
        struct Focus: Decodable { let tab: String?; let workspace: String? }
        struct Tree: Decodable { let workspaces: [Workspace]; let focus: Focus? }
        struct Result: Decodable { let topology: Tree }
        struct Response: Decodable { let result: Result }
        let tree = try decoder.decode(Response.self, from: data).result.topology
        workspace = tree.focus?.workspace
        let space = tree.workspaces.first { $0.id == tree.focus?.workspace }
        chat = space?.screens.lazy.flatMap(\.panes).flatMap(\.tabs)
            .first { $0.id == tree.focus?.tab }?.agent_session
    }
}

// An open tab can be absent from the sidebar's chat.list feed.
private func chatDetails(_ id: String) throws -> [String: String]? {
    struct Match: Decodable { let sessionId: String; let title: String?; let cwd: String? }
    struct Result: Decodable { let matches: [Match] }
    let data = try run(cmux, ["agent", "resolve", id, "--json"], timeout: 1)
    guard let chat = try decoder.decode(Result.self, from: data).matches.first(where: { $0.sessionId == id })
    else { return nil }
    return ["id": id, "title": chat.title ?? "", "cwd": chat.cwd ?? ""]
}

private func publish(_ usage: String?, _ focus: Selection, _ repos: [String: String]?,
                     details: [String: String]?, dryRun: Bool) throws {
    let sample: [Any] = [usage as Any, focus.workspace as Any, focus.chat as Any, repos as Any, details as Any]
    let data = try JSONSerialization.data(withJSONObject: sample)
    if dryRun {
        if let usage, let repos {
            print("\(usage) (\(repos.count) repositories)")
            fflush(stdout)
        }
        return
    }
    _ = try run(cmux, ["macmeters", "sample", String(decoding: data, as: UTF8.self), "--json"],
                timeout: 4, checkSidebar: true)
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

private func monitor(_ cpu: inout [UInt32], dryRun: Bool) throws {
    let fd = try connectToApp()
    defer { close(fd) }
    var buffer = [UInt8](repeating: 0, count: 16384)
    var previous: Data?
    var last: Selection?
    var repos = [String: String]()
    var chats = [String: [String: String]]()
    var deadline = 0.0, refresh = 0.0
    while true {
        let now = ProcessInfo.processInfo.systemUptime
        try autoreleasepool {
            // cmux can serve stale pane focus until it processes a UI request.
            // Drain the views reply first, but use only the snapshot for selection.
            _ = try exchange(fd, viewsRequest, buffer: &buffer)
            let data = try exchange(fd, snapshotRequest, buffer: &buffer)
            let due = now >= deadline
            guard due || data != previous else { return }
            let focus = try Selection(data)
            previous = data
            guard due || focus != last else { return }
            var usage: String?
            if due {
                installation?.check()
                usage = try reading(&cpu)
                deadline = now + 5
                if now >= refresh {
                    repos = (try? repositories()) ?? repos
                    chats.removeAll()
                    refresh = now + 60
                }
            }
            if let id = focus.chat, chats[id] == nil {
                chats[id] = try? chatDetails(id)
            }
            try publish(usage, focus, due ? repos : nil, details: focus.chat.flatMap { chats[$0] }, dryRun: dryRun)
            last = focus
        }
        let delay = now + 0.1 - ProcessInfo.processInfo.systemUptime
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
    }
}

private let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.isEmpty || [["--once"], ["--dry-run"], ["--service"]].contains(arguments) else { exit(2) }
private let installation = arguments == ["--service"] ? Installation() : nil
private var cpu = try ticks()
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
