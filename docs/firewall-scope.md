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

## Why this is not a firewall narrowing

To stop sshd from opening 22 everywhere, a later change has to set
`services.openssh.openFirewall = false` and then allow TCP 22 again on
each path that must keep working:

- the LAN interface, by name, in `networking.firewall.interfaces`
- `tailscale0`, either as a trusted interface or with its own TCP 22
  rule

The generated hardware files do not give a stable "this is the LAN
NIC Sam uses" name that is safe to hard-code. A wrong name leaves LAN
SSH closed. Trusting all of `tailscale0` also opens every port on the
tailnet, not just 22.

Removing 22 from `allowedTCPPorts` alone does nothing while
`openFirewall` stays true.

Closing 3389 on dad_nas would not, by itself, drop SSH. It might drop
remote desktop if that port is how the NAS is reached. That is not
confirmed from this repo, so it stays open.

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

Then `nixos-rebuild test` (not `switch`) with:

- `openFirewall = false`
- TCP 22 allowed on the LAN interface you just printed
- TCP 22 allowed on `tailscale0`

From the second machine, SSH both addresses again. Also check that
`sudo` still works in a second root shell. Only then `switch`.

If either SSH path fails during `test`, reboot. `test` is not the boot
default. See [boot-rollback.md](./boot-rollback.md) once that note is
on `main`. Until then: `sudo nixos-rebuild switch --rollback` from a
generation that still works.

Do not fold this into a change that also sets
`KbdInteractiveAuthentication = false` unless
`~/.ssh/authorized_keys` on that host is non-empty.
