#!/bin/sh
set -eu

# The tarball install needs no package manager, systemd, or OpenRC services.
# The postStartCommand starts a personal server after the workspace is mounted.
CHANNEL="${CHANNEL:-stable}"
USERNAME="${_REMOTE_USER:-${_CONTAINER_USER:-vscode}}"
FEATURE_DIR="$(dirname -- "$0")"
FEATURE_DIR="$(cd "$FEATURE_DIR" && pwd)"
RUNTIME_DIR="/usr/local/share/rex-devcontainer"
INSTALLER_URL="https://pkgs.superlogical.com/rex/install.sh"

case "$CHANNEL" in
  stable | preview | snapshot) ;;
  *)
    echo "ERROR: unsupported Rex channel '${CHANNEL}'." >&2
    exit 1
    ;;
esac

USER_UID="$(id -u "$USERNAME" 2>/dev/null || true)"
if [ -z "$USER_UID" ]; then
  echo "ERROR: remote user '${USERNAME}' does not exist in this image." >&2
  echo "       Create it first, or set remoteUser to a user that exists." >&2
  exit 1
fi
if [ "$USER_UID" = "0" ]; then
  echo "ERROR: Rex's anonymous HTTP listener must not run as root." >&2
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

mkdir -p "$RUNTIME_DIR"
install -m 0755 "${FEATURE_DIR}/start.sh" "${RUNTIME_DIR}/start.sh"
