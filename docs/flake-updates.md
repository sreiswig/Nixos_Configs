# Updating flake inputs

`flake.lock` pins nixpkgs, home-manager, and plasma-manager. Change it
on a branch and review the diff. Do not update the lock on a live
machine and switch in the same step unless you mean to.

## By hand

Update one input:

```bash
nix flake update nixpkgs
```

Update every input:

```bash
nix flake update
```

See what moved:

```bash
git diff flake.lock
nix flake metadata
```

Then evaluate before any switch:

```bash
nix flake check
nix build .#nixosConfigurations.<attr>.config.system.build.toplevel --dry-run
```

`make upgrade` runs `nix flake update` and then
`nixos-rebuild switch` for the current host. That is the fast path
when you already trust the new lock. It is the wrong path for an
unattended bump of nixpkgs-unstable.

## Weekly update

`.github/workflows/update-flake-lock.yml` runs on Monday at 17:00 UTC,
and when someone starts it with `workflow_dispatch`. It runs
`nix flake update` and, when `flake.lock` changed, force-pushes the
`update_flake_lock_action` branch and opens or updates one tracking
issue labeled `flake-lock`. It does not open a pull request, it does
not merge, and it does not switch a host.

Open the pull request yourself from the compare link in that issue:

https://github.com/sreiswig/Nixos_Configs/compare/main...update_flake_lock_action

A branch pushed with `GITHUB_TOKEN` does not start other workflows.
A pull request you open by hand does, so `nix flake check` and the
host dry-runs run on that PR. Review the lock diff before merging.

If a later weekly run force-pushes the branch of an already open PR,
CI will not run on that push. Close and reopen the PR, or push a
commit yourself, to start CI again.

The repository setting "Allow GitHub Actions to create and approve
pull requests" stays off. Turning it on would let the job open the
PR itself, but it would also let Actions approve pull requests, so
it is not recommended.

Dependabot already opens pull requests for GitHub Actions
(`.github/dependabot.yml`). It does not update `flake.lock`. The
workflow above is the flake equivalent.

## What not to commit

Do not commit the result of a failed update (a lock that does not
evaluate). Do not commit `result` symlinks. Those are gitignored.
