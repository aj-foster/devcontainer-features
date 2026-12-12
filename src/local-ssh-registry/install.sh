#!/usr/bin/env bash
set -euo pipefail

# Adds proxy registration to an installed local-ssh Feature. The runtime hook
# is installed into local-ssh's companion hook directory, so the base Feature
# owns sshd startup and this Feature only writes or removes the registration.
REGISTER_HOSTNAME="${HOSTNAME:-}"
FEATURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_SSH_RUNTIME="/usr/local/share/local-ssh"
LOCAL_SSH_HOOKS="${LOCAL_SSH_RUNTIME}/hooks.d"
CONFIG_DIR="/etc/local-ssh-registry"
HOSTNAME_FILE="${CONFIG_DIR}/hostname"
HOOK_NAME="50-local-ssh-registry.sh"

log() {
  printf 'local-ssh-registry: %s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

is_ipv4() {
  ip_value="$1"
  case "$ip_value" in
    *[!0-9.]* | *.*.*.*.*) return 1 ;;
  esac
  ip_old_ifs="$IFS"
  IFS=.
  # The input is restricted to digits and dots, so globbing cannot expand it.
  set -- $ip_value
  IFS="$ip_old_ifs"
  [ "$#" -eq 4 ] || return 1
  for ip_octet do
    case "$ip_octet" in
      "" | *[!0-9]*) return 1 ;;
    esac
    [ "${#ip_octet}" -le 3 ] && [ "$ip_octet" -le 255 ] || return 1
  done
  return 0
}

[ "$(id -u)" -eq 0 ] || die "install.sh must run as root."

if [ -n "$REGISTER_HOSTNAME" ]; then
  normalized_hostname="$(printf '%s' "$REGISTER_HOSTNAME" | tr '[:upper:]' '[:lower:]')"
  case "$normalized_hostname" in
    "" | .* | -* | *. | *- | *..* | *[!a-z0-9._-]*)
      die "invalid hostname '${REGISTER_HOSTNAME}'."
      ;;
  esac
  if is_ipv4 "$normalized_hostname"; then
    die "hostname '${REGISTER_HOSTNAME}' is a bare IP address; use a DNS name or Docker network alias."
  fi
fi

[ -x "${LOCAL_SSH_RUNTIME}/entrypoint.sh" ] ||
  die "local-ssh is not installed. This Feature depends on ghcr.io/aj-foster/devcontainer-features/local-ssh:1; add it explicitly if your devcontainer CLI ignores dependsOn."
[ -d "$LOCAL_SSH_HOOKS" ] ||
  die "the installed local-ssh Feature does not support companion hooks; update local-ssh and rebuild."

install -d -m 0755 "$CONFIG_DIR"
printf '%s\n' "$REGISTER_HOSTNAME" >"$HOSTNAME_FILE"
chmod 0644 "$HOSTNAME_FILE"

install -m 0755 "${FEATURE_DIR}/register.sh" "${LOCAL_SSH_HOOKS}/${HOOK_NAME}"

log "registration configured for ${REGISTER_HOSTNAME:-<derived from workspace at start>}"
