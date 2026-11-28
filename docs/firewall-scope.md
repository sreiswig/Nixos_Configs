# Firewall scope for dad_nas and asus_rog_1070

Proposal only. This change does not edit Nix. Port 22 stays reachable
on the LAN and on Tailscale.

## What the flake does today

`services.openssh.openFirewall` defaults to **true** in this nixpkgs.
`modules/common` enables sshd and does not set `openFirewall`, so TCP
22 is opened on every interface, including the LAN NIC and
`tailscale0`.

On top of that:

| Host | `networking.firewall.allowedTCPPorts` |
|------|----------------------------------------|
| `dad_nas` (`queennas`) | 22 and 3389 |
| `asus_rog_1070` | 22 |

Those lists also apply to every interface. 3389 is not opened by an
sshd setting. Nothing in the dad_nas Nix config enables xrdp. The port
may still be in use by something installed outside this flake.

Password authentication is already off (`modules/common`). This repo
does not declare `authorizedKeys`. Login keys are the files already on
each machine.

## Why this is not a listen-address change

`services.openssh.listenAddresses` would bind sshd to one IP.

- The LAN address comes from NetworkManager and can change.
- The Tailscale address is a different interface (`tailscale0`).
- Binding to only one of those drops the other path.

Keeping 22 on both paths means not setting `listenAddresses`.

## Proposed shape (not applied)

Do not trust all of `tailscale0`. That opens every port on the tailnet.
dad_nas also serves Jellyfin and Immich, so a broad trust is the wrong
default there. A later PR, one host at a time, would look like this
and nothing else:

```nix
services.openssh.openFirewall = false;
networking.firewall.allowedTCPPorts = [ ];
networking.firewall.interfaces."tailscale0".allowedTCPPorts = [ 22 ];
networking.firewall.interfaces."<lan-nic>".allowedTCPPorts = [ 22 ];
```

`<lan-nic>` is the name from `ip -br addr` on that boot, not a name
copied out of `hardware-configuration.nix`. Tailscale gets SSH only.
If something is listening on 3389 and it should stay on the tailnet,
add `3389` to the `tailscale0` list only, not to the global list and
not to the LAN NIC, unless sundevil45 still needs LAN RDP.

Removing 22 from `allowedTCPPorts` alone does nothing while
`openFirewall` stays true. This proposal sets `openFirewall` false and
puts 22 back on the two interfaces that must keep working.

## Pre-check before any of that Nix exists

On dad_nas, with a root shell that you do not close:

```bash
ss -tlnp | grep ':3389 ' || echo 'nothing listens on 3389'
ss -tlnp | grep ':22 '
ip -br addr
test -s /home/sam/.ssh/authorized_keys && echo 'sam key present'
test -s /home/sundevil45/.ssh/authorized_keys && echo 'sundevil45 key present' || echo 'sundevil45 has no authorized_keys'
```

`sundevil45` is in `wheel` on dad_nas. If that account uses SSH or RDP
from the LAN, dropping LAN 22 or 3389 removes that path. Ask before
scoping. If nothing listens on 3389, taking it off the global list
does not hide a live service. If something listens, leave it until the
tailnet-only rule above is tested.

## When a code change is safe

Do it in its own PR, on one host, after this check from a second
machine:

```bash
# on the host, before the change
ss -tlnp | grep ':22 '
ip -br addr
tailscale ip -4
```

From another machine, SSH to the LAN address and to the Tailscale
address. Both must succeed.

Then `nixos-rebuild test` (not `switch`) with the snippet above, using
the LAN NIC name you just printed. `tailscale0` allows TCP 22 only,
unless the 3389 pre-check said RDP must stay on the tailnet.

From the second machine, SSH both addresses again. Also check that
`sudo` still works in a second root shell. Only then `switch`.

If either SSH path fails during `test`, reboot. `test` is not the boot
default. From a generation that still works:
`sudo nixos-rebuild switch --rollback`.

Do not fold this into a change that also sets
`KbdInteractiveAuthentication = false` unless
`~/.ssh/authorized_keys` on that host is non-empty.
