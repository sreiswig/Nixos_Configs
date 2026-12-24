# Workstation runbook

`sam-main` and `framework13`. Both import `modules/desktop`: SDDM with
Wayland, and Plasma 6. The login session name is `plasma`.

## sam-main

- Flake attribute `sam-main`, hostname `sam_nixos`.
- Hyprland is enabled as an extra SDDM session (`hyprland`). It is not
  the default. The Hyprland config is Home Manager in
  `hosts/sam_main/home.nix`, and its terminal binding launches Konsole.
- Konsole comes from `modules/desktop`. Kitty is not installed.
- NVIDIA environment variables are set on this host. GPU modules are
  `modules/hardware/gpu/nvidia_gpu.nix` and `intel_gpu.nix`.
- Local services worth knowing: printing (Canon UFR II), libvirt /
  virt-manager, Waydroid, Harmonia's cache client.
- `users.users.sam` is in `wheel`, `networkmanager`, `kvm`, and
  `libvirtd`.

Switch only when `make current-host` says `sam-main`. Steps are in
[rebuild.md](../rebuild.md).

## framework13

- Flake attribute `framework13`, hostname `framework13`.
- AMD (`kvm-amd` in the generated hardware file). `system.stateVersion`
  is `23.11`, which is the original install of this laptop.
- `services.fprintd` is on. Printing is on. Docker is on, and `sam` is
  in the `docker` group.
- `services.noca` is on. The `noca` CLI and its operator-host tools are
  in [noca.md](../noca.md). Gateway start, model keys, and the target
  desktop are runtime steps after the switch.
- Plasma 6 on SDDM, same desktop module as `sam-main`. This host does
  not enable Hyprland.

## Both

- OpenSSH is enabled from `modules/common`, with password authentication
  off and root login off. Keyboard-interactive authentication is a
  separate setting; do not flip password or root login while you are
  away from the machine.
- Tailscale is enabled by default from `modules/common`.
- Editor is Neovim (`programs.neovim.defaultEditor`, and
  `EDITOR=nvim`). LunarVim is not installed.
- `VAULT_ADDR` points at `https://aiserver.tail93ec7d.ts.net/vault`.

## If Plasma does not come up

On the machine, with a TTY:

```bash
systemctl status display-manager
```

SDDM should be the display manager. Do not switch the host to Hyprland
as the default session to get a picture. Fix SDDM / Plasma, or pick
Plasma in the SDDM menu if a previous manual session choice is stuck.
A previous SDDM choice is remembered on disk; the flake's default is
still `plasma` for a new login.
