# Local SSH

Runs a hardened OpenSSH server in the dev container for the configured non-root user. The Feature creates the account when necessary, generates host keys, starts sshd at container start, and supports password and public-key authentication.

`local-ssh` has no host mounts or external network requirements. For registration with a local SSH routing proxy, add the [`local-ssh-registry`](../local-ssh-registry) companion Feature.

## Usage

```jsonc
{
  "image": "mcr.microsoft.com/devcontainers/base:debian",
  "features": {
    "ghcr.io/aj-foster/devcontainer-features/local-ssh:1": {
      "authorizedKeys": "ssh-ed25519 AAAA... dev@example"
    }
  }
}
```

sshd listens inside the container on port `2222` and accepts the dev container's remote user by default. Connect from another container on the same Docker network with:

```bash
ssh -p 2222 vscode@<container-hostname-or-alias>
```

For Compose targets whose service sets `user:`, that account needs passwordless `sudo` to start sshd; alternatively leave the container user as root and use `remoteUser` for editor sessions.

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `username` | `""` | Non-root Linux account sshd accepts. Empty uses `remoteUser`/`containerUser` (normally `vscode`). |
| `createUser` | `true` | Create `username` when it does not exist. Disable when a dependent Feature requires an already-provisioned account. |
| `password` | `""` | Account password. Empty disables password authentication. |
| `port` | `2222` | sshd port inside the container. |
| `authorizedKeys` | `""` | Public keys in `authorized_keys` format, one per line. |

Prefer key authentication. A password in `devcontainer.json` is visible to everyone who can read that file and is appropriate only for a local, isolated setup.

## Lifecycle

- `install.sh` installs `openssh-server`, creates or reuses the account, generates host keys, writes and validates `/etc/ssh/sshd_config.local-ssh`, and persists the resolved account and port under `/etc/local-ssh`.
- The Feature entrypoint starts sshd at every container start. It uses passwordless `sudo` when run as a non-root container user and waits up to five seconds for the daemon pidfile, avoiding a daemonization race that could otherwise invoke companion hooks with `down` while sshd is listening.
- Startup errors are logged without preventing the container command from running. After startup, the entrypoint executes the original container command.
- Repeated starts reuse the running sshd identified by `/run/sshd-local-ssh.pid`.

sshd listens on `0.0.0.0:<port>` and allows only the configured non-root account. Password authentication is enabled only when `password` is non-empty. TCP forwarding is enabled; X11 forwarding and user-supplied environment files are disabled.

Feature-managed public keys live in `/etc/local-ssh/authorized_keys` (`0644`, root-owned). sshd opens that file as the login account, so it must be world-readable; root ownership keeps the account from changing keys supplied by the image builder. sshd checks both that file and the account's existing `~/.ssh/authorized_keys`, so enabling the Feature does not overwrite an existing user's keys. Reusing an account with `password` set does replace that account's password.

## Companion hooks

Executable `*.sh` files installed in `/usr/local/share/local-ssh/hooks.d` run after sshd startup succeeds with the argument `up`, or after startup fails with `down`. Hooks run as the container entrypoint user, are executed in filename order, and are best-effort: a failure is logged without stopping the container command.

The [`local-ssh-registry`](../local-ssh-registry) companion uses this contract to synchronize the proxy's upstream public key and publish or remove proxy registrations. It adds its own managed key file to `AuthorizedKeysFile`; the base Feature's key file remains unchanged. The resolved account and port are available in `/etc/local-ssh/config`.

## Dependency contract

Other Features can declare `local-ssh` as a dependency without inheriting a host mount or network requirement. `local-ssh` owns the SSH account, host keys, sshd configuration, startup, and Feature-managed keys. Consumers keep their own manifests, PATH profiles, diagnostics, mounts, and authorization refresh.

A consumer that requires the account to pre-exist should set `createUser` to `false`; the install then fails clearly when the account is missing. Pass `port` explicitly when the consumer depends on a fixed port rather than the default. Keys written to the account's `~/.ssh/authorized_keys` are honored alongside `/etc/local-ssh/authorized_keys`.

## Requirements and security

- Debian/Ubuntu base image with `apt-get`; other distributions fail at install time.
- The login account must be non-root. With the default empty `username`, set a non-root `remoteUser`/`containerUser`, or set `username` explicitly.
- A non-root container user requires passwordless `sudo` to start sshd. `installsAfter` orders this Feature after `common-utils` when that Feature is present but does not install it.
- sshd listens on all container interfaces, so every container that can reach the network can attempt authentication.
- Host keys are generated in `/etc/ssh` at build time. Add host-key pinning on the client before exposing this service across an untrusted network.
- Do not publish the SSH port to an untrusted network.

## Manual verification

The repository has no automated Feature test harness. On a Docker host with the Dev Containers CLI, build and start a consuming configuration, then verify:

```bash
/usr/sbin/sshd -t -f /etc/ssh/sshd_config.local-ssh
cat /etc/local-ssh/config
```

Connect from another container on the same network using the configured key or password. Restart the target and confirm that the original container command still runs and only one sshd master remains.
