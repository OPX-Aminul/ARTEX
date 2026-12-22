#!/data/data/com.termux/files/usr/bin/sh
# ARTEX launcher for Termux. Installed as $PREFIX/bin/artex by termux/install.sh.
#
# Starts Termux PostgreSQL when the database runs in Termux, then enters the
# Ubuntu proot-distro and runs /opt/artex/start-artex.sh. Extra arguments are
# passed to the ARTEX binary (for example: artex -addr 127.0.0.1:8790).
CONF="/data/data/com.termux/files/usr/etc/artex-termux.conf"
# shellcheck disable=SC1090
[ -r "$CONF" ] && . "$CONF"
: "${ARTEX_DISTRO:=ubuntu}"
: "${ARTEX_HOME:=/opt/artex}"
: "${ARTEX_DB_BACKEND:=termux}"

PREFIX="/data/data/com.termux/files/usr"
PG_DIR="$PREFIX/var/lib/postgresql"
PG_LOG="$PREFIX/tmp/artex-postgres.log"

if [ "$ARTEX_DB_BACKEND" = "termux" ]; then
  if ! pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null; then
    echo "[artex] starting Termux PostgreSQL ..."
    pg_ctl -D "$PG_DIR" -l "$PG_LOG" -w start >/dev/null 2>&1 || {
      echo "[artex] PostgreSQL did not start; see $PG_LOG" >&2
      exit 1
    }
  fi
fi

# Keep Android from freezing the process when the screen turns off.
if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock >/dev/null 2>&1 || true
fi

exec proot-distro login "$ARTEX_DISTRO" -- "$ARTEX_HOME/start-artex.sh" "$@"
