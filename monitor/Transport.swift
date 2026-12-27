import Darwin
import Foundation

func connectToApp() throws -> (Int32, Bool) {
    struct Identity: Decodable { let socket_path: String; let methods: [String]? }
    let info = try JSONDecoder().decode(Identity.self, from: run(cmux, ["identify", "--json"], timeout: 3))
    return (try connectSocket(info.socket_path), info.methods?.contains("action.batch") == true)
}

private func connectSocket(_ pathString: String) throws -> Int32 {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(pathString.utf8) + [0]
    guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.socket }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Failure.socket }
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { close(fd); throw Failure.socket }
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

func exchange(_ fd: Int32, _ request: Data, buffer: inout [UInt8]) throws -> Data {
    try request.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let n = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw Failure.socket }
            offset += n
        }
    }
    var data = Data()
    while data.count < 16 * 1024 * 1024 {
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw Failure.socket }
        data.append(buffer, count: n)
        if buffer[n - 1] == 10 { return data }
    }
    throw Failure.socket
}

// The app socket and the session daemon speak different newline-delimited
// protocols. A failed exchange may have executed its mutation. Never replay it.
private func call(_ fd: Int32, _ request: [String: Any], buffer: inout [UInt8]) throws -> [String: Any] {
    let id = UUID().uuidString
    var body = request
    body["id"] = id
    var data = try JSONSerialization.data(withJSONObject: body)
    data.append(10)
    let output = try exchange(fd, data, buffer: &buffer)
    guard let reply = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
          reply["id"] as? String == id, let ok = reply["ok"] as? Bool else { throw Failure.socket }
    if !ok {
        let error = reply["error"] as? String
        if error == "Paused: this app used too much time" { throw Failure.sidebarPaused }
        if request["cmd"] as? String == "apps-run",
           error?.hasPrefix("bad request: unknown variant `apps-run`") == true ||
           reply["error_code"] as? String == "apps.op.unknown" { throw SampleChannel.Unsupported() }
        throw Failure.command
    }
    return reply
}

func runBatch(_ fd: Int32, _ actions: [[String: Any]], buffer: inout [UInt8]) throws {
    let ops = actions.map { $0.merging(["origin": "script"]) { _, new in new } }
    let params: [String: Any] = ["ops": ops, "wait": true, "after": "sync",
                                 "idempotency_key": "mutation_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")]
    _ = try call(fd, ["method": "action.batch", "params": params], buffer: &buffer)
}

// Discover the same local daemon as the CLI and verify its identity against
// the host's home session before sending any window or chat metadata.
final class SampleChannel {
    struct Unsupported: Error {}
    let session: String
    private let fd: Int32
    private var buffer = [UInt8](repeating: 0, count: 16384)

    private init(session: String, fd: Int32) {
        self.session = session
        self.fd = fd
    }

    static func discover(_ session: String) throws -> SampleChannel? {
        struct Daemon: Decodable { let socket: String }
        guard let status = try? run(cmux, ["--json", "daemon", "status"], timeout: 3),
              let daemon = try? JSONDecoder().decode(Daemon.self, from: status),
              let fd = try? connectSocket(daemon.socket) else { return nil }
        let channel = SampleChannel(session: session, fd: fd)
        let reply = try call(fd, ["cmd": "identify"], buffer: &channel.buffer)
        guard let identity = reply["data"] as? [String: Any],
              identity["session_id"] as? String == session else { throw Failure.response }
        guard (identity["capabilities"] as? [String])?.contains("apps-v1") == true else { return nil }
        return channel
    }

    deinit { close(fd) }

    func publish(_ usage: String) throws -> [Navigation] {
        let request: [String: Any] = ["cmd": "apps-run", "app": "local/customize",
                                      "op": "local.customize.sample", "args": ["usage": usage]]
        let reply = try call(fd, request, buffer: &buffer)
        guard let data = reply["data"] as? [String: Any], let value = data["value"] as? [String: Any],
              value["ok"] as? Bool == true else { throw Failure.response }
        guard let navigation = value["navigation"] as? String else { return [] }
        return try JSONDecoder().decode([Navigation].self, from: Data(navigation.utf8))
    }
}
