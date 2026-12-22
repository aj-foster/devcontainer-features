#!/bin/sh
# Runs as the devcontainer remote user from the workspace folder. Keep startup
# non-fatal: a Rex problem should not prevent the remaining lifecycle commands.
set -u

REX_BIN="${REX_BIN:-/usr/local/bin/rex}"

log() {
  printf 'rex: %s\n' "$*" >&2
}

if [ "$(id -u)" = "0" ]; then
  log "refusing to start the personal Rex server as root; set a non-root remoteUser for local SSH"
  exit 0
fi

if ! [ -x "$REX_BIN" ]; then
  log "${REX_BIN} is missing or not executable; rebuild the Feature"
  exit 0
fi

# Use Rex's default per-user Unix socket transport. Never stop an existing
# server here: doing so would end all of its sessions.
if output="$("$REX_BIN" server start 2>&1)"; then
  log "personal server ready for SSH access on its default per-user Unix socket"
else
  log "could not start the personal server: ${output}"
fi

if ! [ -d "$PWD" ]; then
  log "workspace ${PWD} is unavailable; skipping project agent setup"
  exit 0
fi

# --project writes skills/hooks into the workspace, not the account-level
# directories that agent-home bind-mounts from the host. REX_AUTOSTART=0 keeps a
# setup failure from creating a server separately from the startup above.
log "configuring detected agents for project ${PWD}"
if output="$(cd "$PWD" && REX_AUTOSTART=0 "$REX_BIN" skill setup --project 2>&1)"; then
  printf '%s\n' "$output" >&2
else
  log "project agent setup failed: ${output}"
fi

exit 0
