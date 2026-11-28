# Secrets plan

Docs only. This pull request does not add sops-nix, agenix, keys, or
ciphertext. Nothing here is a secret.

The older note in
[autonomous_homelab_management.md](./autonomous_homelab_management.md)
says to pick sops-nix or agenix. This page is the plan: **sops-nix**,
when Sam wants it, in a later change.

## What is secret today

These paths are named in the flake. Their contents stay on the machine.
They are not in git.

| What | Where the flake points | Host |
|------|------------------------|------|
| Attic server env | `/var/lib/atticd/atticd.env` | AIServer |
| Grafana env | `/var/lib/grafana/grafana.env` | AIServer |
| Authentik env (module off) | `/var/lib/authentik/authentik.env` | AIServer |
| Ceph admin secret (module off) | `/etc/ceph/admin.secret` | dad_nas |
| WiFi | NetworkManager system connections | AIServer |

Vault data lives under `/var/lib/vault` on AIServer. The flake sets the
listen address and the public `VAULT_ADDR`. It does not store the
unseal key or tokens.

Tailscale auth keys, SSIDs, and passwords are not in this repo.

## Why sops-nix

sops-nix decrypts during activation into the same kind of env file the
services already read (`environmentFile`, Grafana's `__file{}` helper).
One age key per NixOS host, plus Sam's age key, is enough. agenix would
also work for a single operator. sops-nix matches the env files that
are already the integration point, so the service modules do not need
a second secrets API.

## Later change (not this PR)

When Sam asks to turn this on:

1. Install `sops` and `age` on a workstation. Generate Sam's age key and
   one age key per host that will decrypt. Public keys only go in git.
2. Add `sops-nix` as a flake input. Do not follow a random nixpkgs from
   that input if it has one. Use this flake's nixpkgs.
3. Add `.sops.yaml` with creation rules and age recipients. Recipients
   are public keys. Example shape, not a real key:

   ```yaml
   keys:
     - &sam AGE_PUBLIC_KEY_SAM
     - &aiserver AGE_PUBLIC_KEY_AISERVER
   creation_rules:
     - path_regex: secrets/aiserver\.yaml$
       key_groups:
         - age:
             - *sam
             - *aiserver
   ```

4. Encrypt a `secrets/aiserver.yaml` whose keys are the env vars those
   files need. Commit only the encrypted file.
5. On AIServer, set `sops.age.keyFile` to the host key outside the
   store, and `sops.secrets` that write the Attic and Grafana env files
   with the owner and mode those services already expect.
6. Point `services.atticd.environmentFile` and
   `services.my-monitoring.grafanaEnvFile` at the decrypted paths.
7. `nixos-rebuild switch` on AIServer while logged in locally or over
   an existing Tailscale session. Confirm Attic and Grafana start
   before deleting the old plaintext env files.
8. Leave WiFi in NetworkManager. Leave Vault's unseal material out of
   sops unless Sam explicitly wants it there.

Do not commit the age private keys. Do not put them in a GitHub Actions
secret for this repo. CI evaluates the flake. It does not need to
decrypt.

## What stays true until that change

- Plaintext secrets stay off git.
- A merged PR still does not switch a host.
- OpenSSH password authentication stays off. This plan does not change
  SSH, the firewall, or Tailscale.
