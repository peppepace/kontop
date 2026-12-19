# kontop

An interactive, htop-style monitor for your containers, written as a single
script: bash for Linux and macOS, PowerShell for Windows. It works with
**docker** and **podman**, and the bash version runs on the stock macOS bash
(3.2) with no extra packages.

![kontop showing containers grouped by compose project](docs/screenshot.png)

## Why another container monitor?

Tools like lazydocker, ctop, oxker and podman-tui are excellent, but each is a
binary to download and install, or needs a language runtime. This one is a
**single file with nothing to install** (bash, or PowerShell on Windows):

- **Runs where you cannot install anything.** Copy one file to a server, a
  jump host or a locked-down machine and run it. The bash version needs only
  bash 3.2 and the tools already there (`awk`, `sed`, `sort`, `tput`); the
  PowerShell version needs only PowerShell.
- **No daemon socket, no API client.** It only calls the `docker` or `podman`
  command line, so it works with whatever context, remote host and permissions
  your CLI already has. The only other call is `kontop --version`, which asks
  GitHub for the latest release.
- **One script for both engines.** The same file drives docker and podman.
- **Readable and hackable.** It is a plain script: you can read it before
  running it and adapt it in minutes.

## Features

- Live CPU and memory meters, plus per-container CPU%, MEM%, memory usage,
  PIDs, network and block I/O.
- Published ports in compact form, health status, uptime and image name.
- Sort by name, CPU or memory used; the cursor follows the container when the
  list is re-sorted.
- Why a container stopped: its exit code, or `oom-killed` when it ran out of
  memory.
- Filter by container or project name as you type.
- Group containers by compose project (or podman pod) and start, stop or
  restart a whole stack or pod.
- Start, stop, restart, pause, kill and remove containers, each with a
  confirmation prompt.
- Live logs, logs in `less` (scroll and search), `inspect`, and a shell inside
  the container.
- Flicker-free: only the lines that changed are redrawn.
- `kontop --version` tells you whether a newer release is available.

## Requirements

On Linux and macOS (for Windows, see [Windows (PowerShell)](#windows-powershell)):

- bash 3.2 or later
- docker or podman
- `tput` (ncurses), `awk`, `sed`, `sort`, `cut`, `mkfifo`
- optional: `less`, for scrollable logs and inspect
- optional: `curl` or `wget`, for `--version` to check for a newer release

All of these are part of a standard Linux or macOS installation.

## Installation

Clone the repository and put the script on your `PATH`:

```sh
git clone https://github.com/peppepace/kontop.git
cd kontop
sudo install -m 755 kontop /usr/local/bin/kontop
```

Or just copy the single `kontop` file wherever you need it and run it.

## Usage

```sh
kontop                            # docker if available, otherwise podman
CONTAINER_ENGINE=podman kontop    # force an engine
kontop --version                  # print the version and check for a newer one
kontop --help                     # show the options (-h works too)
```

The version is also shown at the top of the help screen (`?`). `--version`
also asks GitHub for the latest release (so GitHub sees your IP address) and
says on stderr whether a newer one exists; on Linux and macOS this needs `curl`
or `wget`. kontop never contacts GitHub otherwise.

If you use both engines, a symbolic link whose name starts with `p` prefers
podman: `ln -s kontop ptop`, then run `ptop`.

With rootless podman only the current user's containers are visible; run the
script with `sudo` to see root's containers.

### Environment variables

| Variable | Meaning |
|---|---|
| `CONTAINER_ENGINE` | Engine to use, regardless of the script name (e.g. `CONTAINER_ENGINE=podman kontop`). |
| `KONTOP_SORT` | Initial sort key: `name` (default), `cpu` or `mem` (memory used). |
| `KONTOP_INFRA` | Infra containers of podman pods at startup: `hide` (default) or `show`. |

### Keys

| Key | Action |
|---|---|
| `↑` `↓` / `k` `j` | Previous / next row |
| `PgUp` `PgDn` | Page up / down |
| `g` `G` / `Home` `End` | Top / bottom of the list |
| `c` `m` `n` | Sort by CPU / memory used / name; press the same key again to reverse |
| `/` | Filter by name, project or pod (`Enter` applies, `ESC` cancels or clears) |
| `a` | Show / hide stopped containers |
| `t` | Group by compose project or pod |
| `I` | Show / hide the infra containers of podman pods |
| `l` | Live logs (`q` or `ESC` to go back) |
| `L` | Logs in `less`, to scroll and search (`q` to go back) |
| `s` | Shell in the container (bash if available, otherwise sh) |
| `i` | Inspect |
| `S` | Start / stop |
| `p` | Pause / unpause |
| `r` | Restart |
| `x` | Kill |
| `d` | Remove (forced, after a second confirmation, if the container is active) |
| `?` `h` | Help |
| `q` | Quit |

Every action that changes a container asks for confirmation first.

### Defaults

At startup the list is grouped by compose project or pod, shows only the active
containers and is sorted by name. Press `t` and `a` to change the first two.
While stopped containers are hidden, a project with no active container is not
listed: press `a` to see it.

### Groups

Containers are grouped by the `com.docker.compose.project` label. With podman,
containers without that label are grouped by pod, and a project row also names
the pod its containers run in:

```
 ▾ shop  pod pod_shop  (2/3 active)     a project whose containers share a pod
 ▾ blog  (1/1 active)                   a project outside any pod
 ▾ pod web  (2/2 active)                a pod with no compose project
```

podman-compose puts a project in a pod only with `--in-pod 1`.

The infra container podman adds to a pod is hidden; press `I` (or start with
`KONTOP_INFRA=show`) to see it in the group of its pod.

On a group row, `S` starts or stops and `r` restarts every container of the
group, including the stopped ones (the confirmation says how many), but never
the infra container, which podman runs with the pod. The commands are sent
straight to the engine, so the `depends_on` order of the compose file is
**not** honoured.

### Columns

`NAME STATE HEALTH CPU% MEM% MEM USAGE PORTS UPTIME PIDS IMAGE NET I/O BLOCK I/O`

The first five are always shown; the others appear as the terminal gets wider.

- **STATE** of a stopped container shows its exit code, `exited 0` (dimmed: a
  clean exit) or `exited 137`, and `oom-killed` when the engine reports that it
  ran out of memory.
- **PORTS** lists only the ports published on the host: `8443` (same port in
  the container), `8080→80` (different port), `127.0.0.1:8025` (bound to that
  address only).
- **IMAGE** is the last component of the image name, without registry or digest.
- **MEM%** and **MEM USAGE** are measured against the container's own memory
  limit (the whole memory, when it has none). MEM USAGE is shortened to
  `190M / 15.5G`.
- The CPU meter is scaled on the number of CPUs reported by the engine, which
  on Docker Desktop and podman machine is the VM's, not the host's.
- The memory meter shows the memory used by all containers against the memory
  reported by the engine, for example `2.3G/15.6G 14.7%` (again the VM's on
  Docker Desktop and podman machine). If the engine does not report it, the
  meter shows the sum of MEM% instead.

## Windows (PowerShell)

`kontop.ps1` is the same monitor as a single PowerShell file, with nothing to
install and no Linux tools: only the `docker` or `podman` command is called.

Requirements:

- Windows 11 with Windows Terminal (other terminals and Windows 10 are not
  supported)
- Windows PowerShell 5.1 or PowerShell 7
- docker or podman (podman is best effort and has not been verified)

Run it from the folder that contains the file. The execution policy differs
from machine to machine, and a downloaded file is usually refused by the default
one, so there are two ways to start it.

**One-off, without changing any setting:**

```powershell
powershell -ExecutionPolicy Bypass -File .\kontop.ps1    # Windows PowerShell 5.1
pwsh -ExecutionPolicy Bypass -File .\kontop.ps1          # PowerShell 7
```

`-ExecutionPolicy Bypass` applies only to that run; nothing is saved.

**As `.\kontop.ps1` from an open PowerShell window**, after doing this once:

```powershell
Unblock-File .\kontop.ps1
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

`Unblock-File` removes the "downloaded from the internet" mark that Windows puts
on the file, and `Set-ExecutionPolicy ... RemoteSigned` allows your own and
unblocked scripts to run.

`Set-ExecutionPolicy` is a **permanent** change for your user account. If a
Group Policy sets the policy (`Get-ExecutionPolicy -List` shows `MachinePolicy`
or `UserPolicy`), `-ExecutionPolicy Bypass` has no effect and the script must
be allowed by whoever manages the policy.

The environment variables, the keys, the columns, the groups, `--version` and
`--help` are the same as described above (`$env:CONTAINER_ENGINE = 'podman'` instead of the
`VAR=value` prefix). The differences from the bash version:

- **Built-in viewer.** `L` (logs) and `i` (inspect) open a viewer inside
  kontop instead of `less`; nothing is written to disk. Keys: `↑` `↓` / `k` `j`
  one line, `PgUp` `PgDn` / `Space` one page, `g` `G` / `Home` `End` top and
  bottom, `/` search (`Enter` applies, `ESC` cancels), `n` `N` next / previous
  match, `q` or `ESC` to go back.
- **Live logs.** A line that does not end with a newline appears when the
  line ends. Lines on stdout and stderr that arrive very close together can
  appear in a different order than in the bash version, because the two streams
  are read separately.
- **`ptop`.** There are no symbolic links to rely on: copy the file to
  `ptop.ps1` and run that copy; a name starting with `p` prefers podman, as in
  bash.

## Notes

- **Logs and escape sequences.** Live logs are filtered before reaching the
  terminal: colours are kept, every other escape sequence or control character
  is removed, so log content cannot alter the terminal. The bash version runs
  `less` with `-R` for the same reason; the PowerShell viewer applies the same
  filter.
- **Inspect** shows the container's configuration, including its environment
  variables, which may contain secrets. Nothing is written to disk.
- **Temporary files.** The PowerShell version writes none. The bash version
  keeps a small snapshot file in a private directory (mode 0700, created with
  `mktemp -d`) under `$XDG_RUNTIME_DIR` or `$TMPDIR`, and removes it on exit.
- **bash 3.2.** The screen is refreshed once per second instead of ten times
  per second, and the filter accepts ASCII characters only.

## Tests

The tests need nothing to install. They use fake engines, so no container
engine is needed. Two things are used when available:

- the version suite asks GitHub for the latest release (any answer passes);
- a few PowerShell tests also run against docker when it works, and print
  SKIP otherwise.

How to run them:

- **bash:** `bash tests/run.sh` runs every suite with the bash that runs it. On
  macOS run `/bin/bash tests/run.sh` to test bash 3.2. The parts that need a
  real terminal use `script` (and `less` for the alternate-screen suite); they
  are skipped where these are missing (Git Bash on Windows), and listed as
  SKIP.
- **PowerShell:** `powershell -NoProfile -ExecutionPolicy Bypass -File
  tests/kontop.Tests.ps1`, or the same with `pwsh`. Add `-Filter <text>` to run
  only the tests whose name contains the text.

The CI runs these suites and the linters (shellcheck, PSScriptAnalyzer). It
runs bash 5 on Ubuntu, bash 3.2 on macOS, and Windows PowerShell 5.1 and
PowerShell 7 on Windows.

## Disclaimer

kontop is provided "as is", without warranty of any kind. It can stop, kill
and remove containers, so use it at your own risk: the author accepts no
responsibility for any damage, data loss or other problem caused by its use.
See the [license](LICENSE) for the full terms.

## Credits

Written by Giuseppe Pace, with the assistance of
[Claude](https://claude.com/claude-code) (Anthropic).

## License

[MIT](LICENSE)
