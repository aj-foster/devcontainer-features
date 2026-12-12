#!/usr/bin/env bash
set -euo pipefail

# Installs and configures a local OpenSSH server for the dev container user.
# Companion Features can install executable hooks in HOOKS_DIR; the entrypoint
# runs them after sshd starts or when startup fails.
USERNAME_OPTION="${USERNAME:-}"
USERNAME="${USERNAME_OPTION:-${_REMOTE_USER:-${_CONTAINER_USER:-vscode}}}"
CREATE_USER="${CREATEUSER:-true}"
PASSWORD="${PASSWORD:-}"
PORT="${PORT:-2222}"
AUTHORIZED_KEYS="${AUTHORIZEDKEYS:-}"
FEATURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNTIME_DIR="/usr/local/share/local-ssh"
HOOKS_DIR="${RUNTIME_DIR}/hooks.d"
CONFIG_DIR="/etc/local-ssh"
AUTHORIZED_KEYS_FILE="${CONFIG_DIR}/authorized_keys"
SSHD_CONFIG="/etc/ssh/sshd_config.local-ssh"

log() {
  printf 'local-ssh: %s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[ "$(id -u)" -eq 0 ] || die "install.sh must run as root."

if ! [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || [ "$USERNAME" = "root" ]; then
  die "invalid username '${USERNAME}': use a lowercase Linux account name other than root."
fi

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  die "invalid port '${PORT}': expected an integer from 1 to 65535."
fi

case "$CREATE_USER" in
  true | false) ;;
  *) die "invalid createUser '${CREATE_USER}': expected true or false." ;;
esac

command -v apt-get >/dev/null 2>&1 ||
  die "this Feature supports Debian/Ubuntu images with apt-get only."

export DEBIAN_FRONTEND=noninteractive
log "installing openssh-server"
apt-get update -y
apt-get install -y --no-install-recommends openssh-server

# Generate only the host keys used by the dedicated sshd configuration. sshd
# requires them to start; a routing proxy may not verify them.
for keytype in ed25519 rsa; do
  keyfile="/etc/ssh/ssh_host_${keytype}_key"
  if [ ! -f "$keyfile" ]; then
    ssh-keygen -q -t "$keytype" -N "" -f "$keyfile"
  fi
done

if id -u "$USERNAME" >/dev/null 2>&1; then
  log "reusing existing account ${USERNAME}"
elif [ "$CREATE_USER" = "true" ]; then
  shell_bin=/bin/bash
  [ -x "$shell_bin" ] || shell_bin=/bin/sh
  useradd --create-home --shell "$shell_bin" "$USERNAME"
else
  die "account '${USERNAME}' does not exist and createUser is false; provision it before building or enable account creation."
fi

password_auth=no
if [ -n "$PASSWORD" ]; then
  printf '%s:%s\n' "$USERNAME" "$PASSWORD" | chpasswd
  password_auth=yes
fi

install -d -m 0755 "$CONFIG_DIR"
# Keep Feature-managed keys separate from an existing account's own key file.
# sshd opens AuthorizedKeysFile after dropping to the login account's uid, so
# the file must be readable by that account; 0600 root-owned fails with
# "Permission denied" and breaks key authentication. Root ownership still
# prevents the account from changing keys supplied by the image builder, and
# public keys are not secret, so 0644 is appropriate.
if [ -n "$AUTHORIZED_KEYS" ]; then
  printf '%s\n' "$AUTHORIZED_KEYS" >"$AUTHORIZED_KEYS_FILE"
else
  : >"$AUTHORIZED_KEYS_FILE"
fi
chown root:root "$AUTHORIZED_KEYS_FILE"
chmod 0644 "$AUTHORIZED_KEYS_FILE"

if [ "$password_auth" = "no" ] && [ -z "$AUTHORIZED_KEYS" ]; then
  log "warning: no password or authorizedKeys configured; only pre-existing user keys can authenticate"
fi

# Use a dedicated config so the base image's sshd_config is untouched.
sftp_server=""
for candidate in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server; do
  if [ -x "$candidate" ]; then
    sftp_server="$candidate"
    break
  fi
done

mkdir -p /run/sshd
chmod 0755 /run/sshd
{
  cat <<EOF
Port ${PORT}
ListenAddress 0.0.0.0
PidFile /run/sshd-local-ssh.pid
HostKey /etc/ssh/ssh_host_ed25519_key
HostKey /etc/ssh/ssh_host_rsa_key
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication ${password_auth}
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
UsePAM yes
AllowUsers ${USERNAME}
AuthorizedKeysFile .ssh/authorized_keys ${AUTHORIZED_KEYS_FILE}
PermitUserEnvironment no
MaxAuthTries 20
X11Forwarding no
AllowTcpForwarding yes
EOF
  if [ -n "$sftp_server" ]; then
    printf 'Subsystem sftp %s\n' "$sftp_server"
  fi
} >"$SSHD_CONFIG"
chmod 0644 "$SSHD_CONFIG"

/usr/sbin/sshd -t -f "$SSHD_CONFIG" || die "sshd rejected ${SSHD_CONFIG}."

install -d -m 0755 "$RUNTIME_DIR"
install -d -m 0755 "$HOOKS_DIR"
install -m 0755 "${FEATURE_DIR}/entrypoint.sh" "${RUNTIME_DIR}/entrypoint.sh"

# Values are validated above and contain no single quotes or newlines.
# Companion Features read this file to reuse the resolved account and port.
cat >"${CONFIG_DIR}/config" <<EOF
LOCAL_SSH_USERNAME='${USERNAME}'
LOCAL_SSH_PORT='${PORT}'
EOF
chmod 0644 "${CONFIG_DIR}/config"

log "sshd configured on port ${PORT} for ${USERNAME}"
