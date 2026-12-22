# Dev Container Features

A collection of [dev container Features](https://containers.dev/implementors/features/) published to GitHub Container Registry (GHCR).

## Getting started

Many of the features in the repository work together. If you'd like them all, start by running the following commands on your **host machine**:

```bash
mkdir -p ~/.agents ~/.claude ~/.codex ~/.copilot ~/.cursor ~/.togetherlink ~/.paperclip/projects
touch ~/.claude.json
```

Then, add the following to your VS Code user settings:

```json
"dev.containers.defaultFeatures": {
  "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {},
  "ghcr.io/aj-foster/devcontainer-features/claude-code:1": {},
  "ghcr.io/aj-foster/devcontainer-features/together-link:1": {},
  "ghcr.io/aj-foster/devcontainer-features/paperclip-agent:1": {},
  "ghcr.io/aj-foster/devcontainer-features/git-signing:1": {
    "signingKey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... user@host"
  }
}
```

This will automatically install the features in every dev container opened by VS Code. You'll need to fill in your SSH signing public key (or omit that feature if you aren't signing commits).

Don't have a `.devcontainer/` in your project yet? Run one of these from your project root to copy this repo's `devcontainer.json` into the right place:

```bash
# curl
mkdir -p .devcontainer && curl -fsSL https://raw.githubusercontent.com/aj-foster/devcontainer-features/main/.devcontainer/devcontainer.json -o .devcontainer/devcontainer.json
```

## Features

### `agent-home`

Bind-mounts host Cursor, Claude Code, Copilot CLI, Codex CLI, and shared `~/.agents` config into the container so MCP settings, skills, and rules stay in sync with the host.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {}
    }
}
```

Or enable it for all containers via user settings:

```json
"dev.containers.defaultFeatures": {
  "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {}
}
```

Assumes `remoteUser` is `vscode`. Host paths must exist before the container starts:

```bash
mkdir -p ~/.agents ~/.claude ~/.codex ~/.copilot ~/.cursor
touch ~/.claude.json
```

See [src/agent-home](./src/agent-home) for mounts and details.

### `claude-code`

Installs the Claude Code CLI as the remote user so its built-in auto-update can replace the install in place. Prefer this over `ghcr.io/anthropics/devcontainer-features/claude-code`, which installs as root and breaks in-place auto-update (`no write permission to npm prefix`).

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/claude-code:1": {}
    }
}
```

Or enable it for all containers via user settings (alongside `agent-home`; remove any Anthropic `claude-code` entry):

```json
"dev.containers.defaultFeatures": {
  "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {},
  "ghcr.io/aj-foster/devcontainer-features/claude-code:1": {}
}
```

Uses `npm` when it is already on PATH (and waits for `ghcr.io/devcontainers/features/node` when that Feature is listed). Otherwise it bootstraps an isolated Node.js under `/opt/claude-code` and exposes only `claude`. See [src/claude-code](./src/claude-code) for options and details.

### `together-link`

Installs the [Together Link](https://www.together.ai/link) CLI (`togetherlink`) as the remote user, with binaries isolated under `/opt/together-link` so that cross-mounting `~/.togetherlink` (via `agent-home`) shares only config/auth/sessions — never binaries — and the CLI's self-update never rewrites the host's install.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/together-link:1": {}
    }
}
```

Or enable it for all containers via user settings (alongside `agent-home`):

```json
"dev.containers.defaultFeatures": {
  "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {},
  "ghcr.io/aj-foster/devcontainer-features/together-link:1": {}
}
```

Bootstraps [Bun](https://bun.sh) if it is missing; no Node Feature required. Together Link is early-stage — see [src/together-link](./src/together-link) for the config/binary split and a maintenance guide for when the upstream installer or CLI layout changes.

### `rex`

Installs [Rex](https://www.superlogical.com/rex/docs/), registers the dev container through [`local-ssh-registry`](#local-ssh-registry), and starts Rex's default per-user personal server for SSH access. At each start it also runs `rex skill setup --project` so supported agents get Rex's skill and hook in the workspace. No port forward or anonymous HTTP listener is used.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/rex:1": {
            "hostname": "devbox-a"
        }
    }
}
```

Run `devcontainer-ssh/install.sh` and `devcontainer-ssh/network-watcher.sh` on the host first, and add your client public key to the proxy allowlist. Omit `hostname` to derive the routing alias from the nearest enclosing devcontainer definition's `name` or workspace metadata; if set, it must match the target's network alias. In Rex's **Add Remote Host…**, connect to `ssh://devbox-a@localhost:2222` (using your proxy's host port and routing alias). The URL username is the routing alias, not the container's Linux user. See [src/rex](./src/rex) for host prerequisites, project agent setup, and lifecycle details.

### `local-ssh`

Runs a hardened key- or password-authenticated `sshd` in the dev container. The login defaults to the dev container's remote user, so SSH sessions retain workspace ownership. The Feature has no host mounts or external network requirements. Add [`local-ssh-registry`](#local-ssh-registry) when the container should also be registered with a local SSH routing proxy.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/local-ssh:0.1": {
            "authorizedKeys": "ssh-ed25519 AAAA... dev@example"
        }
    }
}
```

See [src/local-ssh](./src/local-ssh) for options, lifecycle behavior, companion hooks, and security requirements.

### `local-ssh-registry`

Registers a `local-ssh` target with a local SSH routing proxy through a host bind-mounted registry. This Feature also mounts only the proxy's upstream public key and synchronizes a dedicated target `AuthorizedKeysFile`, so no manual key-copy step or build-time public key is required. `local-ssh` remains responsible for the SSH server. When `hostname` is unset, it walks ancestors of the working directory to the nearest enclosing devcontainer definition and uses its top-level `name`, regardless of which Features that definition enables. If no enclosing definition names the target, it derives a stable name from repository or package metadata so the registration can match a project-named network alias.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/local-ssh:0.1": {},
        "ghcr.io/aj-foster/devcontainer-features/local-ssh-registry:0.1": {
            "hostname": "devbox-a"
        }
    },
    "runArgs": ["--network=local-ssh", "--network-alias=devbox-a"]
}
```

Run `devcontainer-ssh/install.sh` once on the host to create the registry, network, and proxy keypair, then run `devcontainer-ssh/network-watcher.sh` to start the proxy and reconcile target network attachments. With the watcher, the `runArgs` above can be omitted. Add your client public key to the proxy allowlist as described in the proxy project's README. See [src/local-ssh-registry](./src/local-ssh-registry) for the complete setup and security requirements.

### `paperclip-agent`

Prepares a dev container as a **Paperclip SSH target on the shared `paperclip-net` network**: key-only `sshd` on `2222`, Claude Code and Together Link on the non-interactive SSH `PATH`, a mandatory host `~/.paperclip` fleet config mounted at `/opt/paperclip/shared`, a minimal manifest whose slug is the network alias, and a `--json` doctor. Paperclip reaches the target by alias on `2222`; no host port is published. The Paperclip server itself runs elsewhere; this Feature never installs or calls it.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/agent-home:1": {},
        "ghcr.io/aj-foster/devcontainer-features/paperclip-agent:1": {
            "projectName": "project-foo"
        }
    },
    "runArgs": ["--network=paperclip-net", "--network-alias=project-foo"]
}
```

Create `~/.paperclip` on the host before starting the container (`mkdir -p ~/.paperclip/projects`). Add `agent-home` to share the host's `~/.togetherlink` (or run `togetherlink configure` inside the target). Do **not** combine it with `ghcr.io/devcontainers/features/sshd`. See [src/paperclip-agent](./src/paperclip-agent) for the shared-directory schema, Compose/`runArgs` setup, manual host-side enrollment, and maintenance notes.

### `git-signing`

Writes SSH commit and tag signing configuration into the container's system git config (`/etc/gitconfig`), signing through the SSH agent the editor forwards into the container. Meant for the containers that should sign (work) rather than every container: enable it per machine via user settings, so the shared `~/.gitconfig` stays signing-free.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:debian",
    "features": {
        "ghcr.io/aj-foster/devcontainer-features/git-signing:1": {
            "signingKey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... user@host"
        }
    }
}
```

Or enable it for all containers on a machine that should sign:

```json
"dev.containers.defaultFeatures": {
  "ghcr.io/aj-foster/devcontainer-features/git-signing:1": {
    "signingKey": "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... user@host"
  }
}
```

Leaves `gpg.ssh.program` unset by default so git uses `ssh-keygen` with the forwarded agent — no 1Password binary needs to exist in the container. See [src/git-signing](./src/git-signing) for options, verification, and [what to do when signing fails](./src/git-signing/README.md#when-signing-fails).

## Repo structure

```
├── src
│   ├── agent-home
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   └── README.md
│   ├── claude-code
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   ├── bootstrap-node.sh
│   │   └── README.md
│   ├── git-signing
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   └── README.md
│   ├── paperclip-agent
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   ├── entrypoint.sh
│   │   ├── doctor.sh
│   │   └── README.md
│   ├── rex
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   ├── start.sh
│   │   └── README.md
│   ├── local-ssh
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   ├── entrypoint.sh
│   │   └── README.md
│   ├── local-ssh-registry
│   │   ├── devcontainer-feature.json
│   │   ├── install.sh
│   │   ├── register.sh
│   │   └── README.md
│   └── together-link
│       ├── devcontainer-feature.json
│       ├── install.sh
│       └── README.md
└── .github/workflows
    └── release.yaml
```

Each Feature lives under `src/<id>/` with at least a `devcontainer-feature.json` and `install.sh`.

## Publishing

Features are versioned via the `version` field in `devcontainer-feature.json` (semver). Publishing is handled by [`.github/workflows/release.yaml`](.github/workflows/release.yaml), based on [`devcontainers/feature-starter`](https://github.com/devcontainers/feature-starter).

1. Bump `version` in the Feature's `devcontainer-feature.json` when you want a new release.
2. Merge to `main`. Any push touching `src/**` publishes Features whose version is not already in GHCR.
3. To manually publish, run **Release Features** from the Actions tab (`workflow_dispatch`).
4. After the first publish, mark each GHCR package public (Settings → Packages) so it stays within the free tier:
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Fagent-home/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Fclaude-code/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Fgit-signing/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Fpaperclip-agent/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Frex/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Flocal-ssh/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Flocal-ssh-registry/settings`
   - `https://github.com/users/aj-foster/packages/container/devcontainer-features%2Ftogether-link/settings`

Published references:

```
ghcr.io/aj-foster/devcontainer-features/agent-home:1
ghcr.io/aj-foster/devcontainer-features/claude-code:1
ghcr.io/aj-foster/devcontainer-features/git-signing:1
ghcr.io/aj-foster/devcontainer-features/paperclip-agent:1
ghcr.io/aj-foster/devcontainer-features/rex:1
ghcr.io/aj-foster/devcontainer-features/local-ssh:0.1
ghcr.io/aj-foster/devcontainer-features/local-ssh-registry:0.1
ghcr.io/aj-foster/devcontainer-features/together-link:1
```

A collection metadata package is also published at `ghcr.io/aj-foster/devcontainer-features`.
