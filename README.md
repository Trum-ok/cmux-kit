# cmux-kit

A dark theme, chat styles, and a project sidebar for cmux NEXT on macOS.

| Directory | Contents |
| --- | --- |
| `themes/` | GitHub Dark Halftone, based on GitHub Dark Default. The theme uses `github-asymmetric.png` by default. The other PNGs are alternate backgrounds. |
| `agent-pane/` | CSS for chat messages and Markdown code blocks. |
| `sidebar/` | The `local/customize` extension, which lists workspaces, groups chats by project, and shows recent chats. |
| `monitor/` | CPU and memory usage, window focus tracking, and a launchd template. |

## Install or update

The installer requires `/usr/bin/python3`. The monitor expects cmux NIGHTLY in `/Applications`.

From the repository root, check which files will change.

```sh
./scripts/install.sh --check
```

The check exits with status 1 if any files differ or are missing. Save any local edits you want to keep before installing. The installer replaces matching files under `~/.config/cmux-next/themes`, `agent-pane`, and `customize`. It leaves unrelated files, app settings, and launchd services untouched.

To pin a project by folder name, put the name on a single line in `.local/pinned-project` before installing. Git ignores this file.

```sh
./scripts/install.sh
./scripts/install.sh --check
```

Run the installer again after editing the source files. Changes do not sync automatically.

## Set up a new Mac

After installing the files, select the theme and sidebar in a compatible build of cmux NEXT.

```sh
cmux settings set appearance.themeFile github-halftone
cmux settings set sidebar.workspaceListApp local/customize
cmux settings set sidebar.numbering workspacesOnly
cmux settings validate
cmux settings reload-configuration
```

If launchd already runs the monitor, skip this step. Otherwise, start it in a separate terminal.

```sh
/usr/bin/python3 -B ~/.config/cmux-next/customize/monitor.py
```
