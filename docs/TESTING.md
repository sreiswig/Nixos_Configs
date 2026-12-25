# Testing NixOS Configurations

This document outlines how to test changes to the NixOS configurations in this repository before applying them to a live system.

## Manual Testing (Makefile)

We use a `Makefile` to simplify standard testing commands.

### 1. Virtual Machine (Recommended)
You can build and boot a lightweight QEMU virtual machine that runs your exact configuration. This is safe and does not affect your host system.

**Usage:**
```bash
# Test sam-main
make vm-sam-main

# Test framework13
make vm-framework13

# Test AIServer
make vm-aiserver

# Test dad_nas
make vm-dad_nas

# Test asus_rog_1070
make vm-asus_rog_1070
```
*Note: The VM usually opens in a new window. You can interact with it to verify boot, services, and UI.*

`make vm-*` boots a QEMU virtual machine of that host config (`nixos-rebuild build-vm`). It is not `checks.x86_64-linux.warehouse`. The warehouse check is a NixOS VM test of the data warehouse module, run by `make verify-local` when KVM is available.

### 2. Full build
`make build-*` runs `nixos-rebuild build` for one host. That is a full system build. It does not switch the running system. There is no `build-incus_cloud` target.

**Usage:**
```bash
make build-sam-main
# or
make build-framework13
```

Targets: `build-sam-main`, `build-framework13`, `build-aiserver`, `build-dad_nas`, `build-asus_rog_1070`.

### 3. CI mirror (`make verify-local`)
`make verify-local` runs the same checks as `.github/workflows/ci.yml` and `.github/workflows/statix.yml`. The recipe uses `set -euo pipefail`.

1. `nix flake check`
2. `nix build .#checks.x86_64-linux.warehouse --print-build-logs` (the warehouse NixOS VM test)
3. `nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run` for `sam-main`, `framework13`, `AIServer`, `asus_rog_1070`, `dad_nas`, and `incus_cloud`
4. `nix shell --inputs-from . nixpkgs#statix -c statix check` (the statix workflow)
5. `bash scripts/spark/test-network-self-heal.sh` (the scripts job)
6. `nix shell --inputs-from . nixpkgs#shellcheck -c shellcheck scripts/spark/*.sh` (the scripts job)
7. PowerShell parse of `scripts/windows/remote-hardening.ps1`, the same parser the scripts job uses

`nix flake check` builds `checks.x86_64-linux.warehouse`. That test needs `/dev/kvm` and the word `kvm` in the `system-features` line from `nix show-config`. If either is missing, the target prints a `skip:` line and does not run those two builds. It runs `nix flake check --no-build` and then dynamically builds every non-VM flake check: every attribute under `checks.x86_64-linux` except `warehouse`, including `eval-nixos-*`, `noca-package`, `noca-eval`, `noca-module-disabled`, `warehouse-secret-paths`, and `fugu-bot-eval`. Those names are read from the flake with `nix eval --raw`, the same way the host list is read from `nixosConfigurations`. `STRICT=1` makes that skip a failure. This command does not write `system-features` into the Nix daemon config.

If `pwsh` is missing, step 7 prints a `skip:` line and continues. `STRICT=1` makes that skip a failure.

`incus_cloud` is only dry-run here. Do not switch it.

### 4. Cleaning Up
The build process creates a `result` symlink in the root directory. To remove it:
```bash
make clean
```

## Post-Consolidation Verification Checklist

After applying changes, use this checklist to ensure all components are functional and correctly centralized.

### 1. Common Services (All Hosts)
- **Tailscale**: Run `tailscale status`. You should see your mesh network nodes.
- **OpenSSH**: 
  - Try `ssh localhost`. It should prompt for your key/password (based on your config).
  - Verify security settings: `sshd -T | grep -E "passwordauthentication|permitrootlogin"`.

### 2. Common CLI Tools (All Hosts)
Verify the following tools are available in your PATH:
```bash
# Core Tools
vault --version
yazi --version
zellij --version
gh --version
lazygit --version

# Env Check
echo $EDITOR        # Should be 'nvim'
echo $VAULT_ADDR    # Should be 'https://aiserver.tail93ec7d.ts.net/vault'
```

### 3. Secret Management (Vault)
- **Connectivity**: Run `vault status`. It should return the status of the server on `AIServer`.
- **Authentication**: Run `vault login` to verify you can authenticate using your preferred method.

### 4. Host-Specific Verification

#### sam-main / framework13 (Desktop)
- **Graphical Apps**: Verify `discord`, `obsidian`, and `google-chrome` are available in the application launcher.
- **Gaming**: Run `steam` to ensure the program starts.
- **Dev Tools**: Verify `vscode` (via `code`) and `hugo` are available.

#### AIServer (Services)
- **Web Entry**: Visit `https://aiserver.tail93ec7d.ts.net` (requires Tailscale).
- **Service Status**: Check systemd units for key services:
  ```bash
  systemctl status caddy
  systemctl status vault
  systemctl status gitea
  systemctl status neo4j
  ```

## Advanced / Automated Testing

### CI/CD (GitHub Actions)
We have configured a GitHub Actions workflow (`.github/workflows/ci.yml`) that automatically tests your configuration on every push and pull request to `main`.

It performs the following checks:
1.  **Flake check:** `nix flake check` (committed `flake.lock`). This builds `checks.x86_64-linux.warehouse` (the warehouse NixOS VM test), `checks.x86_64-linux.noca-package` (builds `pkgs.noca` and checks `noca version` plus the Cosign wrapper), `checks.x86_64-linux.noca-eval`, `checks.x86_64-linux.noca-module-disabled`, and `checks.x86_64-linux.eval-nixos-<host>` (instantiate each toplevel derivation without building the closure). CI adds `kvm` to the runner's `system-features` before this step.
2.  **Dry-run toplevel:** `nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run` for `sam-main`, `framework13`, `AIServer`, `asus_rog_1070`, `dad_nas`, and `incus_cloud` (`fail-fast: false`). This does not build or switch the system. `incus_cloud` is a disk stub. Do not `nixos-rebuild switch` it.
3.  **Statix:** `.github/workflows/statix.yml` runs `nix shell --inputs-from . nixpkgs#statix -c statix check`.
4.  **Scripts job:** `bash scripts/spark/test-network-self-heal.sh`, `shellcheck scripts/spark/*.sh`, and a PowerShell parse of `scripts/windows/remote-hardening.ps1`.

`make verify-local` is the local mirror of these checks. A missing `/dev/kvm` or a `nix show-config` `system-features` line without `kvm` skips the warehouse VM test unless `STRICT=1`.

You can view the status of these checks in the "Actions" tab of your GitHub repository.
