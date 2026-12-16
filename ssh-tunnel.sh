#!/usr/bin/env bash
#
# ssh-tunnel.sh - TCP tunnel through a sandbox, using only bash and OpenSSH.
#
#   this machine:LISTEN_PORT  --->  sandbox (SSH)  --->  TARGET_HOST:TARGET_PORT
#
# Run it on your own machine. Nothing is installed on the sandbox.

set -euo pipefail

STATE_DIR="${TUNNEL_HOME:-$HOME/.ssh-tunnel}"
BIND="${BIND:-127.0.0.1}"
SSH_PORT="${SSH_PORT:-22}"

usage() {
  cat <<'EOF'
Usage:
  ssh-tunnel.sh start <listen_port> <target_host> <target_port> <user@sandssh-tunnel.shbox>
  ssh-tunnel.sh stop <listen_port> | all
  ssh-tunnel.sh status
  ssh-tunnel.sh test <target_host> <target_port> <user@sandbox>

Examples:
  ssh-tunnel.sh test  db.internal 5432 me@sandbox
  ssh-tunnel.sh start 15432 db.internal 5432 me@sandbox
  ssh-tunnel.sh stop  15432

Environment:
  SSH_PORT      SSH port of the sandbox (default 22)
  BIND          address to listen on (default 127.0.0.1, this machine only)
                0.0.0.0 lets ANY machine that can reach this one use the tunnel
  TUNNEL_HOME   where state files go (default ~/.ssh-tunnel)
EOF
}

die() { echo "ERROR: $*" >&2; exit 1; }
bad_usage() { usage >&2; exit 1; }

check_port() {
  [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )) || die "invalid port: $1"
}
check_host() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "invalid host: $1"
}
check_sandbox() {
  [[ "$1" =~ ^[A-Za-z0-9_][A-Za-z0-9@._-]*$ ]] || die "invalid sandbox: $1 (use user@host)"
}

# Each tunnel is an ssh process controlled through its own socket file.
is_running() {
  [[ -S "$STATE_DIR/$1.sock" ]] &&
    ssh -S "$STATE_DIR/$1.sock" -O check tunnel >/dev/null 2>&1
}

cmd_test() {
  [[ $# -eq 3 ]] || bad_usage
  check_host "$1"; check_port "$2"; check_sandbox "$3"
  local rc=0
  ssh -p "$SSH_PORT" -o ConnectTimeout=10 "$3" \
    "timeout 10 bash -c 'exec 3<>/dev/tcp/$1/$2' 2>/dev/null || exit 1" || rc=$?
  case "$rc" in
    0)   echo "OK: $3 can reach $1:$2" ;;
    255) die "could not log in to $3" ;;
    *)   die "$3 cannot reach $1:$2" ;;
  esac
}

cmd_start() {
  [[ $# -eq 4 ]] || bad_usage
  local port=$1 host=$2 tport=$3 sandbox=$4
  check_port "$port"; check_host "$host"; check_port "$tport"; check_sandbox "$sandbox"

  mkdir -p "$STATE_DIR"
  chmod 700 "$STATE_DIR"
  is_running "$port" && die "a tunnel is already running on port $port (stop it first)"
  rm -f "$STATE_DIR/$port.sock"

  [[ "$BIND" == 127.0.0.1 ]] ||
    echo "WARNING: listening on $BIND, so other machines can use this tunnel without a login." >&2

  # -f goes to the background only after login and port setup have succeeded.
  ssh -f -N -M -S "$STATE_DIR/$port.sock" -p "$SSH_PORT" \
    -o ControlPersist=no \
    -o ExitOnForwardFailure=yes \
    -o ConnectTimeout=10 \
    -o ServerAliveInterval=30 \
    -o ServerAliveCountMax=3 \
    -L "$BIND:$port:$host:$tport" "$sandbox" </dev/null >/dev/null ||
    die "tunnel did not start (see the ssh message above)"

  echo "$host:$tport via $sandbox (listening on $BIND)" >"$STATE_DIR/$port.info"
  echo "STARTED: $BIND:$port -> $host:$tport via $sandbox"
}

stop_one() {
  if is_running "$1"; then
    ssh -S "$STATE_DIR/$1.sock" -O exit tunnel 2>/dev/null
    echo "STOPPED: port $1"
  else
    echo "No running tunnel on port $1"
  fi
  rm -f "$STATE_DIR/$1.sock" "$STATE_DIR/$1.info"
}

cmd_stop() {
  [[ $# -eq 1 ]] || bad_usage
  if [[ "$1" != all ]]; then
    check_port "$1"
    stop_one "$1"
    return
  fi
  local f found=0
  for f in "$STATE_DIR"/*.info; do
    [[ -e "$f" ]] || continue
    found=1
    stop_one "$(basename "$f" .info)"
  done
  (( found )) || echo "No tunnels."
}

cmd_status() {
  local f port state found=0
  for f in "$STATE_DIR"/*.info; do
    [[ -e "$f" ]] || continue
    found=1
    port=$(basename "$f" .info)
    if is_running "$port"; then state=RUNNING; else state=DEAD; fi
    printf '%-8s port %-6s -> %s\n' "$state" "$port" "$(cat "$f")"
  done
  (( found )) || echo "No tunnels."
}

command -v ssh >/dev/null 2>&1 || die "the ssh client was not found"

action="${1:-help}"
shift || true
case "$action" in
  start)  cmd_start "$@" ;;
  stop)   cmd_stop "$@" ;;
  status) cmd_status ;;
  test)   cmd_test "$@" ;;
  help|-h|--help) usage ;;
  *) bad_usage ;;
esac
