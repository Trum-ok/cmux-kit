# cmux-kit

A dark theme, chat styles, and a project sidebar for cmux NEXT on macOS.

| Directory | Contents |
| --- | --- |
| `themes/` | GitHub Dark Halftone, based on GitHub Dark Default. The theme uses `github-asymmetric.png` by default. The other PNGs are alternate backgrounds. `github-plus.png` is a compatibility alias for `github-halftone.png`. |
| `agent-pane/` | Chat styles and an optional rule for two-button replies. |
| `sidebar/` | The `local/customize` extension, which lists workspaces, groups chats by project, and shows recent chats. |
| `monitor/` | Swift monitor for CPU, memory, window focus and Git repository names, plus a launchd template. |

## Install or update

Install the Xcode Command Line Tools for Swift and the installer’s `/usr/bin/python3`. The compiled monitor runs directly on macOS and expects cmux NIGHTLY in `/Applications`.

For a full installation, use Node.js 24 and npm. From the repository root, install the build dependencies and check which files will change.

```sh
npm ci
./scripts/install.sh --check
```

The check and the installer both compile the sidebar to `sidebar/main.js` and build the Swift monitor in a temporary directory. The check exits with status 1 if installed files differ or are missing. Save any local edits before installing. The installer updates matching files under `~/.config/cmux-next` and writes the monitor job to `~/Library/LaunchAgents/local.cmux.github-dark.macmeters.plist`. It leaves unrelated files and app settings alone. Files are staged before replacement, with the monitor replaced last. The installer attempts to restore replaced files on errors. A power failure or forced termination can interrupt recovery.

To update only the monitor and its launch agent on an existing installation, use `--monitor-only` with both the check and the installation command. This requires an installed sidebar catalog, skips the Node.js build and preserves the installed sidebar, theme and chat styles.

To pin a project by folder name, put the name on a single line in `.local/pinned-project` before installing. Git ignores this file. If it is missing, the installer preserves the installed pin, including pins from the JavaScript version. Leave the file empty to clear a pin.

```sh
./scripts/install.sh
./scripts/install.sh --check
```

Run the installer again after editing the source files. The running service detects an atomically replaced executable on its next sample or reconnect and loads the new version. If the launch agent configuration changes, reload the job with launchctl.

## Set up a new Mac

After installing the files, select the theme and sidebar in a compatible build of cmux NEXT.

```sh
cmux settings set appearance.themeFile github-halftone
cmux settings set sidebar.workspaceListApp local/customize
cmux settings set sidebar.numbering workspacesOnly
cmux settings validate
cmux settings reload-configuration
```

The monitor starts at login. To start it immediately on a new installation, run the following command once.

```sh
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/local.cmux.github-dark.macmeters.plist"
```

If upgrading a running legacy monitor, unload the old job with `launchctl bootout "gui/$(id -u)/local.cmux.github-dark.macmeters"` before bootstrapping the new job. Verify that the sidebar updates before removing obsolete monitor files.

## Work in multiple windows

Open another window with Command-Shift-N. Each sidebar highlights its own workspace and focused chat. Selecting a workspace or one of its open chats transfers the whole workspace, including its panes and tabs, to the window where you made the selection. This also works when only one window is open and the selected workspace belonged to a window you closed. A workspace can appear in only one window at a time. If moving it would empty the source window, the monitor first creates a replacement workspace there. A chat from history opens in the selected window’s focused pane.

With `sidebar.numbering` set to `workspacesOnly`, the small digits on the right show Command-1 through Command-9 for this window. Workspaces from other windows appear below them without a shortcut. Click one to bring it into the current window. The hints update when workspace order or window membership changes.

Install the sidebar, catalog and monitor together for this behavior. The sidebar binds each mount to a window in creation order and remembers its ID across extension reloads. The monitor uses the cmux window list and the selected tab in each focused pane to track changes.

## Optional reply buttons

To request clickable answers across all local cmux chats, copy `agent-pane/turn-rules.json` to `~/.config/cmux-next/turn-rules.json`. If the destination already exists, append the `cmux-kit-choice-buttons` rule to the existing rules array. Place more specific start rules first because cmux uses the first matching rule per boundary. The theme installer leaves this file alone.

From the next prompt, the rule asks agents to use `acpmux_wrap_up` for a choice between two options at the end of a reply. Each button sends a text reply. Agents without access to the tool can use a numbered list. To disable this behavior, remove the rule by ID.

## Develop the sidebar

Run `npm run build` to type-check the TypeScript sources in `tsconfig.json` order and emit one standalone `sidebar/main.js` for cmux. Git ignores the generated file. No Node.js runtime is needed in the extension.

| Sidebar file | Responsibility |
| --- | --- |
| `cmux.d.ts` | Host API declarations |
| `navigation.ts` | Window bindings, click queue and selection feedback |
| `model.ts` | Chat grouping and discovery of newly opened folders |
| `cards.ts` | Shared pin and expansion settings, unique project labels |
| `projects.ts` | Workspace and project rows, menus and chat previews |
| `winter.ts` | Local New Year countdown |
| `monitor.ts` | Monitor reports, charts and extension entry points |

The sidebar keeps row keys when chats are inserted or removed. When rows trade places, it replaces only the crossing rows so AppKit updates their click targets. A chat moving between Projects and Recents also gets a new key because its indentation changes.

When one window is open, the sidebar switches directly to a workspace listed in that window's latest report if the report is less than six seconds old and no previous selection is pending. The monitor still verifies focus. Chats, transfers and uncertain targets go through the monitor. The last queued click per window is kept for up to five seconds. Only monitor reports with a window list collect navigation. Plain CPU and RAM samples leave it pending. The sidebar checks the requested chat or workspace against actual focus, and warns immediately if no window report has arrived in 16 seconds after the monitor connected.

The monitor reuses the app connection for workspace and tab selection batches. For sidebar reports it connects to the local daemon and checks the session ID against the home session in the app snapshot. Older hosts can use the CLI. The monitor does not retry a dispatched action if the reply is lost. Opening history and moving workspaces still use explicit, ordered CLI steps.

Run `npm test` to rebuild, check JavaScript syntax, type-check the tests and run them against the compiled script. Run `npm run test:system` on macOS to check subprocess deadlines, background metadata reads, navigation across windows, socket transport and installer rollback using isolated fixtures.

## Check the monitor

```sh
./scripts/build-monitor.sh
.local/cmux-monitor --once
.local/cmux-monitor --dry-run
```

The first check prints CPU and RAM percentages after one second. The dry run checks the live cmux socket and local Git metadata, prints usage and a repository count every five seconds, and leaves the sidebar alone. Stop it with Ctrl-C.

The service checks sidebar revisions every 20 ms and reads the full workspace layout every 100 ms while idle. After a revision change it checks the layout at 20 ms intervals for 80 ms to catch delayed direct switches. After a queued action, it reports focus immediately and checks for late updates for 80 ms. Repository names refresh every minute. Git and chat lookups run in the background, so the first dry-run sample can show zero repositories. The monitor refreshes window state before each queued action. It stops when its executable or the sidebar catalog disappears. To inspect the running job, use `launchctl print "gui/$(id -u)/local.cmux.github-dark.macmeters"`.
