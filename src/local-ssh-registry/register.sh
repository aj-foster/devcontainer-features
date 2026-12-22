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

  # Replace the managed file atomically. Only the public key is mounted; the
  # root-owned destination prevents the login user from changing trusted keys.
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

# Print the preferred devcontainer definition path in a single directory.
# `.devcontainer/devcontainer.json` wins over a sibling `.devcontainer.json`.
devcontainer_config_in_dir() {
  _dcd_dir="${1%/}"
  [ -n "$_dcd_dir" ] || _dcd_dir="/"
  if [ -f "${_dcd_dir}/.devcontainer/devcontainer.json" ]; then
    printf '%s\n' "${_dcd_dir}/.devcontainer/devcontainer.json"
    return 0
  fi
  if [ -f "${_dcd_dir}/.devcontainer.json" ]; then
    printf '%s\n' "${_dcd_dir}/.devcontainer.json"
    return 0
  fi
  return 1
}

# Extract a top-level string "name" from a JSONC devcontainer definition. The
# parser tracks strings, escapes, // and /* */ comments, and brace/bracket
# depth so comments and nested "name" fields are ignored, and tolerates JSONC
# trailing commas. It needs only POSIX awk.
devcontainer_config_name() {
  _dcn_config="$1"
  [ -f "$_dcn_config" ] || return 1
  _dcn_name=$(awk '
    {
      line = $0
      n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        nextc = (i < n) ? substr(line, i + 1, 1) : ""

        if (block_comment) {
          if (block_star && c == "/") {
            block_comment = 0
            block_star = 0
          } else if (c == "*") {
            block_star = 1
          } else {
            block_star = 0
          }
          continue
        }
        if (line_comment) continue

        if (in_string) {
          if (escape) {
            escape = 0
            if (c == "\"" || c == "\\" || c == "/") {
              strbuf = strbuf c
            } else if (c == "n" || c == "r" || c == "t" || c == "b" || c == "f") {
              strbuf = strbuf " "
            } else {
              strbuf = strbuf c
            }
            continue
          }
          if (c == "\\") {
            escape = 1
            continue
          }
          if (c == "\"") {
            in_string = 0
            if (capture_name) {
              if (strbuf ~ /[^ \t\r\n]/) {
                print strbuf
                found = 1
                exit 0
              }
              exit 1
            }
            if (depth == 1) {
              pending_string = 1
              pending_token = strbuf
            }
            strbuf = ""
            continue
          }
          strbuf = strbuf c
          continue
        }

        if (c == "/" && nextc == "/") {
          line_comment = 1
          break
        }
        if (c == "/" && nextc == "*") {
          block_comment = 1
          block_star = 0
          i++
          continue
        }
        if (c == " " || c == "\t" || c == "\r") continue

        if (pending_string) {
          if (c == ":") {
            if (depth == 1 && pending_token == "name") {
              expect_name_value = 1
            }
            pending_string = 0
            pending_token = ""
            continue
          }
          pending_string = 0
          pending_token = ""
        }

        if (expect_name_value) {
          if (c == "\"") {
            in_string = 1
            escape = 0
            capture_name = 1
            strbuf = ""
            expect_name_value = 0
            continue
          }
          expect_name_value = 0
        }

        if (c == "\"") {
          in_string = 1
          escape = 0
          capture_name = 0
          strbuf = ""
          continue
        }
        if (c == "{" || c == "[") {
          depth++
          continue
        }
        if (c == "}" || c == "]") {
          if (depth > 0) depth--
          continue
        }
      }
      line_comment = 0
    }
    END {
      if (found) exit 0
      exit 1
    }
  ' "$_dcn_config" 2>/dev/null) || return 1
  [ -n "$_dcn_name" ] || return 1
  printf '%s\n' "$_dcn_name"
}

# Walk upward from a starting directory and return the top-level name from the
# nearest directory containing a devcontainer definition. The optional stop
# directory is the highest directory inspected (inclusive), keeping the scan
# inside a workspace mount root; "/" itself is never inspected. A definition
# with no usable top-level name is authoritative: return 2 instead of looking
# in an outer ancestor, so the caller can fall through to non-devcontainer
# metadata. Return 1 when no enclosing definition was found.
enclosing_devcontainer_name() {
  _edn_dir="${1%/}"
  [ -n "$_edn_dir" ] || _edn_dir="/"
  _edn_stop="${2:-}"
  if [ -n "$_edn_stop" ]; then
    _edn_stop="${_edn_stop%/}"
    [ -n "$_edn_stop" ] || _edn_stop="/"
  else
    _edn_stop="/"
  fi

  while [ "$_edn_dir" != "/" ]; do
    if _edn_config=$(devcontainer_config_in_dir "$_edn_dir"); then
      if _edn_name=$(devcontainer_config_name "$_edn_config"); then
        printf '%s\n' "$_edn_name"
        return 0
      fi
      return 2
    fi
    [ "$_edn_dir" = "$_edn_stop" ] && return 1
    _edn_parent=$(dirname "$_edn_dir" 2>/dev/null || true)
    if [ -z "$_edn_parent" ] || [ "$_edn_parent" = "$_edn_dir" ]; then
      return 1
    fi
    _edn_dir="$_edn_parent"
  done
  return 1
}

# Bound the ancestor scan for a working directory at the workspace mount root.
# Do not walk above /workspace or /workspaces/<child> into unrelated
# system-level directories. Other locations scan up to, but not including, /.
workspace_scan_boundary() {
  case "$1" in
    /workspace | /workspace/*)
      printf '%s\n' /workspace
      ;;
    /workspaces/*)
      _wsb_rest=${1#/workspaces/}
      _wsb_child=${_wsb_rest%%/*}
      if [ -n "$_wsb_child" ]; then
        printf '%s\n' "/workspaces/${_wsb_child}"
      fi
      ;;
  esac
}

# Print non-devcontainer metadata for a workspace directory, or fail when the
# directory carries no usable metadata. Devcontainer definitions are resolved
# separately by enclosing_devcontainer_name so only an ancestor definition can
# name the container; child definitions are never consulted. Sources mirror
# paperclip-agent: the git origin of the workspace itself, then its immediate
# child repositories, then package metadata. The directory basename is
# deliberately not used here; the caller decides which workspace paths may
# fall back to it.
derive_workspace_name() {
  _dw_workspace="$1"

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
#
# For the working directory, the nearest enclosing devcontainer definition in
# an ancestor directory (up to its workspace mount root) names the target even
# if that definition does not mention this Feature. A definition without a
# usable top-level name is authoritative and suppresses devcontainer lookups in
# outer candidates, then non-devcontainer metadata is used. If the working
# directory has no enclosing definition, /workspace and the single /workspaces
# child may still supply their own directly contained definition, matching the
# workspace candidate fallback order.
derive_default_hostname() {
  _dh_name=""
  _dh_fallback=""
  _dh_devcontainer_decided=0

  case "${PWD:-}" in
    /?*)
      if [ -d "$PWD" ]; then
        _dh_pwd="${PWD%/}"
        _dh_boundary=$(workspace_scan_boundary "$_dh_pwd")
        if _dh_name=$(enclosing_devcontainer_name "$_dh_pwd" "$_dh_boundary"); then
          printf '%s\n' "$_dh_name"
          return 0
        else
          _dh_status=$?
          [ "$_dh_status" -eq 2 ] && _dh_devcontainer_decided=1
        fi
        if _dh_name=$(derive_workspace_name "$PWD"); then
          printf '%s\n' "$_dh_name"
          return 0
        fi
      fi
      ;;
  esac

  if [ -d /workspace ]; then
    if [ "$_dh_devcontainer_decided" -eq 0 ]; then
      if _dh_name=$(enclosing_devcontainer_name /workspace /workspace); then
        printf '%s\n' "$_dh_name"
        return 0
      else
        _dh_status=$?
        [ "$_dh_status" -eq 2 ] && _dh_devcontainer_decided=1
      fi
    fi
    if _dh_name=$(derive_workspace_name /workspace); then
      printf '%s\n' "$_dh_name"
      return 0
    fi
  fi

  _dh_count=0
  _dh_only=""
  for _dh_child in /workspaces/*; do
    [ -d "$_dh_child" ] || continue
    _dh_count=$((_dh_count + 1))
    _dh_only="$_dh_child"
  done
  if [ "$_dh_count" -eq 1 ]; then
    if [ "$_dh_devcontainer_decided" -eq 0 ]; then
      if _dh_name=$(enclosing_devcontainer_name "$_dh_only" "$_dh_only"); then
        printf '%s\n' "$_dh_name"
        return 0
      else
        _dh_status=$?
        [ "$_dh_status" -eq 2 ] && _dh_devcontainer_decided=1
      fi
    fi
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
    # No configured name: prefer the nearest enclosing devcontainer
    # definition's display name, then derive a stable one from the workspace.
    # Fall back to the container hostname when metadata is missing.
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
