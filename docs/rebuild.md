# Rebuild

Apply this flake on the machine you are changing. A merged PR on GitHub
does not switch a host.

Do this from a checkout of the commit you intend to boot.

## 1. Confirm the attribute

```bash
make current-host
```

That prints `hostname → flake: .#<attr>`. If it errors, you are on a
machine this Makefile does not switch (Spark, Windows, or the
`incus_cloud` template). Do not guess an attribute.

| You are on | Attribute |
|------------|-----------|
| `sam_nixos`, `sam_main`, `sam-main` | `sam-main` |
| `framework13` | `framework13` |
| `AI_Server`, `AIServer` | `AIServer` |
| `queennas`, `dad_nas` | `dad_nas` |
| `asus-rog-1070`, `asus_rog_1070` | `asus_rog_1070` |

## 2. Evaluate before switching

```bash
nix build .#nixosConfigurations.<attr>.config.system.build.toplevel --dry-run
```

`<attr>` is the flake attribute, not the hostname. For the workstation
that is:

```bash
nix build .#nixosConfigurations.sam-main.config.system.build.toplevel --dry-run
```

Dry-run evaluates the system derivation and asks the binary cache about
it. It does not install the system.

`nix flake check` checks the flake outputs. It does not switch a host.

A full local build, still without activating it:

```bash
nixos-rebuild build --flake .#<attr>
```

The Makefile targets `build-sam-main`, `build-framework13`,
`build-aiserver`, `build-dad_nas`, and `build-asus_rog_1070` do the
same for those attributes.

## 3. Switch

On the machine that should boot this config:

```bash
sudo nixos-rebuild switch --flake .#<attr>
```

`make switch` runs that for the attribute `make current-host` resolved.
`nh os switch` is the same idea if `nh` is already on `PATH`.

## 4. What not to run

- Do not `nixos-rebuild switch` `.#incus_cloud`. The hardware file is a
  stub (`/dev/disk/by-label/...`). Replace it with
  `nixos-generate-config` output on a real disk first, in its own
  change, and only if that box is actually being deployed.
- Do not bump `system.stateVersion`. It records the NixOS release the
  machine was installed with, not the channel you track.
- `make upgrade` runs `nix flake update` and then immediately switches
  the current host. That moves every flake input. Read the lockfile
  diff before you use it.
- `make vm-<name>` builds a QEMU VM (`nixos-rebuild build-vm`). On
  `sam-main` the VM user password is set only under
  `virtualisation.vmVariant`. That password is not the installed host.

## 5. After a switch

- `tailscale status` on any host that should be on the tailnet.
- Workstation: SDDM should offer Plasma. On `sam-main`, Hyprland may
  also be listed. Plasma stays the default session.
- AIServer: `systemctl status caddy vault gitea` from the host, then
  open `https://aiserver.tail93ec7d.ts.net` from another tailnet node.

More checks are in [TESTING.md](./TESTING.md). Service-specific notes
are in [runbooks/workstation.md](./runbooks/workstation.md) and
[runbooks/homelab.md](./runbooks/homelab.md).
