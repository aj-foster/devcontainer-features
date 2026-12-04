# Rex

Installs [Rex](https://www.superlogical.com/rex/docs/) and prepares a local devcontainer as a single-user Rex server. The personal server listens only on the container's loopback interface over anonymous HTTP, and VS Code forwards that port to the host so the Rex app can connect without SSH.

At every container start the Feature also runs `rex skill setup --project` in the workspace, giving supported agents Rex's skill and session-start hook without modifying host agent configuration.

## What it does

- Installs the `rex` binary from the official release tarball into `/usr/local/bin`; no systemd service or package repository is used.
- Starts a persistent personal server as the remote user with:

  ```sh
  rex server start \
    --extra-listen http://127.0.0.1:7297 \
    --allow-anonymous
  ```

- Runs `rex skill setup --project` in the workspace at every start. Project setup is idempotent and leaves foreign skills named `rex` alone.
- Rejects `remoteUser: root`, because anonymous HTTP grants full command execution as the account running the server.

## Usage

Rex needs a project-level port forward. Add the Feature and `forwardPorts` to the project's `devcontainer.json`:

```jsonc
{
  "image": "mcr.microsoft.com/devcontainers/base:debian",
  "features": {
    "ghcr.io/aj-foster/devcontainer-features/rex:1": {}
  },
  "forwardPorts": [7297],
  "portsAttributes": {
    "7297": {
      "label": "Rex",
      "onAutoForward": "notify"
    }
  }
}
```

Rebuild, then in Rex for Mac choose **Add Remote Host…** and enter:

```text
http://localhost:7297
```

VS Code forwards container port `7297` to the host. If that local port is already in use, VS Code chooses another one; use the local address shown in its **Ports** panel instead. The CLI equivalent, after selecting the forwarded host port, is:

```sh
rex hosts add devcontainer http://localhost:7297
rex -S devcontainer ls
```

`forwardPorts` is a `devcontainer.json` property, not a Feature property, so every project using Rex must set it. Do not use `appPort` or `--extra-listen :7297`: those expose the anonymous listener on Docker interfaces, not just the VS Code forward.

## Agent integration

`rex skill setup --project` writes project-scoped files rather than account-level files. With the current Rex release and Claude Code, that means:

```text
.claude/skills/rex/SKILL.md
.claude/settings.local.json
```

The hook only runs when a Claude Code session starts, calls `rex`, and ends with `|| true`, so it does not block sessions started outside Rex. Claude Code still requires the workspace folder to be trusted before it runs hooks. Setup is safe to rerun and updates files Rex previously generated.

This distinction matters with [`agent-home`](../agent-home): `agent-home` bind-mounts the host's `~/.claude`, `~/.codex`, and `~/.agents` into the container. Account-level `rex skill setup` would therefore edit the host's agent configuration through those mounts. `--project` avoids that by writing into the bind-mounted workspace instead. Review the generated `.claude` files before committing them; `.claude/settings.local.json` is intended to stay local.

## Server lifecycle

`rex server start` does nothing if a personal server is already running. Its listener flags apply only when it creates a new server. The start script therefore:

1. Starts the server if necessary.
2. Verifies that its status includes `http://127.0.0.1:7297`.
3. Warns if an existing server lacks that listener. Restarting it would end every Rex session, so the Feature does not do that automatically.
4. Runs project agent setup with `REX_AUTOSTART=0`, preventing a setup failure from creating a second, differently configured server.

A normal devcontainer rebuild creates a fresh server with the listener. Personal state lives under `~/.local/state/rex`; configuration lives under `~/.config/rex`. Neither path is host-mounted by this Feature.

## Security

Anonymous HTTP cannot identify callers. Rex allows that listener only with `--allow-anonymous`, and every connection then has full access to start programs as the remote user.

The loopback bind limits the listener to processes inside the container and VS Code's port forward. Anyone who can reach the forwarded port on the host has the same full access, so keep VS Code's default localhost forwarding and do not expose it on a LAN interface. This mode is not suitable for a shared or untrusted host.

The Feature does not mount credentials, configure SSH, or change host agent settings. Rex has no pairing flow or API token; HTTP access is trust based solely on reachability.

## Requirements

- Linux x86-64 with SSE4.2 or ARM64, with glibc 2.26+ or musl. The upstream installer verifies the release archive's SHA-256.
- A non-root `remoteUser` such as `vscode`.
- `curl` or `wget`, plus `tar`, `gzip`, and coreutils. The Feature installs missing prerequisites with `apt-get` or `apk`.
- VS Code Dev Containers (or another client that forwards container port `7297` to the host). `devcontainer up` alone does not forward ports.

## Options

| Option | Default | Description |
| --- | --- | --- |
| `channel` | `stable` | Rex release channel: `stable`, `preview`, or `snapshot`. |

## Updating Rex

Rebuild the container to rerun the Feature's installer against the selected channel. Rerunning the upstream installer is supported and upgrades the binary. A running server keeps its old binary until it stops; rebuilding replaces the container and its server.

## Manual verification

Inside the container:

```sh
rex version
rex server status --json
curl -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1:7297/
```

The root URL returns `404`, which confirms that Rex is listening. Also confirm the server status lists:

```json
{
  "endpoint": "http://127.0.0.1:7297",
  "transport": "tcp",
  "admission": "anonymous"
}
```

From the host Rex app, add `http://localhost:7297` and confirm that a new terminal appears in the container. In a git workspace, confirm the project agent files exist and that no `~/.claude` or `~/.codex` files changed through `agent-home`.

## Maintenance

This Feature depends on Rex's installer and CLI behavior verified **2026-12-04** against stable Rex **1.0.1** (`fd6318a2a8b1aeb29f554dc25d55aaaa8febbdb0`). Re-verify these invariants if Rex changes:

1. **Tarball install contract.** `install.sh --tarball --channel NAME` installs only `/usr/local/bin/rex`, verifies the archive checksum, and needs no init system. The installer URL is `https://pkgs.superlogical.com/rex/install.sh`.
2. **Listener flags.** `rex server start --extra-listen http://127.0.0.1:7297 --allow-anonymous` creates a detached persistent personal server with a loopback TCP listener. Start options still apply only to a newly created server.
3. **Project setup contract.** `rex skill setup --project` writes inside the current workspace and not to account-level directories. Its generated hook tolerates a missing Rex process. If project setup starts writing to `$HOME`, stop using it automatically with `agent-home` mounts.
4. **Lifecycle contract.** The Feature's `postStartCommand` runs as the remote user from the workspace folder. This is what makes project-level setup target the mounted workspace.

If an existing server lacks the listener, the startup script warns rather than stopping it because `rex server stop` ends every session.
