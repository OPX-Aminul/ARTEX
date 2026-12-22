#!/usr/bin/env bash
# ARTEX setup inside a proot-distro Ubuntu rootfs (Android / Termux).
# termux/install.sh runs this as fake root through:
#   proot-distro login ubuntu --bind <checkout>:/mnt -- env ... bash /mnt/termux/setup-ubuntu.sh
#
# Environment:
#   ARTEX_HOME          install directory inside Ubuntu (default /opt/artex)
#   ARTEX_SRC           source checkout inside Ubuntu (default /mnt)
#   ARTEX_REPO          GitHub repo for the prebuilt release (default BaaRai/ARTEX)
#   ARTEX_FROM_SOURCE=1 build the checkout instead of the prebuilt release
#   ARTEX_EXTRA_TOOLS=0 skip the optional extra CLI tools
#   ARTEX_DB_BACKEND    termux (PostgreSQL runs in Termux) or proot (default)
#   ARTEX_DB_USER       PostgreSQL user (default artex)
#   ARTEX_DB_NAME       PostgreSQL database (default artex)
#   ARTEX_DB_PASSWORD   PostgreSQL password (default: reuse, or generate)
set -euo pipefail

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok() { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARTEX_HOME="${ARTEX_HOME:-/opt/artex}"
ARTEX_SRC="${ARTEX_SRC:-/mnt}"
ARTEX_REPO="${ARTEX_REPO:-BaaRai/ARTEX}"
ARTEX_FROM_SOURCE="${ARTEX_FROM_SOURCE:-0}"
ARTEX_EXTRA_TOOLS="${ARTEX_EXTRA_TOOLS:-1}"
ARTEX_DB_BACKEND="${ARTEX_DB_BACKEND:-proot}"
ARTEX_DB_USER="${ARTEX_DB_USER:-artex}"
ARTEX_DB_NAME="${ARTEX_DB_NAME:-artex}"
ARTEX_DB_PASSWORD="${ARTEX_DB_PASSWORD:-}"
ARTEX_BUILD_DIR="${ARTEX_BUILD_DIR:-/root/artex-src}"
VERSION_FILE="$ARTEX_HOME/.artex-release"

[ "$(id -u)" = "0" ] || die "run this script as root inside the proot-distro Ubuntu (normally started by termux/install.sh)"
[ "$ARTEX_DB_BACKEND" = "termux" ] || [ "$ARTEX_DB_BACKEND" = "proot" ] || die "ARTEX_DB_BACKEND must be termux or proot"
[ -f "$SCRIPT_DIR/start-artex.sh" ] || die "start-artex.sh is missing next to this script"

case "$ARTEX_DB_USER" in '' | *[!a-z0-9_]*) die "ARTEX_DB_USER must match [a-z0-9_]+ (got '$ARTEX_DB_USER')" ;; esac
case "$ARTEX_DB_NAME" in '' | *[!a-z0-9_]*) die "ARTEX_DB_NAME must match [a-z0-9_]+ (got '$ARTEX_DB_NAME')" ;; esac

case "$(uname -m)" in
  aarch64 | arm64) GOARCH=arm64 ;;
  x86_64 | amd64) GOARCH=amd64 ;;
  *) die "unsupported CPU architecture: $(uname -m)" ;;
esac

# ── Ubuntu packages ──────────────────────────────────────────────────────────
export DEBIAN_FRONTEND=noninteractive
pkgs=(
  bash bind9-dnsutils ca-certificates curl git iputils-ping jq netcat-openbsd
  nmap openssh-client openssl perl postgresql-client procps python3 python3-pip
  tmux unzip whois xz-utils
)
if [ "$ARTEX_DB_BACKEND" = "proot" ]; then
  pkgs+=(postgresql)
  # Let PostgreSQL start without a systemd service and skip the package's
  # cluster bootstrap (pg_createcluster fails on proot's emulated ownership).
  mkdir -p /etc/postgresql-common
  printf 'create_main_cluster = false\n' >/etc/postgresql-common/createcluster.conf
fi
pkg_installed() { dpkg -s "$1" 2>/dev/null | grep -q '^Status: install ok installed'; }
missing=()
for p in "${pkgs[@]}"; do
  pkg_installed "$p" || missing+=("$p")
done
if [ "${#missing[@]}" -gt 0 ]; then
  info "installing missing Ubuntu packages: ${missing[*]} ..."
  apt-get update -y
  apt-get install -y --no-install-recommends "${missing[@]}"
else
  ok "Ubuntu packages already installed"
fi
if [ "$ARTEX_EXTRA_TOOLS" = "1" ] && ! pkg_installed ffuf; then
  apt-get install -y --no-install-recommends ffuf >/dev/null 2>&1 || warn "optional package 'ffuf' is not available in this Ubuntu release"
fi

# ── PostgreSQL ───────────────────────────────────────────────────────────────
mkdir -p "$ARTEX_HOME/data" "$ARTEX_HOME/keys"
chmod 700 "$ARTEX_HOME" "$ARTEX_HOME/keys"

if [ -z "$ARTEX_DB_PASSWORD" ] && [ -f "$ARTEX_HOME/.dbpass" ]; then
  ARTEX_DB_PASSWORD="$(cat "$ARTEX_HOME/.dbpass")"
fi
if [ -z "$ARTEX_DB_PASSWORD" ]; then
  ARTEX_DB_PASSWORD="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
fi
( umask 077; printf '%s' "$ARTEX_DB_PASSWORD" >"$ARTEX_HOME/.dbpass" )

wait_for_postgres() {
  local i
  for i in $(seq 1 "${1:-20}"); do
    pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null && return 0
    sleep 1
  done
  return 1
}

if [ "$ARTEX_DB_BACKEND" = "termux" ]; then
  wait_for_postgres 15 || die "Termux PostgreSQL is not reachable at 127.0.0.1:5432 from Ubuntu"
  cat >"$ARTEX_HOME/artex.env" <<ENV
ARTEX_DB_BACKEND=termux
ENV
  ok "using Termux PostgreSQL on 127.0.0.1:5432"
else
  pg_bin="$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -n1)"
  [ -x "$pg_bin/pg_ctl" ] || die "PostgreSQL binaries not found under /usr/lib/postgresql"
  pg_data="/var/lib/postgresql/artex"

  if [ ! -f "$pg_data/PG_VERSION" ]; then
    info "initialising the PostgreSQL cluster as the postgres user ..."
    mkdir -p "$pg_data"
    chown postgres:postgres "$pg_data" 2>/dev/null || true
    chmod 700 "$pg_data"
    if ! su -s /bin/sh postgres -c "exec $pg_bin/initdb -D $pg_data -A trust --encoding=UTF8" >/tmp/artex-initdb.log 2>&1; then
      tail -n 20 /tmp/artex-initdb.log >&2 || true
      die "PostgreSQL initdb failed; run again with ARTEX_DB_BACKEND=termux to use Termux PostgreSQL instead"
    fi
    {
      grep -q '^dynamic_shared_memory_type' "$pg_data/postgresql.conf" || echo "dynamic_shared_memory_type = mmap"
      grep -q '^listen_addresses' "$pg_data/postgresql.conf" || echo "listen_addresses = '127.0.0.1'"
    } >>"$pg_data/postgresql.conf"
  fi

  if ! su -s /bin/sh postgres -c "$pg_bin/pg_ctl -D $pg_data status" >/dev/null 2>&1; then
    # pg_isready alone is not enough here: Termux PostgreSQL (or a stale
    # server) can already own 127.0.0.1:5432 and answer for it.
    if pg_isready -q -h 127.0.0.1 -p 5432 2>/dev/null; then
      die "another PostgreSQL already listens on 127.0.0.1:5432 (Termux PostgreSQL is running). In Termux run 'pg_ctl -D \$PREFIX/var/lib/postgresql stop' and rerun, or use the default ARTEX_DB_BACKEND=termux"
    fi
    info "starting PostgreSQL ..."
    su -s /bin/sh postgres -c "exec $pg_bin/pg_ctl -D $pg_data -l /tmp/artex-pg.log -w start" >/dev/null 2>&1 || true
  fi
  if ! wait_for_postgres 20; then
    [ -f /tmp/artex-pg.log ] && tail -n 20 /tmp/artex-pg.log >&2
    die "PostgreSQL did not start; run again with ARTEX_DB_BACKEND=termux to use Termux PostgreSQL instead"
  fi

  pw_sql="${ARTEX_DB_PASSWORD//\'/\'\'}"
  printf '%s\n' \
    "DO \$\$" \
    "BEGIN" \
    "  IF EXISTS (SELECT FROM pg_roles WHERE rolname = '${ARTEX_DB_USER}') THEN" \
    "    ALTER ROLE ${ARTEX_DB_USER} WITH LOGIN PASSWORD '${pw_sql}';" \
    "  ELSE" \
    "    CREATE ROLE ${ARTEX_DB_USER} WITH LOGIN PASSWORD '${pw_sql}';" \
    "  END IF;" \
    "END" \
    "\$\$;" |
    su -s /bin/sh postgres -c 'psql -h 127.0.0.1 -p 5432 -q -v ON_ERROR_STOP=1' || die "could not create the PostgreSQL role"
  if ! su -s /bin/sh postgres -c "psql -h 127.0.0.1 -p 5432 -tAc \"SELECT 1 FROM pg_database WHERE datname = '${ARTEX_DB_NAME}'\"" | grep -q 1; then
    su -s /bin/sh postgres -c "createdb -h 127.0.0.1 -p 5432 -O '${ARTEX_DB_USER}' '${ARTEX_DB_NAME}'" || die "could not create the PostgreSQL database"
  fi
  cat >"$ARTEX_HOME/artex.env" <<ENV
ARTEX_DB_BACKEND=proot
ARTEX_PG_BIN='$pg_bin'
ARTEX_PG_DATA='$pg_data'
ENV
  ok "Ubuntu PostgreSQL ready: database '${ARTEX_DB_NAME}', user '${ARTEX_DB_USER}'"
fi

# ── ARTEX binary ─────────────────────────────────────────────────────────────
install_prebuilt() {
  local api tag ver url tmp pkgdir current
  api="$(curl -fsSL "https://api.github.com/repos/${ARTEX_REPO}/releases/latest" 2>/dev/null)" || return 1
  tag="$(printf '%s' "$api" | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/')"
  [ -n "$tag" ] || return 1
  current="$(cat "$VERSION_FILE" 2>/dev/null || true)"
  if [ "$current" = "$tag" ] && [ -x "$ARTEX_HOME/artex" ] && [ -f "$ARTEX_HOME/start.sh" ]; then
    ok "ARTEX ${tag} is already installed (no update needed)"
    return 0
  fi
  ver="${tag#v}"
  url="https://github.com/${ARTEX_REPO}/releases/download/${tag}/artex-${ver}-linux-${GOARCH}.zip"
  tmp="$(mktemp -d)"
  info "downloading prebuilt ARTEX ${tag} (linux/${GOARCH}) ..."
  if ! curl -fsSL --retry 3 -o "$tmp/artex.zip" "$url"; then
    rm -rf "$tmp"
    return 1
  fi
  if ! unzip -q -o "$tmp/artex.zip" -d "$tmp/x"; then
    rm -rf "$tmp"
    return 1
  fi
  pkgdir="$(find "$tmp/x" -mindepth 1 -maxdepth 1 -type d | head -n1)"
  if [ -z "$pkgdir" ]; then
    rm -rf "$tmp"
    return 1
  fi
  mkdir -p "$ARTEX_HOME"
  # Never overwrite user data, keys, config, or database settings.
  rm -rf "$pkgdir/data" "$pkgdir/keys" "$pkgdir/config.json" "$pkgdir/artex.env" \
    "$pkgdir/.dbpass" "$pkgdir/.artex-release" "$pkgdir/start-artex.sh"
  cp -a "$pkgdir/." "$ARTEX_HOME/"
  rm -rf "$tmp"
  chmod 755 "$ARTEX_HOME/artex" "$ARTEX_HOME/start.sh" 2>/dev/null || true
  printf '%s\n' "$tag" >"$VERSION_FILE"
  if [ -n "$current" ] && [ "$current" != "$tag" ]; then
    ok "ARTEX updated: ${current} -> ${tag}"
  else
    ok "prebuilt ARTEX ${tag} installed in ${ARTEX_HOME}"
  fi
}

ensure_go() {
  local ver
  ver="$(curl -fsSL 'https://go.dev/VERSION?m=text' | head -n1)"
  [ -n "$ver" ] || die "could not resolve the latest Go version"
  info "installing ${ver} (linux/${GOARCH}) ..."
  curl -fsSL -o /tmp/go.tar.gz "https://go.dev/dl/${ver}.linux-${GOARCH}.tar.gz"
  rm -rf /usr/local/go
  tar -C /usr/local -xzf /tmp/go.tar.gz
  rm -f /tmp/go.tar.gz
  export PATH="/usr/local/go/bin:$PATH"
}

ensure_node() {
  local base="https://nodejs.org/dist/latest-v22.x" file
  if [ -x /usr/local/node/bin/node ]; then
    export PATH="/usr/local/node/bin:$PATH"
    return 0
  fi
  file="$(curl -fsSL "$base/SHASUMS256.txt" | grep -o "node-v22[^ ]*-linux-${GOARCH}\.tar\.xz" | head -n1)"
  [ -n "$file" ] || die "could not find a Node.js 22 archive for linux/${GOARCH}"
  info "installing Node.js LTS (${file}) ..."
  curl -fsSL -o /tmp/node.tar.xz "$base/$file"
  rm -rf /usr/local/node
  mkdir -p /usr/local/node
  tar -C /usr/local/node --strip-components=1 -xJf /tmp/node.tar.xz
  rm -f /tmp/node.tar.xz
  export PATH="/usr/local/node/bin:$PATH"
}

build_from_source() {
  [ -f "$ARTEX_SRC/go.mod" ] || die "source checkout not found at $ARTEX_SRC; bind the ARTEX checkout into the distro or do not set ARTEX_FROM_SOURCE"
  info "copying the checkout to ${ARTEX_BUILD_DIR} ..."
  rm -rf "$ARTEX_BUILD_DIR"
  mkdir -p "$ARTEX_BUILD_DIR"
  cp -a "$ARTEX_SRC/." "$ARTEX_BUILD_DIR/"
  ensure_go
  ensure_node
  cd "$ARTEX_BUILD_DIR"
  export CGO_ENABLED=0
  info "building frontend static assets (slow on a phone: 5-20 minutes) ..."
  ( cd web && npm ci --ignore-scripts && npm run build:static )
  rm -rf server/webui/dist
  mkdir -p server/webui/dist
  cp -a web/out/. server/webui/dist/
  info "compiling ARTEX (linux/${GOARCH}) ..."
  local ldflags="-s -w"
  if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    ldflags="${ldflags} -X main.version=$(git describe --tags --always --dirty 2>/dev/null || echo dev)"
    ldflags="${ldflags} -X main.revision=$(git rev-parse HEAD 2>/dev/null || true)"
  fi
  mkdir -p "$ARTEX_HOME"
  go build -tags embedui -trimpath -ldflags "$ldflags" -o "$ARTEX_HOME/artex" ./cmd/artex
  cp -a skills "$ARTEX_HOME/" 2>/dev/null || true
  cp -a wordlists "$ARTEX_HOME/" 2>/dev/null || true
  rm -rf "$ARTEX_HOME/wordlists/seclists" "$ARTEX_HOME/wordlists/upstream" "$ARTEX_HOME/wordlists/.cache"
  cp -a start.sh config.example.json "$ARTEX_HOME/" 2>/dev/null || true
  chmod 755 "$ARTEX_HOME/artex" "$ARTEX_HOME/start.sh"
  rm -f "$VERSION_FILE"
  cd /
  ok "ARTEX built from source (${ARTEX_BUILD_DIR})"
}

installed=0
if [ "$ARTEX_FROM_SOURCE" = "1" ]; then
  build_from_source
  installed=1
elif install_prebuilt; then
  installed=1
elif [ -x "$ARTEX_HOME/artex" ]; then
  warn "could not check or download the latest release; keeping the installed ARTEX"
  installed=1
fi
if [ "$installed" = "0" ]; then
  warn "prebuilt download failed; building from source instead"
  build_from_source
fi

# ── config, start script and launcher files ──────────────────────────────────
install -m 755 "$SCRIPT_DIR/start-artex.sh" "$ARTEX_HOME/start-artex.sh"
# The 'artex' command inside Ubuntu (the Termux launcher also calls start-artex.sh).
mkdir -p /usr/local/bin
printf '#!/bin/sh\n# Start ARTEX (installed by termux/install.sh).\nexec "%s/start-artex.sh" "$@"\n' "$ARTEX_HOME" >/usr/local/bin/artex
chmod 755 /usr/local/bin/artex

json_str() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\r'/\\r}"
  printf '"%s"' "$s"
}

cat >"$ARTEX_HOME/config.json" <<JSON
{
  "database": {
    "host": "127.0.0.1",
    "port": 5432,
    "user": $(json_str "$ARTEX_DB_USER"),
    "password": $(json_str "$ARTEX_DB_PASSWORD"),
    "dbname": $(json_str "$ARTEX_DB_NAME"),
    "sslmode": "disable"
  }
}
JSON
chmod 600 "$ARTEX_HOME/config.json"

ok "ARTEX installed in ${ARTEX_HOME} (PostgreSQL backend: ${ARTEX_DB_BACKEND})"
info "Termux starts PostgreSQL in the background when it opens; you stay in Termux"
info "in Termux run:  artex   (starts ARTEX inside Ubuntu automatically)"
info "then open http://localhost:8787 in your phone browser"
warn "Termux has no Docker: ARTEX runs with ARTEX_SANDBOX=off and degraded agent isolation (ARTEX_ALLOW_UNISOLATED=1). Use it only on targets you are allowed to test."
