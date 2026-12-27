import Darwin
import Foundation

enum Failure: Error { case statistics, command, socket, response, sidebarPaused }

// A separate process group lets a timeout stop helpers that inherited stdout.
// Keep the leader unreaped until EOF so its process group ID cannot be reused.
private func spawn(_ executable: String, _ arguments: [String], io: Int32, captureErrors: Bool) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.command }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.command }
    defer { posix_spawnattr_destroy(&attributes) }

    let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
    let stderr = captureErrors ? posix_spawn_file_actions_adddup2(&actions, io, STDERR_FILENO)
                               : posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
    guard stderr == 0,
          posix_spawn_file_actions_adddup2(&actions, io, STDIN_FILENO) == 0,
          posix_spawn_file_actions_adddup2(&actions, io, STDOUT_FILENO) == 0,
          posix_spawnattr_setflags(&attributes, flags) == 0,
          posix_spawnattr_setpgroup(&attributes, 0) == 0 else { throw Failure.command }
    var argv = ([executable] + arguments).map { strdup($0) }
    defer { argv.forEach { free($0) } }
    guard !argv.contains(nil) else { throw Failure.command }
    argv.append(nil)
    var pid: pid_t = 0
    guard posix_spawn(&pid, executable, &actions, &attributes, &argv, environ) == 0 else { throw Failure.command }
    return pid
}

// Read and write concurrently under a single monotonic deadline. A full stdin,
// a descendant holding stdout open, and a process ignoring TERM all share it.
func run(_ executable: String, _ arguments: [String], timeout: Int,
         checkSidebar: Bool = false, input: Data? = nil) throws -> Data {
    let deadline = ProcessInfo.processInfo.systemUptime + Double(timeout)
    var pair: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Failure.command }
    let fd = pair[0]
    defer { close(fd) }
    let pid = try { () throws -> pid_t in
        defer { close(pair[1]) }
        var yes: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0
        else { throw Failure.command }
        return try spawn(executable, arguments, io: pair[1], captureErrors: checkSidebar)
    }()

    var status: Int32 = 0
    var reaped = false
    defer {
        if !reaped {
            kill(-pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        }
    }

    let input = input ?? Data()
    var sent = 0
    if input.isEmpty { shutdown(fd, SHUT_WR) }
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 16384)
    var eof = false
    while true {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw Failure.command }
        if eof {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid { reaped = true; break }
            if result < 0 && errno != EINTR { throw Failure.command }
            usleep(1000)
            continue
        }
        let events = POLLIN | (sent < input.count ? POLLOUT : 0)
        var event = pollfd(fd: fd, events: Int16(events), revents: 0)
        let result = poll(&event, 1, Int32(ceil(remaining * 1000)))
        if result < 0 && errno == EINTR { continue }
        guard result > 0 else { throw Failure.command }
        if event.revents & Int16(POLLOUT) != 0 {
            let n = input.withUnsafeBytes { write(fd, $0.baseAddress! + sent, $0.count - sent) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { throw Failure.command }
            sent += n
            if sent == input.count { shutdown(fd, SHUT_WR) }
        }
        if event.revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0 else { throw Failure.command }
            eof = n == 0
            output.append(buffer, count: n)
        }
    }
    guard status == 0 && sent == input.count else {
        if checkSidebar && String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            == "cmux: apps.host: Paused: this app used too much time" {
            throw Failure.sidebarPaused
        }
        throw Failure.command
    }
    return output
}
