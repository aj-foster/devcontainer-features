# Local SSH Registry

Companion Feature for [`local-ssh`](../local-ssh). It bind-mounts the host registry and the proxy's upstream **public** key, registers the container as a routable SSH target, and configures trust for the proxy. The proxy's private key and client allowlist are never mounted into targets.

The SSH server remains owned by `local-ssh`; this Feature adds proxy key trust and registration. Its companion hook synchronizes the upstream public key before writing the registration after sshd starts, and removes the registration when sshd startup or key synchronization fails.

## Usage

Run the `devcontainer-ssh` host setup once, then start its proxy and network watcher:

```bash
cd /path/to/devcontainer-ssh
./install.sh
./network-watcher.sh
```

`install.sh` creates `~/.local-ssh/hosts`, the `local-ssh` network, and the proxy keypair. It also refreshes `upstream_ed25519.pub` from the private key so enrollment cannot use a stale public key. Add your client public key to `~/.local-ssh-proxy/authorized_keys` as described by that project.

Configure the target with a hostname that matches its network alias:

```jsonc
{
  "image": "mcr.microsoft.com/devcontainers/base:debian",
  "features": {
    "ghcr.io/aj-foster/devcontainer-features/local-ssh:1": {},
    "ghcr.io/aj-foster/devcontainer-features/local-ssh-registry:1": {
      "hostname": "devbox-a"
    }
  },
  "runArgs": ["--network=local-ssh", "--network-alias=devbox-a"]
}
```

If the proxy publishes its SSH listener on host port `2222`, connect with:

```bash
ssh -p 2222 devbox-a@localhost
```

`hostname` and `--network-alias` must match: the first names the registration file, and the second is the name Docker DNS resolves from the proxy. When `hostname` is empty, the hook derives a stable name from the enclosing devcontainer definition or mounted workspace (see [Default hostname](#default-hostname)) instead of using the random container hostname. Set the alias to the name the hook logs, or set both explicitly.

The companion depends on `local-ssh`, but list `local-ssh` explicitly when you need to set its account, port, password, or keys. For Compose, join the same external network and set the alias on the target service. When the host watcher manages attachments, the `runArgs` network and alias flags can be omitted; use `network-watcher.sh --network local-ssh` for this example's network name.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `hostname` | `""` | Registration filename and SSH routing name. Empty prefers the nearest enclosing devcontainer definition's top-level `name`, then derives one from the mounted workspace at start. |

Explicit hostnames must begin and end with a letter or digit, contain at least one letter, and use only lowercase letters, digits, dots, hyphens, and underscores. `localhost`, numeric-only names, bare IP addresses, leading underscores, and trailing hyphens or underscores are rejected consistently by the Feature, watcher, and router.

The registered username and port come from `/etc/local-ssh/config`, which `local-ssh` writes from its validated options.

## Default hostname

When `hostname` is empty, the hook derives the name at container start. For the container working directory (`PWD`, when it is an absolute path other than `/`), it walks upward through ancestor directories—stopping at the workspace mount root (`/workspace` or the enclosing `/workspaces/<name>`) and never inspecting `/`—and reads the top-level `name` from the nearest directory containing a devcontainer definition. In that directory `.devcontainer/devcontainer.json` takes precedence over `.devcontainer.json`. The definition does not need to mention `local-ssh-registry` or enable any Feature, so a project config in a mounted project root names containers whose working directory is a subdirectory of that root. A Feature such as `rex` can depend on this Feature and rely on the normal enclosing devcontainer `name`.

If the nearest definition has no usable top-level `name`, it is still authoritative: the hook does not continue upward to an outer ancestor's definition and falls through to non-devcontainer metadata instead. Sibling and immediate-child devcontainer definitions are never scanned for names.

When no enclosing definition names the working directory, the hook uses this fallback order:

1. Non-devcontainer metadata for the working directory: the `origin` URL basename when it is a git work tree; when it is not a git work tree, immediate child repositories (a single child's `origin` name or directory name, or multiple children's sorted directory names joined with `-`); then the `name` field from `package.json`, `pyproject.toml` (`[project]`), or `Cargo.toml` (`[package]`).
2. For `/workspace`, then for the single entry under `/workspaces` (the dev container default mount root): the top-level `name` from a devcontainer definition directly in that directory (skipped if an unnamed enclosing definition was already authoritative), then the same non-devcontainer metadata. Ancestors and children of these candidates are not scanned. Only the `/workspaces` child may fall back to its directory name.
3. The runtime container hostname.

The result is lowercased and reduced to a DNS label: characters outside `a-z0-9` become `-`, leading and trailing `-` are removed, and the name is capped at 63 characters. A numeric-only derived name is prefixed with `target-`, and derived `localhost` becomes `target-localhost`, so it satisfies the proxy and watcher rules. The hook logs the name it registers, so the first start shows the value to use as the network alias.

Derived names are stable, so two live containers from the same project produce the same registration file and the last one started wins. Set `hostname` explicitly for parallel checkouts of one repository.

## Proxy key trust

The Feature mounts `~/.local-ssh-proxy/upstream_ed25519.pub` at `/etc/local-ssh-registry/upstream_ed25519.pub`. The host installer sets the source file to mode `0444`; the Feature schema cannot enforce a read-only bind mount, so this protection relies on the target's non-root user and trusted-container boundary. At install time the Feature adds `/etc/local-ssh-registry/authorized_keys` to the dedicated sshd configuration's `AuthorizedKeysFile`. At every container start, before registration, the hook validates the mounted public key and atomically replaces that managed file. It preserves both the Feature-managed `/etc/local-ssh/authorized_keys` and the user's `~/.ssh/authorized_keys`.

Only the public key crosses into the target. Replacing the managed file rather than appending to a user's key file removes an old proxy key after rotation. Restart the target after rotating the host proxy keypair. If the mounted key is missing, invalid, or cannot be installed with root/passwordless `sudo`, the hook skips registration and removes a stale registration instead of advertising a broken public-key target.

## Registration

The Feature bind-mounts the host registry at `/etc/sshpiper`. After `local-ssh` starts sshd, the companion hook atomically writes:

```text
~/.local-ssh/hosts/<hostname>.json
{"username":"vscode","port":2222,"container_id":"9fb1f3c5fbf4"}
```

The host directory must exist before container creation. The write uses `mktemp` plus rename, so another registry writer cannot redirect the temporary write through a pre-created symlink and the proxy never sees a partial JSON document. Registration is not removed on a normal container stop; remove stale files manually when retiring a target. If sshd startup fails, the hook removes that target's existing registration instead of advertising an unavailable listener.

`container_id` lets the host-side `network-watcher.sh` attach the container to the proxy network with the registration filename as its alias. The hook takes a full 64-character ID from cgroup metadata when available. Otherwise it uses Docker's default container hostname, which is the 12-character short ID; the host resolves either form with `docker inspect`. No Docker socket or CLI is needed inside the target.

If the container has a custom hostname and its cgroup metadata does not expose an ID, the hook omits `container_id` and logs a diagnostic. Routing still works when the target is attached through `runArgs` or Compose, but the host watcher cannot infer which container to attach. Keep Docker's default hostname for automatic attachment, or add the full ID to the registration from the host.

## Requirements and security

- Requires [`local-ssh`](../local-ssh), declared through `dependsOn`. If your devcontainer CLI ignores `dependsOn`, add both Features explicitly and rebuild.
- The host registry directory and proxy upstream public key must exist before the container starts. Run the proxy project's `install.sh`; the registry mount uses `${localEnv:HOME}${localEnv:USERPROFILE}/.local-ssh`, and the public-key mount uses `${localEnv:HOME}${localEnv:USERPROFILE}/.local-ssh-proxy/upstream_ed25519.pub`.
- The container entrypoint user needs write access to the mounted registry directory and root or passwordless `sudo` to replace the managed authorized-keys file. When the hook runs as root, it changes registration ownership to match the mount.
- The proxy and target must share a user-defined Docker network. The host watcher starts the proxy and reconciles this attachment from the registration's `container_id`; explicit `runArgs` remain an alternative.
- The shared registry is read-write. The upstream source file is mode `0444`, but the Feature schema cannot make its bind mount read-only; target containers therefore remain part of the trusted boundary. Every target with the registry mount can replace another target's registration. When the host watcher is running, a registration writer can also request attachment of a container whose ID it knows to the watcher's network.
- Do not publish the target's SSH port to an untrusted network. The example exposes only the separately configured proxy.

## Routing backend

This Feature targets the [sshpiper](https://github.com/tg123/sshpiper) hostname-routing proxy. The `/etc/sshpiper` mount target, `/etc/sshpiper/hosts` runtime registry path, and `username`/`port` JSON fields are that backend's contract. The host-side `.local-ssh` source directory is the companion convention used by the proxy wrapper. The Feature API is named `local-ssh-registry` so consumers configure the capability rather than the proxy implementation.

## Manual verification

The repository has no automated Feature test harness. On a Docker host with the Dev Containers CLI, build and start a consuming configuration, then verify:

```bash
cat /etc/local-ssh/config
ssh-keygen -lf /etc/local-ssh-registry/upstream_ed25519.pub
ssh-keygen -lf /etc/local-ssh-registry/authorized_keys
/usr/sbin/sshd -T -f /etc/ssh/sshd_config.local-ssh | grep authorizedkeysfile
cat /etc/sshpiper/hosts/devbox-a.json
```

From another container on the same network, connect through the proxy using the configured key or password. Restart the target and confirm that the original container command still runs, only one sshd master remains, and the registration is replaced rather than duplicated.
