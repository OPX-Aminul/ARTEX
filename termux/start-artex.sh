#!/usr/bin/env bash
# Starts ARTEX inside the proot-distro Ubuntu rootfs. The 'artex' command in
# Ubuntu (/usr/local/bin/artex) and the 'artex' launcher in Termux call this script.
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$APP_DIR"

export ARTEX_CONFIG="$APP_DIR/config.json"
export ARTEX_JWT_KEY_DIR="${ARTEX_JWT_KEY_DIR:-$APP_DIR/keys}"
export ARTEX_SKILL_DIR="${ARTEX_SKILL_DIR:-$APP_DIR/skills}"
# proot-distro cannot run Docker containers and cannot give real root, so the
# container sandbox and the agent isolation self-test cannot work on Android.
export ARTEX_SANDBOX="${ARTEX_SANDBOX:-off}"
export ARTEX_ALLOW_UNISOLATED="${ARTEX_ALLOW_UNISOLATED:-1}"

ARTEX_DB_BACKEND=termux
ARTEX_PG_BIN=""
ARTEX_PG_DATA=""
if [ -r "$APP_DIR/artex.env" ]; then
  # shellcheck disable=SC1091
  . "$APP_DIR/artex.env"
fi

wait_for_postgres() {
  local i
  for i in $(seq 1 "${1:-20}"); do
    pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

if [ "$ARTEX_DB_BACKEND" = "proot" ] && [ -n "$ARTEX_PG_BIN" ] && [ -n "$ARTEX_PG_DATA" ]; then
  # proot has no systemd and emulates chown, so start PostgreSQL directly as
  # the postgres user instead of through service/pg_ctlcluster.
  if ! su -s /bin/sh postgres -c "$ARTEX_PG_BIN/pg_ctl -D $ARTEX_PG_DATA status" >/dev/null 2>&1; then
    echo "[artex] starting PostgreSQL inside Ubuntu ..."
    su -s /bin/sh postgres -c "exec $ARTEX_PG_BIN/pg_ctl -D $ARTEX_PG_DATA -l /tmp/artex-pg.log -w start" >/dev/null 2>&1 || true
  fi
fi
if ! pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null; then
  if ! wait_for_postgres 20; then
    if [ "$ARTEX_DB_BACKEND" = "termux" ]; then
      echo "[artex] Termux PostgreSQL is not answering on 127.0.0.1:5432." >&2
      echo "[artex] Reopen Termux (it starts the database), then run artex again." >&2
    else
      echo "[artex] PostgreSQL is not answering on 127.0.0.1:5432; see /tmp/artex-pg.log" >&2
    fi
    exit 1
  fi
fi

if [ ! -x "$APP_DIR/artex" ]; then
  echo "[artex] $APP_DIR/artex not found; rerun termux/install.sh" >&2
  exit 1
fi

# -exec-uid=-1 keeps the server's own identity: the privilege-drop shim uses
# setuid, which proot distorts, and the isolation it provides is degraded on
# Android anyway (ARTEX_ALLOW_UNISOLATED=1).
exec "$APP_DIR/start.sh" -exec-uid=-1 "$@"
