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

## Pull requests only

`.github/workflows/update-flake-lock.yml` runs on Monday at 17:00 UTC,
and when someone starts it with `workflow_dispatch`. It updates
`flake.lock` and opens a pull request. It does not merge, and it does
not switch a host.

GitHub will not run Actions on a pull request that this token opens.
Close and reopen that PR to start `nix flake check`. Read the lock
diff before merging.

Dependabot already opens pull requests for GitHub Actions
(`.github/dependabot.yml`). It does not update `flake.lock`. The
workflow above is the flake equivalent.

## What not to commit

Do not commit the result of a failed update (a lock that does not
evaluate). Do not commit `result` symlinks. Those are gitignored.
