#!/bin/sh
# Starts sshd, runs companion hooks, then chains the original container
# command. Auxiliary startup is deliberately best-effort so an SSH problem does
# not make the dev container inaccessible.
set -u

SSHD_CONFIG="/etc/ssh/sshd_config.local-ssh"
PIDFILE="/run/sshd-local-ssh.pid"
TARGET_CONFIG="/etc/local-ssh/config"
HOOKS_DIR="/usr/local/share/local-ssh/hooks.d"
SSHD_BIN="/usr/sbin/sshd"

log() {
  printf 'local-ssh: %s\n' "$*" >&2
}

have_sudo=0
if [ "$(id -u)" != "0" ] && command -v sudo >/dev/null 2>&1; then
  sudo -n true >/dev/null 2>&1 && have_sudo=1
fi

as_root() {
  if [ "$(id -u)" = "0" ]; then
    "$@"
  elif [ "$have_sudo" = "1" ]; then
    sudo -n "$@"
  else
    return 127
  fi
}

sshd_running() {
  [ -r "$PIDFILE" ] || return 1
  pid="$(cat "$PIDFILE" 2>/dev/null || true)"
  case "$pid" in
    "" | *[!0-9]*) return 1 ;;
  esac
  as_root kill -0 "$pid" >/dev/null 2>&1 || return 1
  if [ -r "/proc/${pid}/comm" ] &&
    [ "$(cat "/proc/${pid}/comm" 2>/dev/null)" != "sshd" ]; then
    return 1
  fi
  if [ -r "/proc/${pid}/cmdline" ]; then
    cmdline="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null)"
    case "$cmdline" in
      *"$SSHD_CONFIG"*) ;;
      *) return 1 ;;
    esac
  fi
  return 0
}

start_sshd() {
  if [ ! -f "$SSHD_CONFIG" ]; then
    log "${SSHD_CONFIG} is missing; rebuild the Feature"
    return 1
  fi
  if sshd_running; then
    log "sshd is already running"
    return 0
  fi
  if [ "$(id -u)" != "0" ] && [ "$have_sudo" != "1" ]; then
    log "sshd must start as root; run the container as root or grant $(id -un) passwordless sudo"
    return 1
  fi
  if ! as_root mkdir -p /run/sshd; then
    log "could not create /run/sshd; sshd not started"
    return 1
  fi
  if ! as_root "$SSHD_BIN" -t -f "$SSHD_CONFIG"; then
    log "sshd rejected ${SSHD_CONFIG}; sshd not started"
    return 1
  fi
  if ! as_root "$SSHD_BIN" -f "$SSHD_CONFIG"; then
    log "failed to start sshd"
    return 1
  fi
  # OpenSSH's parent can exit just before the daemon writes its pidfile.
  # Allow a short bounded grace period instead of reporting a false failure
  # and running companion hooks with "down" while sshd is actually listening.
  wait_count=0
  while [ "$wait_count" -lt 50 ]; do
    if sshd_running; then
      log "started sshd on port ${LOCAL_SSH_PORT}"
      return 0
    fi
    sleep 0.1
    wait_count=$((wait_count + 1))
  done

  log "sshd exited during startup or did not write ${PIDFILE}"
  return 1
}

run_hooks() {
  hook_status="$1"
  [ -d "$HOOKS_DIR" ] || return 0
  for hook in "$HOOKS_DIR"/*.sh; do
    [ -f "$hook" ] || continue
    if [ ! -x "$hook" ]; then
      log "skipping non-executable hook ${hook}"
      continue
    fi
    if ! "$hook" "$hook_status"; then
      log "hook ${hook} failed"
    fi
  done
}

LOCAL_SSH_USERNAME=""
LOCAL_SSH_PORT="2222"
if [ -r "$TARGET_CONFIG" ]; then
  # The root-owned file is generated from validated Feature options.
  # shellcheck disable=SC1090
  . "$TARGET_CONFIG"
fi

if start_sshd; then
  run_hooks up
else
  run_hooks down
fi

if [ "$#" -gt 0 ]; then
  exec "$@"
fi
exit 0
