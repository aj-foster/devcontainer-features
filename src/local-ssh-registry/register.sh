#!/bin/sh
# local-ssh companion hook: publish or remove this target's routing
# registration. The base Feature invokes hooks with "up" after sshd starts and
# "down" when startup fails. Registration failures are diagnostic only.
set -u

STATUS="${1:-down}"
LOCAL_SSH_CONFIG="/etc/local-ssh/config"
HOSTNAME_FILE="/etc/local-ssh-registry/hostname"
PROXY_PUBLIC_KEY_FILE="/etc/local-ssh-registry/upstream_ed25519.pub"
AUTHORIZED_KEYS_FILE="/etc/local-ssh-registry/authorized_keys"
REGISTRY_DIR="/etc/sshpiper/hosts"
CGROUP_FILE="/proc/self/cgroup"

log() {
  printf 'local-ssh-registry: %s\n' "$*" >&2
}

as_root() {
  if [ "$(id -u)" = "0" ]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    sudo -n "$@"
  else
    return 127
  fi
}

sync_upstream_key() {
  if [ ! -r "$PROXY_PUBLIC_KEY_FILE" ]; then
    log "cannot read proxy public key ${PROXY_PUBLIC_KEY_FILE}; run the host install.sh and recreate the container"
    return 1
  fi

  key_count=$(awk '$1 != "" && $1 !~ /^#/ { count++ } END { print count + 0 }' "$PROXY_PUBLIC_KEY_FILE")
  if [ "$key_count" -ne 1 ] || ! ssh-keygen -lf "$PROXY_PUBLIC_KEY_FILE" >/dev/null 2>&1; then
    log "proxy public key ${PROXY_PUBLIC_KEY_FILE} must contain exactly one valid OpenSSH public key"
    return 1
  fi

  # Replace the managed file atomically. The source mount is read-only and the
  # destination is root-owned, so neither the login user nor another target can
  # alter which upstream key this container trusts.
  if ! as_root sh -c '
    set -eu
    source_file=$1
    destination=$2
    destination_dir=${destination%/*}
    tmp=$(mktemp "${destination_dir}/.authorized_keys.XXXXXX")
    trap '\''rm -f "$tmp"'\'' 0 HUP INT TERM
    cat "$source_file" >"$tmp"
    chown root:root "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$destination"
    trap - 0 HUP INT TERM
  ' sh "$PROXY_PUBLIC_KEY_FILE" "$AUTHORIZED_KEYS_FILE"; then
    log "could not install the proxy upstream key; root or passwordless sudo is required"
    return 1
  fi

  log "synchronized the proxy upstream public key"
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

slugify() {
  # Docker network aliases are DNS labels, so cap the slug at 63 characters.
  _slug=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' |
    sed -e 's/[^a-z0-9]\+/-/g' -e 's/^-//' -e 's/-$//' |
    cut -c1-63 | sed -e 's/-$//')
  # Match the proxy and watcher: avoid reserved and numeric-only targets.
  if [ "$_slug" = "localhost" ]; then
    _slug="target-localhost"
  elif [ -n "$_slug" ] && ! printf '%s' "$_slug" | grep -q '[a-z]'; then
    _slug=$(printf '%s' "target-${_slug}" | cut -c1-63)
  fi
  printf '%s\n' "$_slug"
}

# Run a read-only git query. An image-based target runs the entrypoint as root
# while the bind-mounted workspace is owned by the remote user, so git would
# otherwise refuse with "dubious ownership". Scope safe.directory to the
# repository being inspected rather than trusting the caller's identity.
git_read() {
  _gr_path="$1"
  shift
  git -c "safe.directory=${_gr_path}" -C "$_gr_path" "$@"
}

# Read the display name from a single devcontainer definition that enables this
# Feature. Multiple matching definitions are ambiguous: the runtime metadata does
# not identify which file produced this container, so the caller must fall back.
# The conservative parser accepts JSONC layout without requiring jq or Node.
unique_devcontainer_name() {
  _udn_count=0
  _udn_config=""
  for _udn_candidate do
    [ -f "$_udn_candidate" ] || continue
    grep -q 'local-ssh-registry' "$_udn_candidate" 2>/dev/null || continue
    _udn_count=$((_udn_count + 1))
    _udn_config="$_udn_candidate"
  done
  [ "$_udn_count" -eq 1 ] || return 1

  _udn_name=$(sed -n \
    -e 's/^[[:space:]]*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    -e 's/^{[[:space:]]*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    "$_udn_config" | head -n 1)
  [ -n "$_udn_name" ] || return 1
  printf '%s\n' "$_udn_name"
}

# Print the repository name for a workspace directory, or fail when the
# directory carries no usable metadata. A devcontainer.json name is preferred
# when exactly one applicable definition can be identified. Subsequent sources
# mirror paperclip-agent: the git origin of the workspace itself, then its
# immediate child repositories, then package metadata. The directory basename
# is deliberately not used here; the caller decides which workspace paths may
# fall back to it.
derive_workspace_name() {
  _dw_workspace="$1"

  if _dw_name=$(unique_devcontainer_name \
    "${_dw_workspace}/.devcontainer/devcontainer.json" \
    "${_dw_workspace}/.devcontainer.json"); then
    printf '%s\n' "$_dw_name"
    return 0
  fi

  if command -v git >/dev/null 2>&1; then
    if git_read "$_dw_workspace" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      # The workspace itself is a git work tree (or a subdirectory of one).
      # Without an origin, fall through to package metadata and the caller's
      # basename fallback rather than guessing from child repositories.
      _dw_remote=$(git_read "$_dw_workspace" remote get-url origin 2>/dev/null || true)
      if [ -n "$_dw_remote" ]; then
        _dw_name=${_dw_remote##*/}
        _dw_name=${_dw_name%.git}
        if [ -n "$_dw_name" ]; then
          printf '%s\n' "$_dw_name"
          return 0
        fi
      fi
    else
      # A workspace can contain independent repositories, each with its own
      # devcontainer definition. If exactly one enables this Feature, its name
      # identifies this target; otherwise retain the combined-repository name.
      set --
      for _dw_child in "$_dw_workspace"/*; do
        [ -d "$_dw_child" ] || continue
        for _dw_config in "${_dw_child}/.devcontainer/devcontainer.json" "${_dw_child}/.devcontainer.json"; do
          [ -f "$_dw_config" ] && set -- "$@" "$_dw_config"
        done
      done
      if _dw_name=$(unique_devcontainer_name "$@"); then
        printf '%s\n' "$_dw_name"
        return 0
      fi

      # Use the immediate child repositories: one child uses its origin name
      # (or its directory name without an origin); multiple children use their
      # sorted directory names joined with '-'. Nested repositories are not
      # scanned.
      _dw_count=0
      _dw_first=""
      _dw_children=""
      for _dw_child in "$_dw_workspace"/*; do
        [ -d "$_dw_child" ] || continue
        [ -e "${_dw_child}/.git" ] || continue
        _dw_child_name=$(basename "$_dw_child")
        [ "$_dw_child_name" = "node_modules" ] && continue
        _dw_count=$((_dw_count + 1))
        [ -n "$_dw_first" ] || _dw_first="$_dw_child"
        _dw_children="${_dw_children}${_dw_children:+
}${_dw_child_name}"
      done

      if [ "$_dw_count" -eq 1 ]; then
        _dw_remote=$(git_read "$_dw_first" remote get-url origin 2>/dev/null || true)
        _dw_name=""
        if [ -n "$_dw_remote" ]; then
          _dw_name=${_dw_remote##*/}
          _dw_name=${_dw_name%.git}
        fi
        [ -n "$_dw_name" ] || _dw_name=$(basename "$_dw_first")
        printf '%s\n' "$_dw_name"
        return 0
      elif [ "$_dw_count" -gt 1 ]; then
        _dw_name=$(printf '%s\n' "$_dw_children" | sort -u | tr '\n' '-' | sed -e 's/-$//')
        if [ -n "$_dw_name" ]; then
          printf '%s\n' "$_dw_name"
          return 0
        fi
      fi
    fi
  fi

  if [ -f "${_dw_workspace}/package.json" ]; then
    _dw_name=$(sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${_dw_workspace}/package.json" | head -n 1)
    if [ -n "$_dw_name" ]; then
      printf '%s\n' "$_dw_name"
      return 0
    fi
  fi

  if [ -f "${_dw_workspace}/pyproject.toml" ]; then
    _dw_name=$(awk '
      /^\[project\]/ { inproject = 1; next }
      /^\[/ { inproject = 0 }
      inproject && /^[[:space:]]*name[[:space:]]*=/ {
        line = $0
        sub(/^[^=]*=[[:space:]]*/, "", line)
        sub(/[[:space:]]+#.*$/, "", line)
        gsub(/^["'"'"']|["'"'"']$/, "", line)
        print line
        exit
      }
    ' "${_dw_workspace}/pyproject.toml")
    if [ -n "$_dw_name" ]; then
      printf '%s\n' "$_dw_name"
      return 0
    fi
  fi

  if [ -f "${_dw_workspace}/Cargo.toml" ]; then
    _dw_name=$(awk '
      /^\[package\]/ { inpackage = 1; next }
      /^\[/ { inpackage = 0 }
      inpackage && /^[[:space:]]*name[[:space:]]*=/ {
        line = $0
        sub(/^[^=]*=[[:space:]]*/, "", line)
        sub(/[[:space:]]+#.*$/, "", line)
        gsub(/^["'"'"']|["'"'"']$/, "", line)
        print line
        exit
      }
    ' "${_dw_workspace}/Cargo.toml")
    if [ -n "$_dw_name" ]; then
      printf '%s\n' "$_dw_name"
      return 0
    fi
  fi

  return 1
}

# Derive the default hostname from the mounted workspace. Candidates are the
# container working directory when it is a real absolute path other than /,
# then /workspace, then the single entry under /workspaces (the dev container
# default mount root). Only a /workspaces child may fall back to its directory
# name: /workspace is a generic mount point, and an arbitrary image working
# directory is not necessarily a project, so neither supplies a basename.
derive_default_hostname() {
  _dh_name=""
  _dh_fallback=""

  for _dh_workspace in "${PWD:-}" /workspace; do
    case "$_dh_workspace" in
      /?*) ;;
      *) continue ;;
    esac
    [ -d "$_dh_workspace" ] || continue
    if _dh_name=$(derive_workspace_name "$_dh_workspace"); then
      printf '%s\n' "$_dh_name"
      return 0
    fi
  done

  _dh_count=0
  _dh_only=""
  for _dh_child in /workspaces/*; do
    [ -d "$_dh_child" ] || continue
    _dh_count=$((_dh_count + 1))
    _dh_only="$_dh_child"
  done
  if [ "$_dh_count" -eq 1 ]; then
    if _dh_name=$(derive_workspace_name "$_dh_only"); then
      printf '%s\n' "$_dh_name"
      return 0
    fi
    _dh_fallback="$_dh_only"
  fi

  if [ -n "$_dh_fallback" ]; then
    _dh_name=$(basename "$_dh_fallback" 2>/dev/null || true)
    [ -n "$_dh_name" ] && printf '%s\n' "$_dh_name"
  fi
  return 0
}

resolve_target_name() {
  target_name=""
  if [ -r "$HOSTNAME_FILE" ]; then
    target_name="$(cat "$HOSTNAME_FILE" 2>/dev/null || true)"
  fi
  if [ -z "$target_name" ]; then
    # No configured name: prefer the devcontainer definition's display name,
    # then derive a stable one from the workspace. Fall back to the container
    # hostname when metadata is missing or ambiguous.
    target_name=$(slugify "$(derive_default_hostname)")
    [ -n "$target_name" ] || target_name=$(slugify "$(hostname 2>/dev/null || true)")
    [ -n "$target_name" ] || target_name="target"
    log "hostname option is empty; using '${target_name}'"
  fi
  target_name="$(printf '%s' "$target_name" | tr '[:upper:]' '[:lower:]')"
  case "$target_name" in
    "" | localhost | [!a-z0-9]* | *[!a-z0-9._-]* | *..* | *. | *- | *_)
      log "refusing invalid hostname '${target_name}'"
      return 1
      ;;
  esac
  if [ "${#target_name}" -gt 253 ]; then
    log "refusing invalid hostname '${target_name}': at most 253 characters allowed"
    return 1
  fi
  if is_ipv4 "$target_name"; then
    log "refusing to register bare IP address '${target_name}'"
    return 1
  fi
  if ! printf '%s' "$target_name" | grep -q '[a-z]'; then
    log "refusing invalid hostname '${target_name}': at least one letter required"
    return 1
  fi
  return 0
}

remove_registration() {
  resolve_target_name || return 0
  registration="${REGISTRY_DIR}/${target_name}.json"
  if [ -e "$registration" ] || [ -L "$registration" ]; then
    if rm -f "$registration" 2>/dev/null; then
      log "removed registration for ${target_name} because sshd is not running"
    else
      log "could not remove stale registration ${registration}"
    fi
  fi
}

# Resolve an ID the host watcher can pass to docker inspect. A full ID is
# available in cgroup paths on some engines. Docker's default container
# hostname is its short ID, which covers cgroup v2 without requiring the
# Docker socket. A custom hostname may provide no usable ID.
detect_container_id() {
  _dci_id=""
  if [ -r "$CGROUP_FILE" ]; then
    _dci_id=$(sed -n 's/.*\([0-9a-fA-F]\{64\}\).*/\1/p' "$CGROUP_FILE" 2>/dev/null | head -n 1)
  fi
  if [ -z "$_dci_id" ]; then
    _dci_id=$(hostname 2>/dev/null || true)
  fi
  _dci_id=$(printf '%s' "$_dci_id" | tr '[:upper:]' '[:lower:]')
  case "$_dci_id" in
    "" | *[!0-9a-f]*) _dci_id="" ;;
    *)
      if [ "${#_dci_id}" -lt 12 ] || [ "${#_dci_id}" -gt 64 ]; then
        _dci_id=""
      fi
      ;;
  esac
  container_id="$_dci_id"
}

register_target() {
  resolve_target_name || return 0
  if [ -z "$LOCAL_SSH_USERNAME" ]; then
    log "no username configured; skipping registration"
    return 0
  fi
  if ! sync_upstream_key; then
    log "proxy authentication is not ready; removing any stale registration"
    remove_registration
    return 0
  fi

  if ! grep -qs ' /etc/sshpiper ' /proc/mounts &&
    ! grep -qs ' /etc/sshpiper/hosts ' /proc/mounts; then
    log "/etc/sshpiper is not mounted; the proxy will not see the registration"
    return 0
  fi

  if ! mkdir -p "$REGISTRY_DIR" 2>/dev/null; then
    log "cannot create ${REGISTRY_DIR}; check mount ownership and permissions"
    return 0
  fi

  detect_container_id
  if [ -z "$container_id" ]; then
    log "could not determine the Docker container ID; omitting container_id for host network automation"
  fi

  # mktemp creates the file exclusively in the shared directory, preventing a
  # pre-created symlink from redirecting the registration write.
  if ! tmp="$(mktemp "${REGISTRY_DIR}/.${target_name}.json.XXXXXX" 2>/dev/null)"; then
    log "cannot create a temporary registration in ${REGISTRY_DIR}"
    return 0
  fi
  if [ -n "$container_id" ]; then
    registration_json=$(printf '{"username":"%s","port":%s,"container_id":"%s"}' \
      "$LOCAL_SSH_USERNAME" "$LOCAL_SSH_PORT" "$container_id")
  else
    registration_json=$(printf '{"username":"%s","port":%s}' "$LOCAL_SSH_USERNAME" "$LOCAL_SSH_PORT")
  fi
  if ! printf '%s\n' "$registration_json" >"$tmp" 2>/dev/null ||
    ! chmod 0644 "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    log "cannot write registration for ${target_name}; check mount ownership and permissions"
    return 0
  fi
  if ! mv -f "$tmp" "${REGISTRY_DIR}/${target_name}.json" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    log "cannot publish registration for ${target_name}"
    return 0
  fi

  if [ "$(id -u)" = "0" ]; then
    # Match the host mount's ownership so the proxy and host user can manage it.
    chown --reference=/etc/sshpiper "$REGISTRY_DIR" "${REGISTRY_DIR}/${target_name}.json" 2>/dev/null || true
  fi
  log "registered ${target_name} on port ${LOCAL_SSH_PORT}"
}

LOCAL_SSH_USERNAME=""
LOCAL_SSH_PORT="2222"
if [ -r "$LOCAL_SSH_CONFIG" ]; then
  # The root-owned file is generated from validated local-ssh options.
  # shellcheck disable=SC1090
  . "$LOCAL_SSH_CONFIG"
fi

if [ "$STATUS" = "up" ]; then
  register_target
else
  remove_registration
fi
exit 0
