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

### Git LFS and `grok-bot` (workstations)

`grok-bot_1.3.0_amd64.deb` is stored with Git LFS (about 118 MB).
`.gitattributes` marks `grok-bot_*.deb` as LFS, so a plain checkout holds
only a small pointer file (about 134 bytes), not the package.
`pkgs/grok-bot` unpacks that file with `dpkg-deb`, and
`modules/workstation/sam.nix` installs `grok-bot` for `sam-main` and
`framework13`.

A remote flake reference such as
`nixos-rebuild switch --flake github:sreiswig/Nixos_Configs#sam-main`
does not fetch LFS objects. The build then gets the pointer file and
fails at `dpkg`. Build those two hosts from a local checkout that has
the real file:

```bash
git lfs install
git lfs pull
ls -l grok-bot_1.3.0_amd64.deb   # about 118 MB, not 134 bytes
```

Each full `git lfs pull` downloads about 118 MB. CI only evaluates and
dry-builds, so a green CI run does not prove the real `.deb` was present.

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

## 3. Test, then switch

For a change that touches SSH, the firewall, sudo, or the display
manager, activate it without making it the boot default. This flake
does not declare `authorizedKeys`. Remote SSH uses the key file already
on the machine. Check that before a keys-only change.

```bash
test -s ~/.ssh/authorized_keys && echo 'key present' || echo 'NO KEY: do not enable keys-only remotely'
sudo nixos-rebuild test --flake .#<attr>
```

Keep a root shell open in a second terminal (`sudo -i`). From another
machine, SSH to the LAN address and to the Tailscale address. On the
host:

```bash
sudo -k && sudo true
ss -tlnp | grep ':22 '
tailscale status
```

When those succeed, make the generation the boot default:

```bash
sudo nixos-rebuild switch --flake .#<attr>
```

If `test` is bad, reboot. `test` is not a boot entry, so the previous
generation returns. From a generation that still works:

```bash
sudo nixos-rebuild switch --rollback
```

Do not `nixos-rebuild boot` and reboot for a network, SSH, or firewall
change. After `boot`, that generation is the boot default, so a power
cycle brings the broken config back. `boot` plus reboot is only for a
kernel or bootloader change, and only with console or KVM access.

A routine package change can go straight to `switch`. `make switch`
does that for the attribute `make current-host` resolved. `nh os switch`
is the same idea if `nh` is already on `PATH`.

Weekly store cleanup is `nh clean` with `--keep 5 --keep-since 14d`
(`programs.nh.clean`). It does not use
`nix-collect-garbage --delete-older-than`, which deletes old system
generations by age.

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
