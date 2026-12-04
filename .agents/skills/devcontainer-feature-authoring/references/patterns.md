# Portability and lifecycle patterns

## Establish the execution context

For every command, identify its user, environment, available files, and failure policy:

| Context | Typical identity | Environment to design for |
| --- | --- | --- |
| Feature `install.sh` | Image build user, commonly root | Build-time PATH and packages; Feature mounts and runtime environment are absent |
| Feature or container entrypoint | Container user; root in an image target, possibly non-root under Compose `user:` | Runtime mounts, privilege boundaries, restarts, and command chaining |
| `postCreateCommand` / `postStartCommand` | Resolved remote user | Workspace and mounts exist; interactive shell setup may not |
| Interactive terminal | Remote user | Login/profile behavior depends on the user's shell |
| Non-interactive SSH or service consumer | SSH/service account | Minimal PATH and environment; profiles may be skipped |

Do not infer one row from another. A command that works in a terminal can still fail in the context that actually invokes it.

## Users and home directories

Resolve the requested account using the Feature environment (`_REMOTE_USER`, then `_CONTAINER_USER` where that is the established contract) and a documented fallback. Obtain its home from the account database. Keep these values separate:

- the privileged user performing installation;
- the account that will own and run the installed program;
- the home used for installation state;
- the home visible later through a bind mount.

`remoteUser` selects an identity; it does not guarantee that the account already exists during Feature installation. If another Feature creates it, order the Features correctly and still emit an actionable missing-user error.

With `set -e` or `set -euo pipefail`, guard expected account-lookup failures so they do not abort before the useful diagnostic. For example, capture a `getent` lookup with `|| true`, then explicitly reject an empty result.

Use a specified non-login shell when switching users. `su -` can reset PATH and discard nvm-style shims; `su` implementations cannot be relied on to set the remote user's HOME. Pass the intended HOME and PATH explicitly rather than depending on either behavior.

Do not assume `sudo` exists. Image-based and Compose targets can run the same entrypoint with different privileges. If privileged operations are unavoidable, make normal runtime files writable by the runtime user and escalate only the individual operations that need root. Define behavior for non-root without passwordless sudo.

Change only paths the Feature owns. Recursive `chown` over a mounted home can alter unrelated host files. Conversely, root-owned installation or runtime state can break self-update and normal writes. Use `chown -h` when repairing ownership of a symlink rather than following it.

A Feature that cannot support arbitrary users should check and document its account requirement. A fixed mount target such as `/home/vscode` is a real portability constraint, not a generic user-resolution strategy.

## Dependencies and installation order

- Use `dependsOn` for Features that must be installed.
- Use `installsAfter` only to order a Feature that is already enabled; it does not install an optional dependency.
- Do not use consumer JSON key order as an installation-order mechanism.

After declaring metadata, probe prerequisites in `install.sh`. Retain actionable runtime checks for clients with incomplete dependency support. If an optional runtime is absent, bootstrap an isolated copy or fail with instructions to add the required Feature.

Check downloader, certificate trust, and archive tools before using them; minimal images may lack all three. If bootstrapping packages, implement only the declared package-manager matrix and fail early on unsupported images.

## Self-updating tools and package policy

Choose installation ownership for the tool's whole lifecycle, not merely first launch. A root-owned global package and launcher can pass `tool --version` and still fail on the runtime user's first self-update.

Probe every required location, including the module and launcher directories. Install as the runtime user when possible; otherwise make a deliberate root-install-and-repair path. Test an actual update.

Package-manager script policy can leave an apparently successful installation incomplete when a required postinstall prepares the real binary. Test fresh install and update under supported package-manager versions. Scope script approval to the one package that needs it, use a version-independent package name when updates should be covered, and write the setting as the intended user. Distinguish an unsupported optional setting from failure of a required installation step.

## Private runtimes and downloaded artifacts

A tool-private runtime should not silently become the project's runtime:

- prefer an existing suitable runtime when present;
- otherwise install under a Feature-specific directory;
- expose only the intended launcher, not private `node`, `npm`, or equivalent tools;
- mark Feature-owned runtime state so a later install can remove it safely when a real runtime exists;
- keep ownership and update behavior consistent with the runtime-user contract.

Map kernel architectures to the names used by the upstream release. Detect libc when glibc and musl require different artifacts. Verify published checksums, check the extracted executable exists, and reject unsupported platforms clearly.

Strict shell modes expose pipeline details. If a downloader feeds a parser that exits after the first match, the downloader can die from SIGPIPE and fail the pipeline despite finding valid data. Download the complete index before an early-exit parse.

Recheck upstream installer assumptions when they change. An interactive installer is not automatically suitable for a root build or a non-interactive remote user.

## Build-time versus start-time state

Feature mounts are unavailable during image build, and install-time option variables are unavailable to runtime scripts. Persist install-time choices needed at start in Feature-owned files. Read mounted inputs only after the container starts.

Resolve context-dependent paths once in the context that knows the answer. Record the result in a simple runtime artifact and make manifests, profiles, diagnostics, and consumers read it. Do not independently recompute a workspace path from each script's working directory; non-interactive SSH commonly starts in the user's home.

When replacing a constant with runtime resolution, audit static `containerEnv`, generated profiles, manifests, doctors, and external consumers together. A profile override cannot correct a value already captured by another consumer.

A chained Feature entrypoint should finish with `exec "$@"` to preserve the image/devcontainer command and signal behavior. Decide whether auxiliary startup failure is fatal or deliberately best-effort with actionable diagnostics. Keeping a container accessible can be a valid choice, but it is not a universal fail-soft rule.

## PATH in the actual consumer context

Enumerate the build shell, interactive shell, login shell, non-interactive SSH, service manager, and wrapper process as separate environments. A profile fragment works only when the consumer sources it; arbitrary non-login SSH does not guarantee that behavior.

Prefer absolute launchers or an explicit environment contract where practical. If the real consumer sources `/etc/profile`, have diagnostics source the same fragment so they test that contract. Always run the exact consumer invocation, not just an interactive `command -v`.

## Host mounts and platform boundaries

Classify each path before mounting it:

- configuration and file-backed credentials may be portable;
- keyring-backed credentials do not become file-backed because a directory is mounted;
- sessions may already synchronize through an account service and need no mount;
- SQLite databases and other mutable state may be unsafe with concurrent host/container writers;
- native binaries, runtimes, caches, and updater targets may be OS- or architecture-specific.

Mount only state that is useful and safe to share. Install binaries inside the container even when their configuration is host-backed, and prevent a container self-updater from rewriting the host installation.

Require host bind sources to exist before container creation with the correct file/directory type and ownership. Auto-creation behavior varies by driver and can produce an unwanted root-owned directory. Do not claim a mount is read-only unless read-only is enforced.

Understand when dotfiles and editor initialization run. Build-time edits to a user's global configuration can race with or be replaced by start-time dotfiles. Use an appropriate system/defaults layer or runtime reconciliation, then verify the effective configuration after startup.

## Native configuration semantics

Do not assume textual append order equals effective precedence. Learn whether the target system is first-wins, last-wins, or additive. For example, many sshd directives use the first obtained value and `ListenAddress` is additive, so a late `99-...` drop-in does not reliably override earlier includes.

Preserve existing configuration, escape values with the target syntax, and replace marker-delimited managed blocks idempotently. Handle a missing trailing newline before appending markers.

Validate through the native parser and inspect effective settings where supported: `git config --system --get`, `sshd -t`, and `sshd -T` are examples. Verify required files and postconditions too; successful command exit alone may not prove a daemon has usable host keys.

Feature options may all require schema defaults even when one is semantically required. Enforce that value in the installer. Fail early for invalid static input; warn when validity depends on a mount or state that will exist only at start.

## Services and security-sensitive integration

For a long-running process, specify who starts it, how it receives PATH and environment, how restarts avoid duplicates, where state lives, and how diagnostics distinguish warnings from hard failures.

Bind services deliberately and document consumer settings a Feature cannot express, such as port forwarding or external network aliases. Test startup after a real restart with runtime mounts and the actual container user.

Prefer forwarded agents and portable protocols over copying private keys or referring to host executable paths. Diagnose configuration, socket forwarding, and loaded identities separately. Host signing can work through a helper while the forwarded agent is empty; a GUI editor can also inherit a different agent socket from a terminal. Mounting another socket neither loads keys nor guarantees cross-host compatibility.

Keep private keys, tokens, personal paths, and other real host values out of Feature options, image layers, logs, and committed examples.
