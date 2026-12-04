---
name: devcontainer-feature-authoring
description: Author, modify, debug, or test Dev Container Features (devcontainer-feature.json, install.sh, lifecycle scripts, and Feature tests). Use for portable installation across base images and architectures, root versus remote-user execution, Feature ordering, host-home mounts, CLI installation and updates, non-interactive PATH setup, and Feature publishing.
---

# Dev Container Feature authoring

Build Features against an explicit execution contract. An install script running as root during image build is a different environment from an editor lifecycle command running later as the remote user; neither necessarily matches an interactive login shell.

## Workflow

1. Read the Feature manifest, installer, documentation, and relevant consumer configuration before changing behavior. Inspect history for prior fixes when modifying established behavior.
2. Write down the supported contract: base images, libc and package manager, architectures, image versus Compose use, install-time user, container user, intended remote user, required Feature dependencies, host OS and mounts, network assumptions, lifecycle entry points, and the actual consumer invocation.
3. Separate privileged installation from per-user setup and runtime work. Resolve each identity and home directory in the context where it is used.
4. Implement the smallest portable installer, with explicit failure for unsupported combinations and clear errors for missing prerequisites.
5. Read [references/patterns.md](references/patterns.md) when the Feature handles users, dependencies, runtimes, downloads, mounts, or long-running processes.
6. Follow [references/validation.md](references/validation.md). Exercise the Feature through the Dev Containers CLI in a consuming configuration, not only by running its installer in the current shell.
7. Document every remaining assumption and host-side prerequisite in the Feature README. Bump the Feature version when changing published behavior.

## Rules that prevent recurring failures

- Use `dependsOn` for required Features and `installsAfter` only to order Features already present. JSON declaration order is not installation order; probe prerequisites at execution time too.
- Treat `remoteUser`, `containerUser`, the user running `install.sh`, and the user running an entrypoint or lifecycle command as distinct values until verified otherwise.
- Never derive the remote user's home from root's `$HOME`, a hard-coded `vscode` account, or an interactive-shell assumption.
- Preserve ownership when installing as root on behalf of another user. Test both read access and subsequent writes or self-updates as that user.
- Use the execution environment's documented user/home variables when available; otherwise resolve accounts portably and fail clearly if the requested account does not exist. Avoid login-shell user switching when it would discard the runtime PATH, and pass `HOME` explicitly.
- Put non-interactive executables on a stable PATH, usually through an absolute symlink in an existing system bin directory. Shell profile edits alone do not configure SSH commands, lifecycle hooks, or every editor process.
- Check download and archive tools before using them; bootstrap only what is missing. Do not assume an optional runtime Feature is installed.
- Map release artifacts explicitly for each supported architecture and libc, verify downloads, and fail on unsupported platforms instead of downloading the wrong binary.
- Do not inspect Feature bind mounts during image build or expect install-time option variables in runtime scripts. Persist required values and resolve runtime-only state after mounts appear.
- Resolve context-dependent paths once and share the recorded value with profiles, diagnostics, and consumers; audit static metadata for stale defaults.
- Keep host-shared configuration and credentials separate from platform-specific binaries and mutable installations. A home-directory bind mount may cross operating systems and CPU architectures.
- Make repeated installs and restarts safe. Do not append duplicate profile lines, spawn duplicate services, or overwrite user state without checking it.
- Keep lifecycle services bound to the intended interface and document the trust boundary, especially for forwarded ports, anonymous services, shared credentials, and SSH servers.
- Do not silently widen support. If a Feature requires a specific account, distribution, runtime, mount, or network, validate it and document the requirement.

## Change discipline

Keep installation logic testable and avoid embedding host-specific values. Quote paths and usernames, use strict error handling appropriate to the declared shell, and prefer targeted ownership changes over recursive changes to a mounted home.

Do not copy a pattern merely because another Feature uses it. Confirm that the same execution context, ordering guarantees, and trust boundary apply. Consult [references/history.md](references/history.md) for the repository evidence behind these rules.
