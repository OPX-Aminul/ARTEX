#!/data/data/com.termux/files/usr/bin/sh
# ARTEX launcher for Termux. termux/install.sh installs this file as:
#   $PREFIX/bin/artex          start ARTEX (starts Termux PostgreSQL, runs ARTEX inside Ubuntu)
#   $PREFIX/bin/artex-db-start start only Termux PostgreSQL (called when Termux opens)
#
# You stay in the Termux shell: the launcher enters the Ubuntu proot only for the
# ARTEX process. Ctrl-C stops ARTEX and returns to the Termux prompt.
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

# Called in the background by $PREFIX/etc/profile.d/artex.sh when Termux opens:
# start the database quietly and return.
case "${0##*/}" in
  artex-db-start)
    if [ "$INSIDE_UBUNTU" = 0 ] && [ "$ARTEX_DB_BACKEND" = "termux" ] && ! postgres_up; then
      pg_ctl -D "$PG_DIR" -l "$PG_LOG" -w start >/dev/null 2>&1 || true
    fi
    exit 0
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

if ! command -v proot-distro >/dev/null 2>&1; then
  echo "[artex] proot-distro is missing; run: pkg install -y proot-distro" >&2
  exit 1
fi

echo "[artex] starting ARTEX ... open http://localhost:8787 in your browser (Ctrl-C stops it)"
# No exec: after ARTEX stops, the user returns to the Termux shell.
status=0
proot-distro login "$ARTEX_DISTRO" -- "$ARTEX_HOME/start-artex.sh" "$@" || status=$?
if command -v termux-wake-unlock >/dev/null 2>&1; then
  termux-wake-unlock >/dev/null 2>&1 || true
fi
exit "$status"
