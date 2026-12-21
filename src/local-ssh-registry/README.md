# Local SSH Registry

Companion Feature for [`local-ssh`](../local-ssh). It bind-mounts a host registry and registers the container as a routable SSH target for a local hostname-routing proxy.

The SSH server remains owned by `local-ssh`; this Feature only adds registration. It installs a companion hook that writes the registration after sshd starts and removes it when sshd startup fails.

## Usage

Create the host registry and a user-defined network before starting the container:

```bash
mkdir -p ~/.local-ssh/hosts
docker network create local-ssh
```

Configure the target with a hostname that matches its network alias:

```jsonc
{
  "image": "mcr.microsoft.com/devcontainers/base:debian",
  "features": {
    "ghcr.io/aj-foster/devcontainer-features/local-ssh:1": {
      "authorizedKeys": "ssh-ed25519 AAAA... dev@example"
    },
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

`hostname` and `--network-alias` must match: the first names the registration file, and the second is the name Docker DNS resolves from the proxy. When `hostname` is empty, the hook derives a stable name from the mounted workspace (see [Default hostname](#default-hostname)) instead of using the random container hostname. Set the alias to the name the hook logs, or set both explicitly.

The companion depends on `local-ssh`, but list `local-ssh` explicitly when you need to set its account, port, password, or keys. For Compose, join the same external network and set the alias on the target service. When the host watcher manages attachments, the `runArgs` network and alias flags can be omitted; use `network-watcher.sh --network local-ssh` for this example's network name.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `hostname` | `""` | Registration filename and SSH routing name. Empty prefers the devcontainer definition's `name`, then derives one from the mounted workspace at start. |

The registered username and port come from `/etc/local-ssh/config`, which `local-ssh` writes from its validated options.

## Default hostname

When `hostname` is empty, the hook derives the name at container start. The workspace is the container working directory when it is an absolute path other than `/`, then `/workspace`, then the single entry under `/workspaces` (the dev container default mount root). For that workspace, the first available source wins:

1. The top-level `name` in `.devcontainer/devcontainer.json` or `.devcontainer.json` when exactly one applicable definition enables this Feature.
2. For a workspace containing independent repositories, the `name` from an immediate child's devcontainer definition when exactly one child definition enables this Feature.
3. The `origin` URL basename when the workspace is a git work tree.
4. For a workspace that only contains repositories: a single child's `origin` name or directory name; multiple children's sorted directory names joined with `-`.
5. The `name` field from `package.json`, `pyproject.toml` (`[project]`), or `Cargo.toml` (`[package]`).
6. The workspace directory name, for a `/workspaces` child only.
7. The runtime container hostname.

The result is lowercased and reduced to a DNS label: characters outside `a-z0-9` become `-`, leading and trailing `-` are removed, and the name is capped at 63 characters. The hook logs the name it registers, so the first start shows the value to use as the network alias.

Derived names are stable, so two live containers from the same project produce the same registration file and the last one started wins. Set `hostname` explicitly for parallel checkouts of one repository.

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
- The host registry directory must exist before the container starts. The bind source is `${localEnv:HOME}${localEnv:USERPROFILE}/.local-ssh`.
- The container entrypoint user needs write access to the mounted registry directory. When the hook runs as root, it changes registration ownership to match the mount.
- The proxy and target must share a user-defined Docker network. `local-ssh` listens on all container interfaces, so every container on that network can attempt authentication.
- The shared registry is read-write. Every target with the mount can replace another target's registration, so use it only with trusted containers. When the host watcher is running, a registration writer can also request attachment of a container whose ID it knows to the watcher's network.
- Do not publish the target's SSH port to an untrusted network. The example exposes only the separately configured proxy.

## Routing backend

This Feature targets the [sshpiper](https://github.com/tg123/sshpiper) hostname-routing proxy. The `/etc/sshpiper` mount target, `/etc/sshpiper/hosts` runtime registry path, and `username`/`port` JSON fields are that backend's contract. The host-side `.local-ssh` source directory is the companion convention used by the proxy wrapper. The Feature API is named `local-ssh-registry` so consumers configure the capability rather than the proxy implementation.

## Manual verification

The repository has no automated Feature test harness. On a Docker host with the Dev Containers CLI, build and start a consuming configuration, then verify:

```bash
cat /etc/local-ssh/config
cat /etc/sshpiper/hosts/devbox-a.json
```

From another container on the same network, connect through the proxy using the configured key or password. Restart the target and confirm that the original container command still runs, only one sshd master remains, and the registration is replaced rather than duplicated.
