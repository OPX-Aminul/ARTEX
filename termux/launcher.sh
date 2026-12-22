#!/data/data/com.termux/files/usr/bin/sh
# ARTEX launcher for Termux. termux/install.sh installs this file as:
#   $PREFIX/bin/artex          start ARTEX (starts the database, enters Ubuntu, runs start-artex.sh)
#   $PREFIX/bin/artex-db-start start only Termux PostgreSQL (called when Termux opens)
#   $PREFIX/bin/artex-shell    enter Ubuntu on Termux login, then reopen a Termux shell on exit
#
# Extra arguments are passed to the ARTEX binary (for example: artex -addr 127.0.0.1:8790).
CONF="/data/data/com.termux/files/usr/etc/artex-termux.conf"
# shellcheck disable=SC1090
[ -r "$CONF" ] && . "$CONF"
: "${ARTEX_DISTRO:=ubuntu}"
: "${ARTEX_HOME:=/opt/artex}"
: "${ARTEX_DB_BACKEND:=termux}"

PREFIX="/data/data/com.termux/files/usr"
PG_DIR="$PREFIX/var/lib/postgresql"
PG_LOG="$PREFIX/tmp/artex-postgres.log"
UBUNTU_ARTEX="$ARTEX_HOME/start-artex.sh"

postgres_up() { pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null; }

# proot-distro puts Termux's $PREFIX/bin in the guest PATH (last), so inside
# Ubuntu this file can be picked as 'artex'. Run ARTEX directly there: calling
# proot-distro inside a proot session is refused.
INSIDE_UBUNTU=0
[ -x "$UBUNTU_ARTEX" ] && INSIDE_UBUNTU=1

# Called by $PREFIX/etc/profile.d/artex.sh when Termux opens: start the
# database quietly in the background and return.
case "${0##*/}" in
  artex-db-start)
    if [ "$INSIDE_UBUNTU" = 0 ] && [ "$ARTEX_DB_BACKEND" = "termux" ] && ! postgres_up; then
      pg_ctl -D "$PG_DIR" -l "$PG_LOG" -w start >/dev/null 2>&1 || true
    fi
    exit 0
    ;;
  artex-shell)
    # Started with exec from $PREFIX/etc/profile.d/artex.sh on Termux login.
    # Enter Ubuntu as a child process; when Ubuntu exits, open a fresh Termux
    # shell so that 'exit' in Ubuntu returns to Termux rather than closing it.
    if command -v termux-wake-lock >/dev/null 2>&1; then
      termux-wake-lock >/dev/null 2>&1 || true
    fi
    printf '[artex] entering Ubuntu - run "artex" to start ARTEX\n'
    ARTEX_IN_TERMUX_START=1 proot-distro login "$ARTEX_DISTRO" || true
    export ARTEX_IN_TERMUX_START=1
    printf '[artex] Ubuntu closed - Termux shell\n'
    if [ -x "$PREFIX/bin/bash" ]; then
      exec "$PREFIX/bin/bash" -l
    fi
    exec "$PREFIX/bin/sh"
    ;;
esac

if [ "$INSIDE_UBUNTU" = 1 ]; then
  exec "$UBUNTU_ARTEX" "$@"
fi

if [ "$ARTEX_DB_BACKEND" = "termux" ] && ! postgres_up; then
  echo "[artex] starting Termux PostgreSQL ..."
  pg_ctl -D "$PG_DIR" -l "$PG_LOG" -w start >/dev/null 2>&1 || {
    echo "[artex] PostgreSQL did not start; see $PG_LOG" >&2
    exit 1
  }
fi

# Keep Android from freezing the process when the screen turns off.
if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock >/dev/null 2>&1 || true
fi

# No exec: after ARTEX stops, the user returns to the Termux shell.
proot-distro login "$ARTEX_DISTRO" -- "$ARTEX_HOME/start-artex.sh" "$@"
