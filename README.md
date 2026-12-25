# Nixos_Configs

NixOS flake for Sam's machines. Each machine is a
`nixosConfigurations` attribute in `flake.nix`. Shared system modules
live under `modules/`. Home Manager for the user `sam` is wired in the
flake and configured in `modules/home-manager`.

A merged pull request does not change a running machine. Apply the
flake on that host.

## Hosts

| Attribute | Hostname | What it is |
|-----------|----------|------------|
| `sam-main` | `sam_nixos` | Primary workstation. Plasma 6 on SDDM. Hyprland is a second session. |
| `framework13` | `framework13` | Framework laptop. Plasma 6 on SDDM. |
| `AIServer` | `AI_Server` | Always-on services host (`aiserver.tail93ec7d.ts.net`). |
| `asus_rog_1070` | `asus-rog-1070` | Second NVIDIA desktop. |
| `dad_nas` | `queennas` | Media NAS. |
| `incus_cloud` | `incus-cloud` | Unused template. Do not switch it. |

`make current-host` prints the attribute for the machine you are on.
Spark and Windows are in the inventory and are not flake hosts.

## Apply

```bash
make current-host
nix build .#nixosConfigurations.<attr>.config.system.build.toplevel --dry-run
# SSH, firewall, sudo, or the display manager: test first (not a boot entry).
# A reboot returns the previous generation. Then switch.
sudo nixos-rebuild test --flake .#<attr>
sudo nixos-rebuild switch --flake .#<attr>
```

A routine package change can skip `test` and `switch` directly. Do not
`boot` and reboot for a network change. That makes the new generation
the boot default.

`make switch` switches the detected host. `make upgrade` updates every
flake input and then switches. Read `git diff flake.lock` before you
do that. `make build-<attr>` and `make vm-<attr>` build without
installing onto the real disk. The Makefile target names are
`build-sam-main`, `build-framework13`, `build-aiserver`,
`build-dad_nas`, and `build-asus_rog_1070`.

## Layout

- `flake.nix` — inputs and `nixosConfigurations`
- `hosts/<name>/` — hardware and host-only settings
- `modules/` — shared NixOS modules, Home Manager, services
- `pkgs/` — packages this flake builds (`grok-bot`, `noca`)
- `docs/` — inventory and operator notes
- `.github/workflows/ci.yml` — `nix flake check` and dry-run builds

## Docs

- [Homelab inventory](docs/inventory.md) — hosts, roles, MagicDNS (incl. Spark/Windows)
- [Hosts](docs/hosts.md) — flake attribute, hostname, and whether to switch it
- [Rebuild](docs/rebuild.md) — dry-run, `nixos-rebuild test`, then switch
- [Workstation runbook](docs/runbooks/workstation.md) — sam-main and framework13
- [NOCA](docs/noca.md) — operator-host CLI on framework13
- [Homelab runbook](docs/runbooks/homelab.md) — AIServer, dad_nas, asus_rog_1070
- [Remote access](docs/remote-access/README.md) — Tailscale self-heal for AIServer, Spark, and Windows
- [Hardware inventory convention](docs/hardware-inventory.md) — how we record exact hardware
- [Testing](docs/TESTING.md) — VM builds and what CI runs
- [Network self-heal](docs/network-self-heal.md) — AIServer reconnect and reboot policy
- [Personal warehouse](docs/warehouse.md): Parquet + DuckDB on AIServer (Tailscale SSH, no public listener)
