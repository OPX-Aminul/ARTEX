# ARTEX on Android (Termux + proot-distro)

ARTEX cannot use Docker on a phone. This installer runs ARTEX inside an Ubuntu
proot-distro and runs **PostgreSQL natively in Termux** (outside proot) for
speed and reliability. The console listens on `127.0.0.1:8787` and opens in the
phone browser.

## Requirements

- Termux from F-Droid or GitHub (the Play Store build is deprecated).
- An arm64 (aarch64) Android device with about 3 GB of free storage.
- The ARTEX checkout inside Termux, for example:

  ```bash
  pkg install -y git
  git clone https://github.com/OPX-Aminul/ARTEX.git
  cd ARTEX
  ```

## Install and start

```bash
bash termux/install.sh    # run inside Termux
artex                     # start ARTEX (after the install)
```

Then open <http://localhost:8787> in the phone browser.

- `artex` (in Termux) starts Termux PostgreSQL if it is stopped, takes a wake
  lock so Android does not freeze ARTEX when the screen is off, and enters the
  Ubuntu proot.
- Stop: press `Ctrl-C` in the Termux session that runs `artex`. Termux
  PostgreSQL stays up; stop it with
  `pg_ctl -D $PREFIX/var/lib/postgresql stop` if you want the RAM back.
- Update: `git pull` in the checkout, then run `bash termux/install.sh` again.
  The database, the password and `/opt/artex/keys` are kept.
- Run straight inside Ubuntu (Termux PostgreSQL must already run):

  ```bash
  proot-distro login ubuntu -- /opt/artex/start-artex.sh
  ```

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
| `proot` | Use the Ubuntu `postgresql` package inside the proot (slower). The installer initialises the cluster as the `postgres` user with `dynamic_shared_memory_type = mmap` and starts it with `pg_ctl`, not `service`/`systemctl`. |

## Options

Set these before `bash termux/install.sh`:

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

- Termux: `$PREFIX/bin/artex` (launcher), `$PREFIX/etc/artex-termux.conf`,
  `$PREFIX/etc/artex-dbpass` (mode 0600), Termux PostgreSQL data in
  `$PREFIX/var/lib/postgresql`, log in `$PREFIX/tmp/artex-postgres.log`.
- Ubuntu: `/opt/artex/artex`, `/opt/artex/config.json` (mode 0600),
  `/opt/artex/artex.env`, `/opt/artex/keys/`, `/opt/artex/data/`,
  `/opt/artex/start-artex.sh`. Log in `/tmp/artex-pg.log` for the Ubuntu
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
- Run `artex` from Termux (it holds `termux-wake-lock`) for long tasks.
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
  `proot-distro login ubuntu` then `apt-get install -y sqlmap`.
