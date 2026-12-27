import Foundation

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
    let agents = try JSONDecoder().decode([Agent].self, from: run(cmux, ["agent", "list", "--json"], timeout: 3))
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

// An open tab can be absent from the sidebar's chat.list feed.
private func chatDetails(_ id: String) throws -> [String: String]? {
    struct Match: Decodable { let sessionId: String; let title: String?; let cwd: String? }
    struct Result: Decodable { let matches: [Match] }
    let data = try run(cmux, ["agent", "resolve", id, "--json"], timeout: 1)
    guard let chat = try JSONDecoder().decode(Result.self, from: data).matches.first(where: { $0.sessionId == id })
    else { return nil }
    return ["id": id, "title": chat.title ?? "", "cwd": chat.cwd ?? ""]
}

// Never wait for Git or chat lookups on the navigation loop. Keep one
// outstanding batch and publish its result on the next snapshot.
final class Metadata {
    struct Snapshot {
        var version = 0
        var repos = [String: String]()
        var chats = [String: [String: String]]()
    }

    private let lock = NSLock()
    private var snapshot = Snapshot()
    private var refresh = 0.0
    private var pending = false
    private var attempted = Set<String>()

    var version: Int {
        lock.lock()
        defer { lock.unlock() }
        return snapshot.version
    }

    func request(_ sessions: Set<String>, now: TimeInterval) -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        guard !pending else { return snapshot }
        let refreshAll = now >= refresh
        if refreshAll {
            refresh = now + 60
            attempted.removeAll()
        }
        let missing = sessions.subtracting(attempted)
        guard refreshAll || !missing.isEmpty else { return snapshot }
        attempted.formUnion(missing)
        pending = true
        DispatchQueue.global(qos: .utility).async { [self] in
            var details = [String: [String: String]]()
            for id in missing { details[id] = try? chatDetails(id) }
            let repos = refreshAll ? try? repositories() : nil
            lock.lock()
            defer { lock.unlock() }
            if let repos { snapshot.repos = repos }
            if refreshAll { snapshot.chats.removeAll() }
            snapshot.chats.merge(details) { _, new in new }
            snapshot.version += 1
            pending = false
        }
        return snapshot
    }
}
