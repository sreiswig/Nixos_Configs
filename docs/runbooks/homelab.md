# Homelab runbook

AIServer, dad_nas, and the asus_rog desktop. Spark and Windows are not
in the flake. How the tailnet stays up is
[network-self-heal.md](../network-self-heal.md). This page does not
store SSIDs, passwords, tokens, or Tailscale auth keys.

Merging does not switch these machines. Dry-run, then Sam runs the
switch on the host. See [rebuild.md](../rebuild.md).

## AIServer

- Attribute `AIServer`, hostname `AI_Server`.
- MagicDNS `aiserver.tail93ec7d.ts.net`.
- Sleep is disabled in the flake (logind, systemd sleep targets, and
  Home Manager power settings). It is meant to stay up.
- On the tailnet, Caddy on that name fronts Gitea (`/git`), Ollama
  (`/ollama`), Grafana (`/grafana`), Vault (`/vault`), and Attic
  (`/attic`). Vault's API address in the config is
  `https://aiserver.tail93ec7d.ts.net/vault`.
- Also on the host: Neo4j (localhost listeners), PostgreSQL for Attic,
  k3s, Docker with the NVIDIA toolkit, Ollama, Incus
  (`services.my-incus-host`), monitoring, and XRDP for a Plasma X11
  session used by Remmina.
- SSH is enabled. `modules/common` turns password authentication off.
  The host file opens SSH on the firewall and trusts `tailscale0`.
  Do not disable SSH or Tailscale from a remote session.
- WiFi SSID and PSK are NetworkManager system connections on the
  machine. They are not in this repo.
- Network self-heal runs every 2 minutes. Read
  [network-self-heal.md](../network-self-heal.md) before changing
  reboot escalation.

After a switch, from the host:

```bash
systemctl status caddy vault gitea tailscaled
tailscale status
```

From another tailnet node, open
`https://aiserver.tail93ec7d.ts.net`.

## dad_nas

- Attribute `dad_nas`, hostname `queennas`.
- MagicDNS `queennas.tail93ec7d.ts.net`. Jellyfin and Immich are
  enabled. AIServer's Caddy proxies those names at the tailnet IPs
  recorded in `hosts/AIServer/default.nix`.
- Users: `sundevil45` and `sam`, both in `wheel`.
- The firewall allows TCP 22 and 3389 on **all interfaces**. This
  runbook does not close them. Follow-up, not this change: any scoping
  must leave port 22 reachable on the LAN and on Tailscale. Do not bind
  sshd to a single address until both paths are checked from another
  machine. Port 3389 is the same follow-up.
- `services.homelab-ceph` is imported and left disabled.

## asus_rog_1070

- Attribute `asus_rog_1070`, hostname `asus-rog-1070`.
- NVIDIA plus Ollama. Plasma 6 and SDDM are configured in the host
  file (it does not import `modules/desktop`).
- The firewall allows TCP 22 on **all interfaces**. Follow-up, not this
  change: keep port 22 reachable on the LAN and on Tailscale. Do not
  bind sshd to one address here.

## incus_cloud

Not a running machine. The attribute exists so the template evaluates.
Incus on it is off. Do not switch it. Slice A is `services.my-incus-host`
on AIServer. Background is [incus-personal-cloud.md](../incus-personal-cloud.md).
