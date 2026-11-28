# Boot and rollback

How to get a machine back to a generation that already booted. This
page does not change the bootloader.

`modules/common` enables systemd-boot and lets it touch EFI variables,
both with `mkDefault`. A host can override that. `incus_cloud` is a
stub. Do not switch it, and do not treat its boot entries as real.

`boot.loader.systemd-boot.configurationLimit` is unset (`null`). A
switch does not delete older boot entries to enforce a cap.

## Before a risky switch

On the machine you are about to change:

```bash
make current-host
nix build .#nixosConfigurations.<attr>.config.system.build.toplevel --dry-run
```

Build a generation without activating it:

```bash
sudo nixos-rebuild boot --flake .#<attr>
```

`boot` installs the generation and updates the bootloader, and leaves
the running system alone until the next reboot. `switch` activates it
now. Prefer `boot` plus a reboot when you are remote and a broken
userspace would lock you out of the session you are in.

Merging a pull request does not do either of those.

## If the new generation is bad

At the systemd-boot menu, pick the previous generation. The timeout is
the firmware and systemd-boot default. If the menu is hidden, hold
Space while the firmware hands off, or reboot and press Space as the
loader starts.

From a generation that still works:

```bash
sudo nixos-rebuild switch --rollback
```

That activates the generation before the current one and adds a new
profile entry pointing at it. It does not rewrite git.

List what is installed:

```bash
sudo nix-env --list-generations -p /nix/var/nix/profiles/system
```

`/nix/var/nix/profiles/system` is the generation that is current.
`system-*-link` entries are the older ones.

## What garbage collection does not do

Store GC deletes paths that are not roots. A generation that is still
on the system profile is a root. Deleting old store paths does not
remove that generation from the boot menu.

Deleting generations is separate, and it is how you throw away the
rollback target:

```bash
sudo nix-env --delete-generations +5 -p /nix/var/nix/profiles/system
sudo nixos-rebuild boot --flake .#<attr>
```

`+5` means "older than the newest five". Do that only when those five
include a boot you trust. Then run GC if you want the unreferenced
store paths gone.

## Remote machines

AIServer, dad_nas, and the desktops are reached over Tailscale. A bad
switch can take down the network path you used to get in. For those:

1. Dry-run.
2. `nixos-rebuild boot` rather than `switch` when the change touches
   networking, the firewall, SSH, or the display manager.
3. Reboot, and confirm SSH from another tailnet node before you rely
   on the new generation.
4. If it does not come back, use the boot menu or the out-of-band KVM.
   This repo cannot press that for you.

Network self-heal on AIServer can reboot the box. Read
[network-self-heal.md](./network-self-heal.md) before changing that.
It is a separate mechanism from NixOS generations.
