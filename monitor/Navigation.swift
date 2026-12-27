import Foundation

private struct Tab: Decodable, Equatable {
    let id: String
    let agent_session: String?
}

private struct Pane: Decodable, Equatable {
    let id: String
    let selected_tab: String?
    let tabs: [Tab]
}

struct Window: Decodable, Equatable {
    let id: String
    let workspace: String?
    let focused_pane: String?
    let workspaces: [String]
}

struct Selection: Equatable {
    let homeSession: String?
    let workspace: String?
    let chat: String?
    let windows: [Window]
    fileprivate let panes: [String: [Pane]]

    func session(in window: Window) -> String? {
        let pane = panes[window.workspace ?? ""]?.first { $0.id == window.focused_pane }
        return pane?.tabs.first { $0.id == pane?.selected_tab }?.agent_session
    }

    init(_ data: Data) throws {
        struct Screen: Decodable { let panes: [Pane] }
        struct Workspace: Decodable { let id: String; let screens: [Screen] }
        struct Focus: Decodable { let tab: String?; let workspace: String? }
        struct Session: Decodable { let id: String; let home: Bool? }
        struct Tree: Decodable { let sessions: [Session]?; let workspaces: [Workspace]; let focus: Focus?; let windows: [Window] }
        struct Result: Decodable { let topology: Tree }
        struct Response: Decodable { let result: Result }
        let tree = try JSONDecoder().decode(Response.self, from: data).result.topology
        homeSession = tree.sessions?.first { $0.home == true }?.id
        windows = tree.windows
        panes = Dictionary(tree.workspaces.map { ($0.id, $0.screens.flatMap(\.panes)) },
                           uniquingKeysWith: { first, _ in first })
        workspace = tree.focus?.workspace
        chat = panes[workspace ?? ""]?.lazy.flatMap(\.tabs)
            .first { $0.id == tree.focus?.tab }?.agent_session
    }
}

// The extension action API accepts arguments but no explicit target. Resolve
// the click against the live topology and keep the set of allowed actions fixed.
struct Navigation: Decodable {
    let window: String
    let space: String?
    let chat: String?
    let host: String?

    // A preceding request can move the last workspace or create a tab.
    // A broken socket must reach the reconnect loop, unlike a failed action.
    typealias Batch = ([[String: Any]]) throws -> Void

    static func perform(_ requests: [Navigation], batch: Batch = cliBatch, current: () throws -> Selection) throws {
        for request in requests {
            let state = try current()
            do { try request.open(in: state, batch: batch) }
            catch Failure.socket { throw Failure.socket }
            catch { NSLog("Could not open sidebar selection in its window") }
        }
    }

    private func open(in state: Selection, batch: Batch) throws {
        guard let destination = state.windows.first(where: { $0.id == window }) else { throw Failure.response }
        var target = space
        var tab: String?
        if let chat {
            for (id, panes) in state.panes {
                if let match = panes.lazy.flatMap(\.tabs).first(where: { $0.agent_session == chat }) {
                    target = id
                    tab = match.id
                    if destination.workspaces.contains(id) { break }
                }
            }
            if tab == nil {
                guard let pane = destination.focused_pane else { throw Failure.response }
                var args = ["--target", pane, "--session", chat]
                if let host { args += ["--host", host] }
                struct Opened: Decodable { let workspace: String; let tab: String }
                struct Reply: Decodable { let result: Opened }
                let output = try run(cmux, ["--json", "action", "run", "agent.openSessionTab", "--wait"] + args,
                                     timeout: 4)
                let opened = try JSONDecoder().decode(Reply.self, from: output).result
                guard opened.workspace == destination.workspace else { throw Failure.response }
                _ = try run(cmux, ["action", "run", "tab.focus", "--target", opened.tab, "--wait"], timeout: 4)
                return
            }
        }
        // Workspaces in a closed window still exist in the session. They have
        // no current owner and need to be attached to the destination first.
        guard let target, state.panes[target] != nil else { throw Failure.response }
        var actions = [[String: Any]]()
        if !destination.workspaces.contains(target) {
            let owner = state.windows.first { $0.workspaces.contains(target) }
            // Moving the last workspace would close the source window.
            if owner?.workspaces.count == 1 {
                _ = try run(cmux, ["action", "run", "workspace.newBelow", "--target", target, "--wait"], timeout: 4)
            }
            // A batch resolves focus against the old owner. Wait for cmux to
            // attach the workspace before asking it to select a workspace or tab.
            _ = try run(cmux, ["action", "run", "moveWorkspaceToWindow", "--target", target,
                               "--window", window, "--wait"], timeout: 4)
        }
        if destination.workspace != target {
            actions.append(["action": "goToWorkspace", "args": ["workspace": target]])
        }
        if let tab { actions.append(["action": "tab.focus", "target": tab]) }
        guard !actions.isEmpty else { return }
        try batch(actions)
    }

    static func cliBatch(_ actions: [[String: Any]]) throws {
        _ = try run(cmux, ["action", "run", "-"], timeout: 4,
                    input: JSONSerialization.data(withJSONObject: actions))
    }
}
