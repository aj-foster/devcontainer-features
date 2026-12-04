#!/bin/sh
# Runs as the devcontainer remote user from the workspace folder. Keep startup
# non-fatal: a Rex problem should not prevent the remaining lifecycle commands.
set -u

REX_BIN="${REX_BIN:-/usr/local/bin/rex}"
HTTP_ENDPOINT="http://127.0.0.1:7297"

log() {
  printf 'rex: %s\n' "$*" >&2
}

if [ "$(id -u)" = "0" ]; then
  log "refusing to start an anonymous Rex server as root; set a non-root remoteUser"
  exit 0
fi

if ! [ -x "$REX_BIN" ]; then
  log "${REX_BIN} is missing or not executable; rebuild the Feature"
  exit 0
fi

# --extra-listen options apply only when this command creates a server. Never
# stop an existing server here: doing so would end all of its sessions.
if output="$("$REX_BIN" server start --extra-listen "$HTTP_ENDPOINT" --allow-anonymous 2>&1)"; then
  if ! server_status="$(REX_AUTOSTART=0 "$REX_BIN" server status --json 2>/dev/null)"; then
    log "started a server but could not verify its listeners with 'rex server status'"
  elif printf '%s\n' "$server_status" | grep -F "$HTTP_ENDPOINT" >/dev/null 2>&1; then
    log "personal server ready at ${HTTP_ENDPOINT}"
  else
    log "the existing server has no ${HTTP_ENDPOINT} listener; run 'rex server stop' and restart the container to apply it (this ends its sessions)"
  fi
else
  log "could not start the personal server: ${output}"
fi

if ! [ -d "$PWD" ]; then
  log "workspace ${PWD} is unavailable; skipping project agent setup"
  exit 0
fi

# --project writes skills/hooks into the workspace, not the account-level
# directories that agent-home bind-mounts from the host. REX_AUTOSTART=0 keeps a
# setup failure from creating a server without the HTTP listener above.
log "configuring detected agents for project ${PWD}"
if output="$(cd "$PWD" && REX_AUTOSTART=0 "$REX_BIN" skill setup --project 2>&1)"; then
  printf '%s\n' "$output" >&2
else
  log "project agent setup failed: ${output}"
fi

exit 0
