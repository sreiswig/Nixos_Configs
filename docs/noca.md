# NVIDIA NOCA on framework13

`framework13` enables `services.noca`. Other hosts leave the module off.
A merged pull request does not install anything until Sam switches that
laptop.

NOCA is NVIDIA-Labs Open Computer Agent, CLI release `v0.0.2`
([NVIDIA/NOCA](https://github.com/NVIDIA/NOCA)). The operator host runs
the `noca` CLI, Docker sandboxes, the OpenShell gateway, and the model
router. The desktop being controlled is a separate target.

## What the flake configures

- `pkgs.noca`, built from the `v0.0.2` source commit
  `0807956d52a0da2664259973ceb5d1e9122dd00f`
- Docker, already enabled on this host, plus `sam` in the `docker` group
- `sam` in the `kvm` group
- Cosign, `lsof`, `curl`, `tar`, `sha256sum`, and GitHub CLI
- `/usr/bin/docker`, `/usr/bin/cosign`, `/usr/bin/lsof`, and `/usr/bin/gh`,
  because NOCA looks up those tools only in trusted system directories
- `DOCKER_HOST=unix:///var/run/docker.sock` and
  `NOCA_COSIGN_BIN` pointing at the Nix Cosign
- GNOME Keyring as a Secret Service provider, unlocked by SDDM login

The module does not open firewall ports, write API keys, start the
gateway, or create a desktop VM. Keep the CLI on the flake package;
`noca upgrade` would try to replace that binary outside Nix.

## What nixpkgs cannot install

Canonical Multipass, which `noca vm create` uses, was removed from
nixpkgs as unmaintained. This flake does not enable snapd to replace it.
Create an Ubuntu 24.04 X11 desktop another way, then register it with
`noca vm add`. Linux targets also need an X11 session; Plasma on
Wayland is not a NOCA capture target.

NOCA's current Linux operator path stores VM credentials in a protected
backend. Upstream documents that managed controller deployment from a
Linux operator to a Linux target can fail on current packages. If
registration stops there, that limit is in NOCA, not in this module.

## After `nixos-rebuild switch`

Log out and back in so the `docker` and `kvm` groups apply. Then, as
`sam`:

```bash
noca version
docker info
cosign version
systemctl --user status
noca credentials configure --backend secret-service
noca credentials doctor
```

If Secret Service is locked, the systemd backend is the other Linux
option:

```bash
noca credentials configure --backend systemd
noca credentials doctor
```

Start the managed gateway. The first start downloads OpenShell v0.1.4
into `~/.noca`:

```bash
noca gateway start
noca gateway status
```

Configure a model provider. Keys stay in the environment or the
credential store, not in this repo. For an OpenAI-compatible endpoint,
use provider type `local` and the origin URL without `/v1/chat/completions`:

```bash
noca router provider create --name local-openai --type local \
  --base-url http://127.0.0.1:8000 --api-key-env OPENAI_API_KEY
noca router route add --alias noca/planning --provider local-openai \
  --model '<planning-model-id>' --timeout 600
noca router route add --alias noca/general --provider local-openai \
  --model '<vision-model-id>' --timeout 600
noca router start
```

Register a prepared Ubuntu X11 desktop, create a sandbox, and link them:

```bash
noca vm add --service-tag v0.0.2
noca sandbox create --name docs-native --base-tag v0.0.2 --pull-policy always
noca sandbox link docs-native '<target-name>'
```

Quickstart, requirements, and inference notes:
[docs.nvidia.com/noca](https://docs.nvidia.com/noca/docs/quickstart).
