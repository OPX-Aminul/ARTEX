# ARTEX on Android (Termux + proot-distro)

ARTEX cannot use Docker on a phone. This installer runs ARTEX inside an Ubuntu
proot-distro and runs **PostgreSQL natively in Termux** (outside proot) for
speed and reliability. When Termux opens, it starts the database in the
background and enters Ubuntu automatically. The console listens on
`127.0.0.1:8787` and opens in the phone browser.

## Requirements

- Termux from F-Droid or GitHub (the Play Store build is deprecated).
- An arm64 (aarch64) Android device with about 3 GB of free storage.
- `git` in Termux (the command below installs it when it is missing).

## Install

Run this one command inside Termux (not inside Ubuntu):

```bash
(command -v git >/dev/null || (pkg update -y && pkg install -y git)) && (git clone --depth 1 -b freebuff/707f12650250ab8efb09ccdc https://github.com/OPX-Aminul/ARTEX.git ~/ARTEX 2>/dev/null || git -C ~/ARTEX pull --ff-only) && bash ~/ARTEX/termux/install.sh
```

The command:

- clones or updates the installer checkout in `~/ARTEX`;
- installs `proot-distro` and Ubuntu (`ubuntu`) only when they are missing;
- checks for an existing setup and updates only what is needed (see **Update**);
- installs Termux PostgreSQL if it is missing and creates the `artex` role and
  database when they do not exist, or keeps the existing password;
- installs ARTEX and the tools inside Ubuntu;
- adds the `artex` command inside Ubuntu, the Termux launcher and the auto-start
  hook.

Then **close and reopen Termux**. On every new Termux session:

1. Termux PostgreSQL starts in the background.
2. Termux enters Ubuntu automatically.
3. In Ubuntu, run `artex`. ARTEX starts and listens on `127.0.0.1:8787`.
4. To leave Ubuntu, type `exit`. You return to the Termux shell; type `exit`
   again to close the Termux session.

Open <http://localhost:8787> in the phone browser.

- `artex` from the Termux shell (after `exit` leaves Ubuntu) also works: it
  starts Termux PostgreSQL, takes a wake lock and enters Ubuntu to run ARTEX
  directly. Extra flags pass through (for example
  `artex -addr 127.0.0.1:8790`).
- Stay in the Termux shell on the next login:
  `touch $PREFIX/etc/artex-no-autologin`. The database still starts. Remove the
  file to turn Ubuntu auto-login back on. Set `ARTEX_NO_AUTOLOGIN=1` for one
  session only.
- Disable the auto-start completely: `rm $PREFIX/etc/profile.d/artex.sh`.
- Stop ARTEX: press `Ctrl-C` in the session that runs `artex`. Termux PostgreSQL
  stays up; stop it with `pg_ctl -D $PREFIX/var/lib/postgresql stop` if you want
  the RAM back.

## Update

Run the same install command again (from Termux). It pulls the latest installer
from `~/ARTEX`, then:

- installs Ubuntu only if the rootfs is missing;
- installs Ubuntu packages only if packages from the list are missing;
- downloads the prebuilt ARTEX release only when the latest release tag differs
  from the installed one (stored in `/opt/artex/.artex-release`);
- always refreshes `start-artex.sh`, `/usr/local/bin/artex`, `$PREFIX/bin/artex`,
  `$PREFIX/bin/artex-db-start`, `$PREFIX/etc/profile.d/artex.sh` and the Termux
  config.

Data (`/opt/artex/data`), keys (`/opt/artex/keys`), `config.json`,
`artex.env`, `.dbpass` and the PostgreSQL data are never overwritten. If the
download check fails while ARTEX is already installed, the installer keeps the
installed binary.

If `git -C ~/ARTEX pull --ff-only` fails because you edited files in `~/ARTEX`,
remove that checkout (`rm -rf ~/ARTEX`) and run the command again.

## PostgreSQL: where it runs

proot-distro emulates uid 0 and chown, so the Ubuntu `postgresql` package can
fail there ("wrong ownership", root start refused). The installer therefore
uses **Termux PostgreSQL** by default: `pkg install postgresql` runs on the
Android kernel without proot, so it is faster and well tested. Ubuntu connects
to it over `127.0.0.1:5432`.

| `ARTEX_DB_BACKEND` | Behaviour |
| --- | --- |
| `auto` (default) | Try Termux PostgreSQL first; if that fails, use PostgreSQL inside Ubuntu. |
| `termux` | Use Termux PostgreSQL only; stop with an error if it fails. |
| `proot` | Use the Ubuntu `postgresql` package inside the proot (slower). The installer initialises the cluster as the `postgres` user with `dynamic_shared_memory_type = mmap` and starts it with `pg_ctl`, not `service`/`systemctl`. In this mode Ubuntu PostgreSQL starts when `artex` runs inside Ubuntu. |

## Options

Set these before `bash ~/ARTEX/termux/install.sh`:

| Variable | Default | Effect |
| --- | --- | --- |
| `ARTEX_DB_BACKEND` | `auto` | See the table above. |
| `ARTEX_FROM_SOURCE=1` | `0` | Build the checkout inside Ubuntu instead of downloading the prebuilt release. Needs about 2 GB more storage and 5-20 minutes. |
| `ARTEX_REPO` | `BaaRai/ARTEX` | GitHub repo for the prebuilt `linux-arm64` release. |
| `ARTEX_EXTRA_TOOLS=0` | `1` | Skip optional packages (for example `ffuf`). |
| `ARTEX_DISTRO` | `ubuntu` | proot-distro alias to install and use. |
| `ARTEX_HOME` | `/opt/artex` | Install directory inside Ubuntu. |
| `ARTEX_DB_USER`, `ARTEX_DB_NAME` | `artex` | PostgreSQL user and database (`[a-z0-9_]+`). |
| `ARTEX_DB_PASSWORD` | generated | PostgreSQL password for that user. |

## Files and commands

- Termux:
  - `$PREFIX/bin/artex` — launcher from a Termux shell;
  - `$PREFIX/bin/artex-db-start` — starts only Termux PostgreSQL;
  - `$PREFIX/bin/artex-shell` — enters Ubuntu at login and reopens the Termux
    shell when Ubuntu exits;
  - `$PREFIX/etc/profile.d/artex.sh` — auto-start on interactive Termux login;
  - `$PREFIX/etc/artex-termux.conf`, `$PREFIX/etc/artex-dbpass` (mode 0600),
    `$PREFIX/etc/artex-no-autologin` (optional flag file);
  - Termux PostgreSQL data in `$PREFIX/var/lib/postgresql`, log in
    `$PREFIX/tmp/artex-postgres.log`.
- Ubuntu: `/opt/artex/artex`, `/opt/artex/config.json` (mode 0600),
  `/opt/artex/artex.env`, `/opt/artex/.artex-release`, `/opt/artex/keys/`,
  `/opt/artex/data/`, `/opt/artex/start-artex.sh`,
  `/usr/local/bin/artex`. Log in `/tmp/artex-pg.log` for the Ubuntu
  PostgreSQL backend.
- CLI tools installed inside Ubuntu for agent tasks: `nmap`, `ffuf`, `curl`,
  `wget` (via curl), `git`, `dnsutils` (`dig`), `ping`, `jq`, `nc`, `python3`
  with `pip`, `tmux`, `whois`, `openssl`, `ssh`.

## What works and what does not

Works on Android:

- Console and API on `127.0.0.1:8787`, the traffic recording proxy on
  `127.0.0.1:8788`, chats, tasks, findings, reports, archives, backups.
- Agent Bash/shell/file tools, custom tools, MCP stdio servers and the
  installed CLI tools above.
- Termux PostgreSQL with the embedded schema migrations.

Does not work (Android/proot limits):

- **Docker container sandbox and `artex-runner`.** proot cannot run containers.
  The start script sets `ARTEX_SANDBOX=off`, so agent commands run directly on
  the phone, without the per-task worker container or the egress proxy.
- **Chromium and Playwright** (browser tools, shared live view). Chromium cannot
  run reliably in proot. Use a host-based ARTEX install for browser work.
- **Ghidra sidecar, egress-guard, Docker-based MCP containers, Kubernetes.**
- **Agent isolation.** proot fakes uid 0 and has no real root, so ARTEX's
  isolation self-test cannot pass. The start script sets
  `ARTEX_ALLOW_UNISOLATED=1` and `-exec-uid=-1`: agent processes keep the
  server's identity and can read its keys and config. ARTEX shows an isolation
  warning in the UI. Use this setup only for learning and only on targets you
  are allowed to test.

## Speed and stability tips

- Keep the **default prebuilt install**; `ARTEX_FROM_SOURCE=1` is only for
  testing the checkout.
- Keep **PostgreSQL in Termux**. Do not put database files on `/sdcard`.
- Run `artex` inside Ubuntu (the session that opened automatically) for long
  tasks: Termux holds `termux-wake-lock` so Android does not freeze it when the
  screen is off.
- Android kills extra child processes on some devices. If long tasks get killed,
  allow Termux in battery settings, and on Android 12+ disable the phantom
  process killer as described in the Termux docs (Developer options → "Disable
  child process restrictions" on Android 14+, or
  `adb shell settings put global settings_enable_monitor_phantom_procs false`).
- Keep Termux packages updated (`pkg update && pkg upgrade`): newer proot builds
  are faster and fix fork/setuid hangs.
- Fewer concurrent work agents in the ARTEX settings (for example 1-2) suit a
  phone better than the default 3.

## Troubleshooting

- **`exit` in Ubuntu closes the whole Termux session:** an old auto-start hook
  is still in place. Inside Ubuntu run
  `rm -f /data/data/com.termux/files/usr/etc/profile.d/artex.sh`, close Termux
  and reopen it (you get a Termux shell), then run the install command again.
  The new `artex-shell` helper reopens the Termux shell after Ubuntu exits.
- **Ubuntu still opens automatically after deleting `profile.d/artex.sh`:**
  another Termux startup file may still run `proot-distro login` (for example a
  previous auto-login line in `~/.bashrc`, `~/.profile`, `~/.bash_profile`, or
  another `$PREFIX/etc/profile.d/*.sh`). Find them with
  `grep -rn "proot-distro" ~/.bashrc ~/.profile ~/.bash_profile $PREFIX/etc/profile.d/`
  and comment out or remove those lines (keep a backup first).
- **Termux does not enter Ubuntu automatically:** check that
  `$PREFIX/etc/profile.d/artex.sh` exists, that
  `$PREFIX/etc/artex-no-autologin` does not exist, and that you use bash. You
  can always run `proot-distro login ubuntu` by hand.
- **`artex` inside Ubuntu prints "attempted to run proot-distro in a proot
  session":** an old setup is calling the Termux launcher from inside Ubuntu.
  Rerun the install command and reopen Termux; it adds `/usr/local/bin/artex`,
  and the Termux launcher now runs `/opt/artex/start-artex.sh` directly when it
  is started inside Ubuntu.
- **`artex: command not found` inside Ubuntu:** rerun the install command; it
  recreates `/usr/local/bin/artex`.
- **Termux PostgreSQL does not start:** read `$PREFIX/tmp/artex-postgres.log`.
  `initdb` can hang on some PostgreSQL 17 builds; if that happens, run
  `pkg upgrade` and try again, or install with `ARTEX_DB_BACKEND=proot`.
- **Ubuntu PostgreSQL does not start:** read `/tmp/artex-pg.log` inside Ubuntu.
  Re-running with `ARTEX_DB_BACKEND=termux` avoids it.
- **`proot-distro` not found:** run `pkg update && pkg install -y proot-distro`.
- **Source build runs out of memory:** close other apps, or use the default
  prebuilt install.
- **Port 8787 is busy:** run `artex -addr 127.0.0.1:8790` (flags pass through to
  the ARTEX binary).
- **An agent needs another tool:** install it inside Ubuntu, for example
  `apt-get install -y sqlmap`.
