# Environment

This is a sandboxed NixOS VM. Projects are shared from outside under `/workspaces` and `/work`; everything else is local to the VM.

- A project's `.envrc` is loaded for every Bash call, at session start and when the working directory changes. If a project has a `flake.nix` or `shell.nix` but no `.envrc`, use `nix develop -c <command>` or `nix-shell --run <command>`.
- Nix works, including builds. For a missing tool use `nix shell nixpkgs#<package> -c <command>`; there is no `sudo`.
- `docker` is rootless Podman; `podman-compose` runs compose files.
- Commit freely, but do not push. Commits are unsigned here on purpose: the user reviews them, signs them with their own key and pushes them by running `claude-vm confirm` in the repository on their side. It takes everything up to `HEAD` that no remote branch has, so finish with a clean `HEAD` (in a jj repository, `jj commit`) and tell the user it is ready. Afterwards the commits here are replaced by the signed ones, with new hashes.
- `gh` is logged in for reading and for pull requests and issues. Other Git hosts cannot be reached with credentials from here.
- The machine running the VM and its network cannot be reached, so system configurations can be built here but not switched to or deployed.
