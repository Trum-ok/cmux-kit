# cmux-kit

A dark theme, chat styles, and a project sidebar for cmux NEXT on macOS.

| Directory | Contents |
| --- | --- |
| `themes/` | GitHub Dark Halftone, based on GitHub Dark Default. The theme uses `github-asymmetric.png` by default. The other PNGs are alternate backgrounds. |
| `agent-pane/` | Chat styles and an optional rule for two-button replies. |
| `sidebar/` | The `local/customize` extension, which lists workspaces, groups chats by project, and shows recent chats. |
| `monitor/` | Swift monitor for CPU, memory, window focus and Git repository names, plus a launchd template. |

## Install or update

Install the Xcode Command Line Tools for Swift and the installer’s `/usr/bin/python3`. The compiled monitor runs directly on macOS and expects cmux NIGHTLY in `/Applications`.

From the repository root, check which files will change.

```sh
./scripts/install.sh --check
```

The check builds the Swift executable in a temporary directory. It exits with status 1 if installed files differ or are missing. Save any local edits before installing. The installer updates matching files under `~/.config/cmux-next` and writes the monitor job to `~/Library/LaunchAgents/local.cmux.github-dark.macmeters.plist`. It leaves unrelated files and app settings alone.

To update only the monitor and its launch agent on an existing installation, use `--monitor-only` with both the check and the installation command. This preserves the installed sidebar, theme and chat styles.

To pin a project by folder name, put the name on a single line in `.local/pinned-project` before installing. Git ignores this file.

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

## Check the monitor

```sh
./scripts/build-monitor.sh
.local/cmux-monitor --once
.local/cmux-monitor --dry-run
```

The first check prints CPU and RAM percentages after one second. The dry run checks the live cmux socket and local Git metadata, prints usage and a repository count every five seconds, and leaves the sidebar alone. Stop it with Ctrl-C.

The service checks focus every 100 ms and refreshes repository names every minute. It stops when its executable or the sidebar catalog disappears. To inspect the running job, use `launchctl print "gui/$(id -u)/local.cmux.github-dark.macmeters"`.
