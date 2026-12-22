#!/usr/bin/env bash
# ARTEX installer for Android: Termux + proot-distro (Ubuntu).
#
# Run this inside Termux from the checkout:
#   bash termux/install.sh
#
# PostgreSQL runs natively in Termux by default (fast, no proot emulation).
# You stay in the Termux shell: typing 'artex' starts ARTEX inside an Ubuntu
# proot-distro automatically (no manual login to Ubuntu). If Termux PostgreSQL
# cannot be set up, the installer falls back to PostgreSQL inside Ubuntu.
set -euo pipefail

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok() { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DISTRO="${ARTEX_DISTRO:-ubuntu}"
ARTEX_HOME="${ARTEX_HOME:-/opt/artex}"
ARTEX_DB_BACKEND="${ARTEX_DB_BACKEND:-auto}"
DB_USER="${ARTEX_DB_USER:-artex}"
DB_NAME="${ARTEX_DB_NAME:-artex}"

case "$ARTEX_DB_BACKEND" in
  auto | termux | proot) ;;
  *) die "ARTEX_DB_BACKEND must be auto, termux or proot (got '$ARTEX_DB_BACKEND')" ;;
esac
case "$DB_USER" in '' | *[!a-z0-9_]*) die "ARTEX_DB_USER must match [a-z0-9_]+ (got '$DB_USER')" ;; esac
case "$DB_NAME" in '' | *[!a-z0-9_]*) die "ARTEX_DB_NAME must match [a-z0-9_]+ (got '$DB_NAME')" ;; esac

if [ ! -d /data/data/com.termux/files/usr ]; then
  die "this installer runs in Termux on Android. On a normal Linux host use ./install.sh or ./start.sh instead."
fi
export PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
CONF_DIR="$PREFIX/etc"
DBPASS_FILE="$CONF_DIR/artex-dbpass"
PG_DIR="$PREFIX/var/lib/postgresql"
PG_LOG="$PREFIX/tmp/artex-postgres.log"

if ! command -v proot-distro >/dev/null 2>&1; then
  info "installing proot-distro ..."
  pkg update >/dev/null 2>&1 || true
  pkg install -y proot-distro || die "could not install proot-distro; run 'pkg update && pkg install proot-distro' and retry"
fi

# proot-distro v5 stores containers under containers/<name>/rootfs; older
# versions use installed-rootfs/<name>. Accept both layouts.
ROOTFS_LEGACY="$PREFIX/var/lib/proot-distro/installed-rootfs/$DISTRO"
ROOTFS_NEW="$PREFIX/var/lib/proot-distro/containers/$DISTRO/rootfs"
if [ ! -d "$ROOTFS_LEGACY" ] && [ ! -d "$ROOTFS_NEW" ]; then
  info "Ubuntu ($DISTRO) is not installed yet; installing it now (one-time download) ..."
  proot-distro install "$DISTRO"
else
  ok "Ubuntu ($DISTRO) already installed"
fi
if [ -x "$ROOTFS_LEGACY$ARTEX_HOME/artex" ] || [ -x "$ROOTFS_NEW$ARTEX_HOME/artex" ]; then
  info "existing ARTEX setup found: checking for updates (data, keys and database are kept)"
fi

# ── PostgreSQL natively in Termux (outside proot: fast and reliable) ─────────
termux_postgres_up() { pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null; }

setup_termux_postgres() {
  if ! command -v pg_ctl >/dev/null 2>&1; then
    info "installing Termux PostgreSQL ..."
    pkg install -y postgresql || return 1
  fi
  mkdir -p "$CONF_DIR" "$PREFIX/tmp"
  if [ ! -f "$PG_DIR/PG_VERSION" ]; then
    info "initialising Termux PostgreSQL (one time) ..."
    mkdir -p "$PG_DIR"
    initdb "$PG_DIR" >/dev/null 2>&1 || {
      warn "Termux PostgreSQL initdb failed"
      return 1
    }
  fi
  if ! grep -q '^dynamic_shared_memory_type' "$PG_DIR/postgresql.conf" 2>/dev/null; then
    echo "dynamic_shared_memory_type = mmap" >>"$PG_DIR/postgresql.conf"
  fi
  if ! termux_postgres_up; then
    info "starting Termux PostgreSQL ..."
    pg_ctl -D "$PG_DIR" -l "$PG_LOG" -w start >/dev/null 2>&1 || {
      warn "Termux PostgreSQL did not start (see $PG_LOG)"
      return 1
    }
  fi
  local i
  for i in $(seq 1 15); do termux_postgres_up && break; sleep 1; done
  termux_postgres_up || return 1

  local pw pw_sql
  if [ -n "${ARTEX_DB_PASSWORD:-}" ]; then
    pw="$ARTEX_DB_PASSWORD"
  elif [ -f "$DBPASS_FILE" ]; then
    pw="$(cat "$DBPASS_FILE")"
  else
    pw="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
  ( umask 077; printf '%s' "$pw" >"$DBPASS_FILE" )
  pw_sql="${pw//\'/\'\'}"
  # Connect over TCP: this matches the pg_isready check above and does not
  # depend on where the server put its Unix socket.
  local pg_err
  pg_err="$(mktemp)"
  if ! printf '%s\n' \
    "DO \$\$" \
    "BEGIN" \
    "  IF EXISTS (SELECT FROM pg_roles WHERE rolname = '${DB_USER}') THEN" \
    "    ALTER ROLE ${DB_USER} WITH LOGIN PASSWORD '${pw_sql}';" \
    "  ELSE" \
    "    CREATE ROLE ${DB_USER} WITH LOGIN PASSWORD '${pw_sql}';" \
    "  END IF;" \
    "END" \
    "\$\$;" |
    psql -h 127.0.0.1 -p 5432 -q -v ON_ERROR_STOP=1 -d postgres >/dev/null 2>"$pg_err"; then
    warn "could not create the PostgreSQL role in Termux: $(tail -n 1 "$pg_err" 2>/dev/null)"
    rm -f "$pg_err"
    return 1
  fi
  rm -f "$pg_err"
  if ! psql -h 127.0.0.1 -p 5432 -tAc "SELECT 1 FROM pg_database WHERE datname = '${DB_NAME}'" -d postgres 2>/dev/null | grep -q 1; then
    if ! createdb -h 127.0.0.1 -p 5432 -O "$DB_USER" "$DB_NAME" >/dev/null 2>"$pg_err"; then
      warn "could not create the PostgreSQL database in Termux: $(tail -n 1 "$pg_err" 2>/dev/null)"
      rm -f "$pg_err"
      return 1
    fi
  fi
  rm -f "$pg_err"
  ARTEX_DB_PASSWORD="$pw"
  ok "Termux PostgreSQL ready: database '${DB_NAME}', user '${DB_USER}'"
  return 0
}

BACKEND="$ARTEX_DB_BACKEND"
if [ "$BACKEND" = "auto" ] || [ "$BACKEND" = "termux" ]; then
  if setup_termux_postgres; then
    BACKEND=termux
  elif [ "$BACKEND" = "termux" ]; then
    die "Termux PostgreSQL setup failed; check $PG_LOG, or run again with ARTEX_DB_BACKEND=proot"
  else
    warn "Termux PostgreSQL is not usable here; using PostgreSQL inside Ubuntu instead (slower)"
    BACKEND=proot
    # Free port 5432 so the Ubuntu PostgreSQL can start.
    if command -v pg_ctl >/dev/null 2>&1 && [ -f "$PG_DIR/PG_VERSION" ]; then
      pg_ctl -D "$PG_DIR" -w stop >/dev/null 2>&1 || true
    fi
  fi
fi

# ── ARTEX inside the Ubuntu proot ────────────────────────────────────────────
info "setting up ARTEX inside the Ubuntu proot ..."
proot-distro login "$DISTRO" --bind "$REPO_DIR:/mnt" -- \
  env ARTEX_HOME="$ARTEX_HOME" \
  ARTEX_DB_BACKEND="$BACKEND" \
  ARTEX_DB_USER="$DB_USER" \
  ARTEX_DB_NAME="$DB_NAME" \
  ARTEX_DB_PASSWORD="${ARTEX_DB_PASSWORD:-}" \
  ARTEX_FROM_SOURCE="${ARTEX_FROM_SOURCE:-0}" \
  ARTEX_REPO="${ARTEX_REPO:-BaaRai/ARTEX}" \
  ARTEX_EXTRA_TOOLS="${ARTEX_EXTRA_TOOLS:-1}" \
  bash /mnt/termux/setup-ubuntu.sh

# ── Termux launcher ──────────────────────────────────────────────────────────
mkdir -p "$CONF_DIR" "$PREFIX/bin"
cat >"$CONF_DIR/artex-termux.conf" <<EOF
ARTEX_DISTRO='$DISTRO'
ARTEX_HOME='$ARTEX_HOME'
ARTEX_DB_BACKEND='$BACKEND'
EOF
chmod 644 "$CONF_DIR/artex-termux.conf"
cp "$REPO_DIR/termux/launcher.sh" "$PREFIX/bin/artex"
cp "$REPO_DIR/termux/launcher.sh" "$PREFIX/bin/artex-db-start"
chmod 755 "$PREFIX/bin/artex" "$PREFIX/bin/artex-db-start"
# Older versions installed an auto-login helper; remove it so Termux stays in
# the Termux shell.
rm -f "$PREFIX/bin/artex-shell" "$PREFIX/etc/artex-no-autologin"
ok "launcher installed: $PREFIX/bin/artex"

# ── Auto-start when Termux opens ─────────────────────────────────────────────
# profile.d runs on each interactive Termux login shell: start Termux
# PostgreSQL in the background. The shell stays in Termux; typing 'artex'
# starts ARTEX inside Ubuntu.
mkdir -p "$PREFIX/etc/profile.d"
cat >"$PREFIX/etc/profile.d/artex.sh" <<'EOF'
# ARTEX auto-start (installed by termux/install.sh).
# Starts the Termux PostgreSQL database in the background when Termux opens.
# You stay in the Termux shell: run 'artex' to start ARTEX.
# Remove this file to disable the database auto-start.
case $- in
  *i*) ;;
  *) return 0 2>/dev/null || exit 0 ;;
esac
if [ -d /data/data/com.termux/files/usr ] && [ -n "${PREFIX:-}" ] &&
   [ -x "$PREFIX/bin/artex-db-start" ]; then
  "$PREFIX/bin/artex-db-start" </dev/null >/dev/null 2>&1 &
fi
EOF
chmod 644 "$PREFIX/etc/profile.d/artex.sh"
ok "auto-start installed: $PREFIX/etc/profile.d/artex.sh"

# An old auto-login line in a Termux startup file would still open Ubuntu when
# Termux starts. Warn about it instead of editing the user's dotfiles.
for f in "$HOME/.bashrc" "$HOME/.profile" "$HOME/.bash_profile" "$PREFIX/etc/profile.d"/*.sh; do
  [ -f "$f" ] || continue
  if grep -Eq '^[[:space:]]*(exec[[:space:]]+)?proot-distro[[:space:]]+login' "$f" 2>/dev/null; then
    warn "old auto-login found in $f: comment out or remove its 'proot-distro login' line"
  fi
done
echo
echo "Close and reopen Termux (or run: . $PREFIX/etc/profile.d/artex.sh)."
echo "Termux starts PostgreSQL in the background. You stay in Termux."
echo "Run this in Termux to start ARTEX:"
echo "  artex"
echo "ARTEX runs inside Ubuntu automatically. Press Ctrl-C to stop it."
echo "Then open http://localhost:8787 in your phone browser."
