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

## Public repository

`sreiswig/Nixos_Configs` is public. Ciphertext committed here is
permanent: git history keeps it, and anyone can copy it and try later
if an age key leaks or a future break lands. Prefer a private flake
input or a private repo for `secrets/aiserver.yaml`, and keep only
public age keys in this repo.

Moving a secret into sops is a rotation, not a copy. The plaintext has
already sat on disk and in backups. Generate a new value, encrypt that,
then delete the old file. Do not encrypt the current token and keep
using it.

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

4. Encrypt a `secrets/aiserver.yaml` whose keys are **new** values
   (rotated), not a copy of the files already on disk. If the ciphertext
   is committed, put it in the private source from the section above.
   This public repo should get public keys only.
5. On AIServer, derive age from the host SSH key so there is no second
   private key file. The key stays on disk, mode `0400`, root-owned,
   and never enters the Nix store:

   ```nix
   sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
   sops.secrets."atticd-env" = {
     format = "dotenv";
     owner = "atticd";
     mode = "0400";
   };
   ```

   Decrypted files are under `/run/secrets` (tmpfs). Same shape for
   Grafana: owner `grafana`, mode `0400`. A separate
   `sops.age.keyFile` is the fallback only, and that file is also root
   and `0400`.
6. Point `services.atticd.environmentFile` and
   `services.my-monitoring.grafanaEnvFile` at
   `config.sops.secrets.<name>.path`, not at a path literal or
   `pkgs.writeText`.
7. `nixos-rebuild test` on AIServer over an existing Tailscale session,
   with a root shell still open. Confirm Attic and Grafana start, then
   `switch`. Rotate first. Delete the old plaintext env files only
   after the new values work.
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
