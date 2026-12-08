# ProcessBar

A macOS menu bar app that shows what is running on your machine: coding agents, dev servers, terminal commands, leftover processes and Docker containers. You can stop or restart them, open their ports, and jump straight to the terminal tab they run in.

Everything stays on your Mac: ProcessBar reads `ps`, `lsof` and a few local files, and never talks to the network.

## What you see

The menu bar icon is a small loop. When orphans are left behind, it turns into an alert and shows their number.

Click it to open the panel. Empty sections are hidden.

| Section | What it lists |
|---|---|
| **Agents** | Claude Code, Codex and opencode sessions, with their project. A Claude session lists its running sub-agents (with their model) under it, and agents started by another agent are indented under it. |
| **Commands** | What you typed in a terminal (dev servers, `ssh`, editors…) or what an agent ran through its shell, once it has run for 10 seconds. |
| **Orphans** | Processes left behind when a terminal, a test run or an agent died without cleaning up: a `vite` with no terminal, a Playwright Chrome… |
| **Docker** | Containers, in a section you can fold. It is only checked while the panel is open. |

Each row shows a readable name (`vite`, `pnpm dev`, `ssh prod-db`, `Claude Code`), how long it has run, its project folder (with a branch icon when it is a git repository) and the ports it listens on.

### The status dot (agents)

| Dot | Meaning |
|---|---|
| 🟢 Green | Working. Claude Code reports this itself, even while it waits on the model. Other agents count as working when they use CPU. |
| 🟠 Orange | Waiting for you |
| 🔴 Red | Paused (stopped with a signal), still alive |

## What you can do

- **Click a row** to bring its terminal tab to the front (see [Terminal support](#terminal-support)). For a sub-agent, the click goes to its Claude session.
- **Click a port** (`:5173`) to open `http://localhost:5173`.
- **Stop.** Click once, then click **Stop?** to confirm. The process and everything it started get `SIGTERM`; whatever is still alive after 5 seconds gets `SIGKILL`. Orphans stop at once, and **Stop all** clears the whole section.
- **Pause and resume** a process that runs without a terminal.
- **Restart** an orphan: it starts again in the same folder, and its output goes to `~/Library/Logs/ProcessBar-<name>.log`. The button only shows when the command line can be replayed safely (no quotes, `&&`, `|`, `$( )`…).
- **Docker:** start, stop or restart a container. Right-click a container for more:
  - open its ports
  - show its logs
  - open a shell in it
  - copy its name or ID
  - remove it, once stopped
  - for a container made by Docker Compose: rebuild its service or the whole project, or stop the project
- **Colima:** the box button in the footer starts or stops it.
- **Launch at login** is on after the first run; the checkbox turns it off.

## Terminal support

The app finds the terminal by walking up the parents of the process.

| Terminal | A click on a row… |
|---|---|
| Rex | selects the exact session and tab |
| Terminal.app | selects the exact tab |
| iTerm2 | selects the exact window, tab and split pane |
| WezTerm | selects the exact pane |
| tmux | switches the attached client to the exact pane, then reveals the terminal showing it |
| GNU screen | selects the exact window, then reveals the terminal showing it\* |
| Anything else (Ghostty, kitty, Warp, Alacritty, VS Code, Cursor…) | brings the app forward and raises the window whose title contains the project folder (needs the Accessibility permission) |

\* screen writes the window number into each process's environment, which macOS hides for Apple's own binaries. In a window that only runs tools like `/usr/bin/ssh` or `vim`, the terminal comes forward but the screen window does not change.

## Install

You need macOS 14 or later and Apple's command line tools (`xcode-select --install`), which bring Swift.

```sh
git clone https://github.com/pepito2t/process-bar.git
cd process-bar
./install.sh
```

The script builds the app, copies it to `~/Applications/ProcessBar.app` and starts it. Run it again to update after a `git pull`.

macOS may ask for two permissions, only when you first use what needs them:

- **Automation** (Terminal, iTerm2): to select a tab when you click a row.
- **Accessibility**: to raise the right window in other terminals.

Both can be changed later in System Settings → Privacy & Security.

Docker and Colima are optional. The app looks for `docker` and `colima` in `/opt/homebrew/bin` and `/usr/local/bin`.

### Updates

At launch and every 6 hours, the app checks `main` in the folder you installed from. When there is something new, a line at the bottom of the panel says **Update available** with an **Update** button. Nothing is installed until you click it. The app then pulls, builds and restarts itself, and says **Updated to …** the next time you open the panel.

If it fails, **Log** opens `~/Library/Logs/ProcessBar-update.log`. The version you run is shown at the top right of the panel.

A clone that is on another branch, or has local changes or commits, is left alone. To update it by hand: `git pull && ./install.sh`.

### Uninstall

1. Untick **Launch at login** in the panel.
2. Quit the app with the power button.
3. Delete it: `rm -rf ~/Applications/ProcessBar.app`

## Testing it

Thanks for trying it! These are the parts that have never run outside the author's Mac:

- [ ] Clicking a row in **your** terminal: iTerm2, WezTerm, Ghostty, kitty, Warp, the VS Code/Cursor terminal, tmux or screen inside them.
- [ ] Docker without Colima: Docker Desktop, OrbStack, Rancher Desktop.
- [ ] Launch at login, after restarting the Mac.
- [ ] A process you think is an orphan that is not listed, or one listed that should not be.
- [ ] Names that are still hard to read.
- [ ] The panel on your screen: a size or layout that looks wrong.

To report a problem, [open an issue](https://github.com/pepito2t/process-bar/issues/new) with:

- what you clicked, what you expected and what happened
- your terminal and macOS version
- a screenshot of the panel
- for a wrong row: the output of `ps -o pid,ppid,tty,command -p <pid>`, found by hovering over the row

## Development

```sh
swift build          # debug build
swift test           # tests; the tmux test runs when tmux is installed
./install.sh         # release build, installed and started
```

| File | Role |
|---|---|
| `Sources/ProcessBar/App.swift` | App entry point and model: scanning, signals, restart |
| `Sources/ProcessBar/Processes.swift` | Process scan: names, agents, commands, orphans, ports |
| `Sources/ProcessBar/ProcessList.swift` | The panel |
| `Sources/ProcessBar/TerminalWindow.swift` | Finding and focusing a process's terminal tab |
| `Sources/ProcessBar/Docker.swift` | Containers, Compose and Colima |
| `Sources/ProcessBar/ClaudeSubagents.swift` | Claude Code session status and sub-agents |
| `Sources/ProcessBar/MenuBarIcon.swift` | The menu bar icon |
| `Sources/ProcessBar/Updater.swift` | Self-update from the clone's `main` |
