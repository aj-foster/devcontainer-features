# Rex

Installs [Rex](https://www.superlogical.com/rex/docs/) and prepares a local devcontainer as a single-user Rex target over SSH. Rex's personal server uses its default per-user Unix socket transport through [`local-ssh`](../local-ssh) and [`local-ssh-registry`](../local-ssh-registry), so no HTTP listener or `forwardPorts` entry is needed.

At every container start the Feature also runs `rex skill setup --project` in the workspace, giving supported agents Rex's skill and session-start hook without modifying host agent configuration.

## What it does

- Installs the `rex` binary from the official release tarball into `/usr/local/bin`; no systemd service or package repository is used. The upstream installer verifies the release archive's SHA-256.
- Adds `/usr/bin/rex` as a symlink to `/usr/local/bin/rex` when `/usr/bin/rex` is absent, so noninteractive SSH sessions with a minimal `PATH` resolve `rex`. An unrelated existing path is left untouched with a warning. Rex also looks in `~/.local/bin`.
- Depends on `ghcr.io/aj-foster/devcontainer-features/local-ssh-registry:0.1`, which transitively installs `local-ssh:0.1`. Those dependencies own sshd, proxy registration, and target trust for the proxy's upstream public key.
- Starts the personal server with `rex server start` using Rex's default per-user Unix socket. No listener flags are passed.
- Runs `rex skill setup --project` in the workspace at every start. Project setup is idempotent and leaves foreign skills named `rex` alone.
- Rejects `remoteUser: root`, because Rex runs with the personal server identity and local-ssh needs a non-root account.

## Usage

### Host prerequisites

Set up the `devcontainer-ssh` proxy once on the Docker host, then start its network watcher:

```sh
cd /path/to/devcontainer-ssh
./install.sh
./network-watcher.sh
```

`install.sh` creates the `local-ssh` network, `~/.local-ssh/hosts`, the proxy keypair and `~/.local-ssh-proxy/upstream_ed25519.pub`, and an empty client allowlist at `~/.local-ssh-proxy/authorized_keys`. Add each client public key to that allowlist for public-key authentication:

```sh
cat ~/.ssh/id_ed25519.pub >> ~/.local-ssh-proxy/authorized_keys
```

`network-watcher.sh` starts the proxy and attaches registered containers to the `local-ssh` network using the registration filename as the Docker network alias. It requires `fswatch` and must run as the user who owns `~/.local-ssh`. To omit the watcher, attach the target explicitly with `--network=local-ssh` and a `--network-alias` that matches the registration name.

`local-ssh-registry` bind-mounts `~/.local-ssh` to `/etc/sshpiper` and `~/.local-ssh-proxy/upstream_ed25519.pub` to `/etc/local-ssh-registry/upstream_ed25519.pub`. Those host paths must exist before the container is created, which `devcontainer-ssh/install.sh` ensures.

### Target configuration

Add the Rex Feature. `local-ssh-registry` is installed automatically; if your devcontainer CLI ignores `dependsOn`, add `local-ssh` and `local-ssh-registry` explicitly.

```jsonc
{
  "image": "mcr.microsoft.com/devcontainers/base:debian",
  "features": {
    "ghcr.io/aj-foster/devcontainer-features/rex:1": {
      "hostname": "devbox-a"
    }
  },
  "runArgs": ["--network=local-ssh", "--network-alias=devbox-a"]
}
```

When the host watcher is running, `runArgs` can be omitted because the watcher attaches the container using the registration's `container_id`. The dependency uses default `local-ssh` options: the Linux login account defaults to `remoteUser`/`containerUser` (normally `vscode`). List `local-ssh` explicitly only if you need to override its account, port, password, or `authorizedKeys`.

`hostname` is the routing alias and registration filename. Explicit names must match the Docker network alias the proxy resolves and follow the same lowercase DNS-style constraints as `local-ssh-registry`: only lowercase letters, digits, dots, hyphens, and underscores; begin and end with a letter or digit; at least one letter; at most 253 characters; and not `localhost` or a bare IPv4 address. An explicit nonempty value is persisted by this Feature's installer to `/etc/local-ssh-registry/hostname` after the dependency is installed, overriding the registry default. When `hostname` is empty, the registry derives a name from the enclosing devcontainer name or mounted workspace metadata and logs it; an empty Rex option never erases the value the dependency installed.

Derived names are stable, so parallel checkouts of one repository collide on the same registration. Set `hostname` explicitly for those cases.

### Connect

`local-ssh-registry` writes `~/.local-ssh/hosts/<alias>.json` with the target's Linux username from `/etc/local-ssh/config` and its sshd port (default `2222`). The proxy routes by the SSH username, which is the routing alias, then logs in upstream as that Linux username. The URL username is therefore the alias resolved by the registry, not the Linux account and not necessarily `vscode`.

With the proxy published on host port `2222`:

```sh
rex hosts add devbox-a ssh://devbox-a@localhost:2222
rex -S devbox-a ls
```

The equivalent SSH connection is:

```sh
ssh -p 2222 devbox-a@localhost
```

Use the configured host port if the proxy is published elsewhere. Public-key clients must be in `~/.local-ssh-proxy/authorized_keys`; password authentication forwards to the target when `local-ssh` has a password configured. Inside Rex, choose **Add Remote Host…** with the same `ssh://devbox-a@localhost:2222` URL.

## SSH transport and lifecycle

Rex's personal server listens on its default per-user Unix socket over SSH. No `--extra-listen` or `--allow-anonymous` flags are used, and no TCP port is exposed inside the target by this Feature. A normal SSH connection discovers and autostarts the personal server as long as `rex` is on the noninteractive `PATH` or in `~/.local/bin`; the Feature installs `/usr/local/bin/rex` and the `/usr/bin/rex` fallback for that lookup. Manual prestart is not required.

The `postStartCommand` runs `/usr/local/share/rex-devcontainer/start.sh` as the remote user from the workspace folder:

1. Refuses to run as root and exits nonfatally.
2. Runs `rex server start` without listener flags. This does nothing if a server is already running and never stops an existing server, because `rex server stop` ends every session.
3. Runs `rex skill setup --project` with `REX_AUTOSTART=0`, preventing a setup failure from creating a server separately from the startup above.

All startup steps are nonfatal. Personal state lives under `~/.local/state/rex`; configuration lives under `~/.config/rex`. Neither path is host-mounted by this Feature.

## Agent integration

`rex skill setup --project` writes project-scoped files rather than account-level files. With the current Rex release and Claude Code, that means:

```text
.claude/skills/rex/SKILL.md
.claude/settings.local.json
```

The hook only runs when a Claude Code session starts, calls `rex`, and ends with `|| true`, so it does not block sessions started outside Rex. Claude Code still requires the workspace folder to be trusted before it runs hooks. Setup is safe to rerun and updates files Rex previously generated.

This distinction matters with [`agent-home`](../agent-home): `agent-home` bind-mounts the host's `~/.claude`, `~/.codex`, and `~/.agents` into the container. Account-level `rex skill setup` would therefore edit the host's agent configuration through those mounts. `--project` avoids that by writing into the bind-mounted workspace instead. Review the generated `.claude` files before committing them; `.claude/settings.local.json` is intended to stay local.

## Security

Rex uses SSH rather than an anonymous HTTP listener. Connections traverse `local-ssh` sshd through the local SSH routing proxy and inherit SSH authentication:

- With public-key authentication, the proxy checks the client key against `~/.local-ssh-proxy/authorized_keys` and authenticates to the target with its shared upstream key. `local-ssh-registry` synchronizes the upstream public key into `/etc/local-ssh-registry/authorized_keys` before registering the target.
- With password authentication, the proxy forwards the password to the target's sshd, which checks the account's password when `local-ssh` has one configured. Prefer keys.

The proxy allowlist is global to registered targets. The shared `~/.local-ssh` registry is read-write for every container that mounts it, so containers with this mount belong to the trusted boundary. The proxy's private key and client allowlist are not mounted into targets. Do not publish the target's SSH port to an untrusted network; expose only the separately configured proxy.

This Feature does not create a TCP listener in the target. The `local-ssh` dependency starts sshd on `0.0.0.0:2222` (or its configured port), so normal SSH exposure and host-key cautions from `local-ssh` apply. The Feature does not change host agent configuration.

## Requirements

- Debian/Ubuntu base image with `apt-get`. Platform support is constrained by the `local-ssh` dependency, which installs `openssh-server` and rejects other distributions at install time. Alpine and other images fail during dependency installation.
- Linux x86-64 with SSE4.2 or ARM64, with glibc 2.26+ or musl, for the Rex binary. The upstream installer verifies the release archive's SHA-256.
- A non-root `remoteUser` such as `vscode`, matching the `local-ssh` login account.
- `curl` or `wget`, plus `tar`, `gzip`, and coreutils. The Feature installs missing prerequisites with `apt-get`.
- Host setup from `devcontainer-ssh`: proxy running, `local-ssh` network, registry and proxy public key directories present, and the client key in the proxy allowlist. No `forwardPorts` entry is required.

## Options

| Option | Default | Description |
| --- | --- | --- |
| `channel` | `stable` | Rex release channel: `stable`, `preview`, or `snapshot`. |
| `hostname` | `""` | SSH routing alias and registration name. Empty lets `local-ssh-registry` derive it from the enclosing devcontainer name/workspace; nonempty overrides it and is validated as a lowercase DNS-style name. |

## Updating Rex

Rebuild the container to rerun the Feature's installer against the selected channel. Rerunning the upstream installer is supported and upgrades the binary. A running server keeps its old binary until it stops; rebuilding replaces the container and its server.

## Manual verification

Inside the target, confirm installation, PATH discovery, and registration state:

```sh
rex version
command -v rex
readlink -f /usr/bin/rex
cat /etc/local-ssh/config
cat /etc/local-ssh-registry/hostname
ssh-keygen -lf /etc/local-ssh-registry/authorized_keys
ls -l /etc/sshpiper/hosts
```

From the host (or another container that reaches the proxy's published port), confirm noninteractive SSH resolves `rex` and that the alias routes to the configured Linux user:

```sh
ssh -p 2222 devbox-a@localhost 'command -v rex'
```

On the host, confirm the registration and add the host to Rex using the alias as the SSH username:

```sh
cat ~/.local-ssh/hosts/devbox-a.json
rex hosts add devbox-a ssh://devbox-a@localhost:2222
rex -S devbox-a ls
```

Confirm that a new terminal appears in the container. The registration's `username` should be the `local-ssh` account from `/etc/local-ssh/config`, not necessarily the alias or `vscode`. In a git workspace, confirm the project agent files exist and that no `~/.claude` or `~/.codex` files changed through `agent-home`.

## Maintenance

The tarball installer contract was verified **2026-12-04** against stable Rex **1.0.1** (`fd6318a2a8b1aeb29f554dc25d55aaaa8febbdb0`). Re-verify these invariants when Rex, `local-ssh`, or `local-ssh-registry` changes:

1. **Tarball install contract.** `install.sh --tarball --channel NAME` installs only `/usr/local/bin/rex`, verifies the archive checksum, and needs no init system. The installer URL is `https://pkgs.superlogical.com/rex/install.sh`.
2. **Default socket and PATH discovery.** Rex's personal server uses a per-user Unix socket by default and needs no listener flags. An SSH connection discovers and autostarts that server when `rex` is on the noninteractive `PATH` or in `~/.local/bin`. Keep the `/usr/bin/rex` fallback symlink unless Rex's discovery or the base PATH guarantees change; never clobber an unrelated path.
3. **Project setup contract.** `rex skill setup --project` writes inside the current workspace and not to account-level directories. Its generated hook tolerates a missing Rex process. If project setup starts writing to `$HOME`, stop using it automatically with `agent-home` mounts.
4. **Lifecycle contract.** The Feature's `postStartCommand` runs as the remote user from the workspace folder. `rex server start` is a no-op when a server exists; the script never stops an existing server because `rex server stop` ends every session. Project setup runs with `REX_AUTOSTART=0`.
5. **SSH registry contract.** The Feature depends on `local-ssh-registry:0.1` (which depends on `local-ssh:0.1`). The registry mounts `~/.local-ssh` at `/etc/sshpiper` and `upstream_ed25519.pub` at `/etc/local-ssh-registry/upstream_ed25519.pub`, writes `/etc/sshpiper/hosts/<alias>.json`, and resolves the upstream Linux user and port from `/etc/local-ssh/config`. An explicit `hostname` option is validated with the registry's rules and written to `/etc/local-ssh-registry/hostname` after dependency installation; an empty option must preserve the registry's file and derivation.
