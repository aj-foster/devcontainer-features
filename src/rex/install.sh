#!/bin/sh
set -eu

# The tarball install needs no package manager, systemd, or OpenRC services.
# local-ssh-registry owns sshd and proxy registration; Rex uses SSH transport,
# and postStartCommand starts the default personal server after workspace mount.
CHANNEL="${CHANNEL:-stable}"
HOSTNAME_OPTION="${HOSTNAME:-}"
USERNAME="${_REMOTE_USER:-${_CONTAINER_USER:-vscode}}"
FEATURE_DIR="$(dirname -- "$0")"
FEATURE_DIR="$(cd "$FEATURE_DIR" && pwd)"
RUNTIME_DIR="/usr/local/share/rex-devcontainer"
REGISTRY_CONFIG_DIR="/etc/local-ssh-registry"
INSTALLER_URL="https://pkgs.superlogical.com/rex/install.sh"

case "$CHANNEL" in
  stable | preview | snapshot) ;;
  *)
    echo "ERROR: unsupported Rex channel '${CHANNEL}'." >&2
    exit 1
    ;;
esac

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

if [ -n "$HOSTNAME_OPTION" ]; then
  normalized_hostname="$(printf '%s' "$HOSTNAME_OPTION" | tr '[:upper:]' '[:lower:]')"
  case "$normalized_hostname" in
    "" | localhost | [!a-z0-9]* | *[!a-z0-9._-]* | *..* | *. | *- | *_)
      echo "ERROR: invalid hostname '${HOSTNAME_OPTION}': use a lowercase DNS-style name beginning with a letter or digit and ending with a letter or digit." >&2
      exit 1
      ;;
  esac
  if [ "${#normalized_hostname}" -gt 253 ]; then
    echo "ERROR: invalid hostname '${HOSTNAME_OPTION}': use at most 253 characters." >&2
    exit 1
  fi
  if is_ipv4 "$normalized_hostname"; then
    echo "ERROR: hostname '${HOSTNAME_OPTION}' is a bare IP address; use a DNS name or Docker network alias." >&2
    exit 1
  fi
  if ! printf '%s' "$normalized_hostname" | grep -q '[a-z]'; then
    echo "ERROR: invalid hostname '${HOSTNAME_OPTION}': at least one letter is required." >&2
    exit 1
  fi
fi

USER_UID="$(id -u "$USERNAME" 2>/dev/null || true)"
if [ -z "$USER_UID" ]; then
  echo "ERROR: remote user '${USERNAME}' does not exist in this image." >&2
  echo "       Create it first, or set remoteUser to a user that exists." >&2
  exit 1
fi
if [ "$USER_UID" = "0" ]; then
  echo "ERROR: the Rex personal server and local SSH identity must not be root." >&2
  echo "       Set remoteUser to a non-root user and rebuild." >&2
  exit 1
fi

# The upstream installer checks these tools and verifies the downloaded archive
# against the SHA-256 in Rex's release metadata. Install missing prerequisites on
# the Debian/Ubuntu and Alpine base images used by this Feature collection.
packages=""
add_package() {
  case " ${packages} " in
    *" $1 "*) ;;
    *) packages="${packages:+${packages} }$1" ;;
  esac
}
if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
  add_package curl
  add_package ca-certificates
fi
command -v tar >/dev/null 2>&1 || add_package tar
command -v gzip >/dev/null 2>&1 || add_package gzip
if ! command -v sha256sum >/dev/null 2>&1 ||
  ! command -v mktemp >/dev/null 2>&1 ||
  ! command -v install >/dev/null 2>&1; then
  add_package coreutils
fi

if [ -n "$packages" ]; then
  echo "Installing Rex prerequisites: ${packages}"
  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y
    # The package names are controlled and contain no whitespace.
    # shellcheck disable=SC2086
    apt-get install -y --no-install-recommends $packages
  elif command -v apk >/dev/null 2>&1; then
    # shellcheck disable=SC2086
    apk add --no-cache $packages
  else
    echo "ERROR: missing Rex prerequisites: ${packages}" >&2
    echo "       Install them with the image's package manager and rebuild." >&2
    exit 1
  fi
fi

installer_dir="$(mktemp -d)"
trap 'rm -rf "$installer_dir"' EXIT
if command -v curl >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -fsSL "$INSTALLER_URL" -o "${installer_dir}/install.sh"
else
  wget -q -O "${installer_dir}/install.sh" "$INSTALLER_URL"
fi

echo "Installing Rex from the ${CHANNEL} channel..."
sh "${installer_dir}/install.sh" --tarball --channel "$CHANNEL"

if ! [ -x /usr/local/bin/rex ]; then
  echo "ERROR: /usr/local/bin/rex is missing after installation." >&2
  exit 1
fi
/usr/local/bin/rex version

# Noninteractive SSH sessions get sshd's default PATH, which includes /usr/bin.
# Add a symlink there without replacing an unrelated pre-existing path.
if [ -L /usr/bin/rex ] && [ "$(readlink /usr/bin/rex 2>/dev/null || true)" = "/usr/local/bin/rex" ]; then
  :
elif [ -e /usr/bin/rex ] || [ -L /usr/bin/rex ]; then
  echo "WARNING: /usr/bin/rex already exists and is not the Rex Feature symlink; leaving it unchanged." >&2
else
  ln -s /usr/local/bin/rex /usr/bin/rex
fi

# The dependency writes its derived/configured name here at install time. An
# explicit Rex option overrides it; an empty option leaves the registry value
# and runtime derivation untouched.
if [ -n "$HOSTNAME_OPTION" ]; then
  install -d -m 0755 "$REGISTRY_CONFIG_DIR"
  printf '%s\n' "$normalized_hostname" >"${REGISTRY_CONFIG_DIR}/hostname"
  chmod 0644 "${REGISTRY_CONFIG_DIR}/hostname"
fi

mkdir -p "$RUNTIME_DIR"
install -m 0755 "${FEATURE_DIR}/start.sh" "${RUNTIME_DIR}/start.sh"
