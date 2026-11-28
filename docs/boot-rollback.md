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

Remote changes, and anything that touches networking, SSH, the
firewall, sudo, or the display manager, use `test` first. `test`
activates the new system now and does **not** make it the boot
default. A reboot or power cycle returns the previous generation.

```bash
sudo nixos-rebuild test --flake .#<attr>
```

Keep a root shell open (`sudo -i`) in a second terminal. From another
machine, SSH to the LAN address and the Tailscale address. Then:

```bash
sudo -k && sudo true
ss -tlnp | grep ':22 '
tailscale status
```

When that succeeds, make it the boot default:

```bash
sudo nixos-rebuild switch --flake .#<attr>
```

If it fails, reboot. The previous generation comes back because `test`
never became the boot entry. From a generation that still works you can
also run `sudo nixos-rebuild switch --rollback`.

Use `nixos-rebuild boot` plus a reboot only for a change you cannot
activate live (kernel or bootloader), and only when you have the
console or the out-of-band KVM. After `boot`, the new generation is
the boot default, so a bad network config comes back on every power
cycle.

Merging a pull request does not activate anything.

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

## Garbage collection and generations

Plain `nix-collect-garbage` deletes store paths that are not roots. A
generation still on the system profile is a root, so that command does
not remove it.

`nix-collect-garbage --delete-older-than 14d` is different. It also
deletes system profile generations older than 14 days, all but the
current one. A host that is rebuilt rarely can lose its only rollback
target. This flake does not schedule that flag.

Weekly cleanup is `nh clean all --keep 5 --keep-since 14d`
(`programs.nh.clean` in `modules/common`). That keeps the newest five
generations and anything younger than 14 days, then collects store
paths nothing references. `nix.gc.automatic` is off so the two cleaners
do not both run. After `nh-clean`, the unit runs
`switch-to-configuration boot` so the systemd-boot menu is not left
pointing at a deleted closure.

Deleting generations by hand is how you throw a rollback target away:

```bash
sudo nix-env --delete-generations +5 -p /nix/var/nix/profiles/system
sudo nixos-rebuild boot --flake .#<attr>
```

`+5` means "older than the newest five". Do that only when those five
include a boot you trust. The `boot` at the end refreshes the menu.
Run it after any manual thinning, not only after the command above.

## Remote machines

AIServer, dad_nas, and the desktops are reached over Tailscale. A bad
activation can take down the path you used to get in. For those:

1. Dry-run.
2. `nixos-rebuild test` when the change touches networking, the
   firewall, SSH, sudo, or the display manager. Do not `boot` and
   reboot for that. `test` is not the boot default.
3. From another machine, SSH over the LAN address and over Tailscale.
4. Only then `nixos-rebuild switch`.
5. If `test` is bad, reboot. The previous generation returns. If the
   machine does not come back at all, use the out-of-band KVM. This
   repo cannot press that for you.

Network self-heal on AIServer can reboot the box. Read
[network-self-heal.md](./network-self-heal.md) before changing that.
It is a separate mechanism from NixOS generations.
