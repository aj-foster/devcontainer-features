# Repository evidence

These notes trace the reusable rules to commits on `main` through `7611df746da3`. Use `git show <sha> -- <path>` to inspect the original change. Product names and paths here identify evidence; they are not requirements for other Features.

## 1. Dependency semantics and declaration order

**Evidence:** `181b4039c9fe` (`src/claude-code/devcontainer-feature.json`, `src/claude-code/README.md`), `4d574eb0f306` (`src/together-link/devcontainer-feature.json`, `src/together-link/install.sh`), and `f732afad9e14` (`src/paperclip-agent/devcontainer-feature.json`, `src/paperclip-agent/install.sh`).

Custom Feature IDs could sort ahead of upstream IDs regardless of consumer JSON key order. That ran installers before `common-utils` supplied a downloader or created the remote user. The fixes added `installsAfter`, bootstrap missing prerequisites where supported, and retain explicit preflight errors. Required Paperclip dependencies use `dependsOn`, with runtime checks for clients that do not honor it fully.

**Lesson:** `dependsOn` installs a requirement; `installsAfter` orders an already-enabled Feature. Neither replaces an execution-time prerequisite check.

## 2. Remote-user existence, home lookup, and shell semantics

**Evidence:** `4d574eb0f306` and `de905973d4b3` in the Claude Code and Together Link installers.

`remoteUser` did not guarantee the account existed at install time. Missing-user `getent` could abort under strict shell modes before the useful error. `su -` reset PATH and dropped nvm shims, while `su` could not be relied on to set HOME. The fixes guard lookup failure, reject an empty home, use a specified non-login shell, and pass HOME/PATH explicitly.

**Lesson:** user selection, account creation, account lookup, and process environment are separate contracts.

## 3. Ownership must survive self-update and package policy

**Evidence:** `4f9473ccee16` and `de905973d4b3` (`src/claude-code/install.sh`), plus `ffa5bb9761a0` (`src/together-link/install.sh`).

A root-owned global npm installation later failed with `Auto-update failed: no write permission to npm prefix`. The installer learned to probe module/bin writability, install as the remote user when possible, repair ownership otherwise, and use `chown -h` for symlinks. Together Link likewise keeps its installation runtime-user-owned.

Later, npm lifecycle-script policy could suppress a required postinstall and leave a stub, producing `postinstall did not run` after install or update. The fix scopes package-specific script approval to the remote user's configuration, without a version qualifier, and warns on npm versions that do not support the setting.

**Lesson:** `tool --version` immediately after installation does not validate later updates or postinstall behavior.

## 4. Private runtime and platform support

**Evidence:** `17abe7a74551` (`src/claude-code/bootstrap-node.sh`, `src/claude-code/install.sh`) and `181b4039c9fe` (downloader bootstrap).

Claude Code uses existing npm when available; otherwise it installs isolated Node under its Feature directory and exposes only the Claude wrapper. A marker identifies Feature-owned runtime state for later cleanup. The bootstrap maps `x86_64` to `x64`, maps `aarch64`/`arm64` to `arm64`, detects musl, verifies SHA-256, and rejects unsupported architectures. It downloads the full release index before an early-exit `awk` parse to avoid downloader SIGPIPE under `pipefail`.

Together Link and Paperclip deliberately support apt-based images only rather than claiming the same matrix.

**Lesson:** isolate tool runtimes, implement the declared platform matrix, and make narrow support explicit. Strict-mode pipeline behavior is part of portability.

## 5. Build-time and start-time state differ

**Evidence:** `f732afad9e14` (`src/paperclip-agent/install.sh`, `src/paperclip-agent/entrypoint.sh`).

Feature mounts are absent during image build and install-time option variables are absent from runtime scripts. The installer persists resolved user/options under `/etc/paperclip-agent`; the entrypoint reads mounted inputs and writes runtime state. It chains the image command with `exec "$@"`. Auxiliary startup is intentionally best-effort so the container remains accessible, while the doctor reports hard failures.

**Lesson:** persist build-time choices, inspect mounts only at runtime, chain entrypoints correctly, and choose fatal versus degraded startup deliberately.

## 6. Compose changes entrypoint privilege

**Evidence:** `512e0078ebcf` (`src/paperclip-agent/install.sh`, `entrypoint.sh`, and `doctor.sh`).

An image-based target ran the entrypoint as root; a Compose service with `user:` ran it as the non-root remote user. Root-owned runtime state became unwritable, and direct host-key, runtime-directory, and sshd operations failed. Missing host keys produced `sshd: no hostkeys available -- exiting` despite the earlier assumptions.

The fix makes runtime state remote-user-owned, routes only privileged steps through direct-root/passwordless-sudo handling, supports older root-owned images through sudo, and verifies files and writability in diagnostics.

**Lesson:** test image/root, Compose/non-root with sudo, and Compose/non-root without sudo. Do not generalize this Feature's fail-soft policy to every service.

## 7. Resolve runtime paths once

**Evidence:** `512e0078ebcf` in the Paperclip entrypoint, installer, doctor, and manifest.

A fixed `/workspace` was wrong for Compose, causing an external probe to attempt `mkdir -p /workspace` with permission denied. The entrypoint now resolves an explicit option, its working directory, then `/workspace`, and records the result in the manifest and a plain-text file. The doctor consumes the recorded value because its own non-interactive SSH working directory is the user's home.

The same change illustrates follow-through risk: static `PAPERCLIP_AGENT_REMOTE_WORKSPACE=/workspace` remained in `src/paperclip-agent/devcontainer-feature.json`, while only the generated profile rereads the runtime file. Consumers outside that profile can still observe the default.

**Lesson:** changing runtime resolution requires auditing static metadata, profiles, manifests, diagnostics, and consumers together.

## 8. PATH belongs to the consumer contract

**Evidence:** `f732afad9e14` (`src/paperclip-agent/install.sh`, `doctor.sh`, and README).

The consuming SSH runner explicitly sources `/etc/profile`; the Feature and doctor share that profile fragment so diagnostics match the consumer. The README also acknowledges that arbitrary non-login SSH may need to source it manually.

**Lesson:** a profile fragment is not a universal non-interactive PATH mechanism. Test the actual invocation or use absolute launchers/an explicit environment contract.

## 9. Native configuration precedence beats append order

**Evidence:** `42c72a24879c` (`src/git-signing/install.sh`) and `f732afad9e14` (`src/paperclip-agent/install.sh`).

Git signing enforces a semantically required option despite its schema-required empty default, warns about runtime-supplied missing executables, escapes values, preserves existing content, handles missing trailing newlines, replaces managed marker blocks idempotently, and reads the result through `git config --system`.

OpenSSH supplies the counterintuitive precedence case: many sshd directives use the first obtained value and `ListenAddress` is additive. A late `99-...` file does not reliably override earlier includes. The Feature neutralizes conflicts and validates with `sshd -t`; diagnostics use `sshd -T` for effective values.

**Lesson:** fail early on static errors, warn on runtime-dependent ones, edit idempotently, and verify through the native parser and effective-configuration view.

## 10. Mount safe state, not everything

**Evidence:** `a3ecffe74f29` (`src/agent-home/devcontainer-feature.json`), `d0a06db15c6b` and `ffa5bb9761a0` (Together Link config/binary split), `79b9ae1b5514` (Copilot session note), and `59a0274b441d` (Codex keyring/SQLite notes).

The original mounts require precreated host sources with the correct type and fixed `/home/vscode` targets. Together Link moved binaries and update output to container-local `/opt` while sharing file-backed config/auth, preventing container updates from rewriting host executables. Other notes identify account-side sync that needs no mount, keyring credentials that do not become file-backed, and shared SQLite concurrent-writer hazards.

Historical docs differ on whether a missing source fails or Docker creates a root-owned directory.

**Lesson:** inventory state by type, require correct source precreation, minimize mounts, and never rely on uniform auto-creation behavior.

## 11. Forwarded-agent diagnosis has separate layers

**Evidence:** `42c72a24879c` and `73e06d3b2e02` (`src/git-signing/install.sh` and README).

A macOS host signing executable does not exist in Linux, so the Feature prefers `ssh-keygen` with the forwarded agent. Host signing can work through a helper while the forwarded agent is empty. A GUI editor may inherit a different SSH_AUTH_SOCK from a terminal. Mounting another socket neither loads identities nor guarantees cross-host compatibility.

**Lesson:** check configuration and loaded identities separately in the environment that launches the editor; distinguish socket existence, forwarding, and usable keys.

## 12. Dotfiles and editor setup are lifecycle writers

**Evidence:** `42c72a24879c` (`src/git-signing/install.sh` and README).

The Feature uses system git defaults because user `~/.gitconfig` may be a dotfiles-managed symlink created at container start. Build-time edits would race or be replaced. Editor startup can also rewrite configuration after build validation.

**Lesson:** identify every lifecycle writer, choose an appropriate defaults layer or runtime reconciliation, and recheck effective configuration after startup.

## 13. Release is part of the contract

**Evidence:** version bumps `4a92ab667717`, `2bdbc319a1a5`, and `98be667d0949`; release simplification `3a3f64cb2576`; consumer lock updates in `10e679c485113` and `ce91526b8108`.

Implementation changes require a manifest version bump and hand-maintained documentation before the manually dispatched release. The release workflow's permissions were reduced to publication needs. Consumer lockfiles record resolved versions and integrity.

`7611df746da3` removed Paperclip only from this repository's own devcontainer. The commit gives no reason and is not evidence that the Feature failed or was reverted.

**Lesson:** verify both source changes and published consumption, and do not invent incident history from terse cleanup commits.

## Evidence limit

No tracked Feature test harness appears in history through `7611df746da3`; `src/paperclip-agent/README.md` describes manual acceptance, and `.github/workflows/release.yaml` publishes without a build/test matrix. The validation reference turns observed branches and manual procedures into recommended coverage, not claims that every scenario passed.
