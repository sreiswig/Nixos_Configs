# Hosts

Operator index for this flake. MagicDNS, the apartment LAN, and hardware
probe rules live in [inventory.md](./inventory.md) and
[hardware-inventory.md](./hardware-inventory.md). This page is how you
pick a flake attribute and what that attribute is for.

Merging a pull request does not change a live machine. Sam applies a
host with the steps in [rebuild.md](./rebuild.md).

| Flake attribute | `networking.hostName` | What it is | Switch it? |
|-----------------|----------------------|------------|------------|
| `sam-main` | `sam_nixos` | Primary workstation. Plasma 6 on SDDM. Hyprland is an extra SDDM session, not the default. NVIDIA. | Yes, on that machine |
| `framework13` | `framework13` | Framework 13 laptop (AMD, first installed at stateVersion 23.11). Plasma 6 on SDDM. Fingerprint, printing, and NVIDIA NOCA. | Yes, on that machine |
| `AIServer` | `AI_Server` | Always-on services host. Caddy, Vault, Gitea, Attic, Grafana, Neo4j, Ollama, k3s, Incus. MagicDNS `aiserver.tail93ec7d.ts.net`. | Yes, on that machine, after a dry-run |
| `asus_rog_1070` | `asus-rog-1070` | Secondary NVIDIA desktop. Ollama CUDA. Plasma 6. | Yes, on that machine |
| `dad_nas` | `queennas` | Media NAS. Jellyfin and Immich. MagicDNS `queennas.tail93ec7d.ts.net`. | Yes, on that machine |
| `incus_cloud` | `incus-cloud` | Unused template. Incus on this attr is off. Slice A runs on AIServer. Disks are labels, not a real install. | No |

Machines that are not NixOS hosts in this flake:

| Name | MagicDNS | Notes |
|------|----------|--------|
| Spark | `spark-48e5.tail93ec7d.ts.net` | Ubuntu. Primary vLLM box. Not built by the flake. |
| Windows | — | Client. Not built by the flake. |

## Desktop session

`modules/desktop` enables SDDM (Wayland) and Plasma 6. NixOS's Plasma 6
module sets the display-manager default session to `plasma`. On
`sam-main`, `programs.hyprland` adds a second SDDM entry named
`hyprland`. Leave Plasma as the default. The terminal in the desktop
module is Konsole. Kitty is not part of this flake.

## Hostname to flake attribute

`make current-host` prints the mapping for the machine you are on.
`sam_nixos` is `sam-main`, `AI_Server` is `AIServer`, `queennas` is
`dad_nas`. The table is in the root `Makefile`.
