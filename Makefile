# Makefile for NixOS Configuration Testing

.PHONY: help switch upgrade current-host verify-local \
	vm-sam-main vm-framework13 vm-aiserver vm-dad_nas vm-asus_rog_1070 \
	build-sam-main build-framework13 build-aiserver build-dad_nas build-asus_rog_1070 \
	clean

# Map networking.hostName / hostname(1) to flake attribute names in flake.nix
# (they don't always match — e.g. sam_nixos → sam-main)
CURRENT_HOSTNAME := $(shell cat /etc/hostname 2>/dev/null || hostname)
HOST_FLAKE := $(shell \
	h="$(CURRENT_HOSTNAME)"; \
	if [ "$$h" = "sam_nixos" ] || [ "$$h" = "samnixos" ] || [ "$$h" = "sam-main" ] || [ "$$h" = "sam_main" ]; then echo sam-main; \
	elif [ "$$h" = "framework13" ]; then echo framework13; \
	elif [ "$$h" = "AI_Server" ] || [ "$$h" = "AIServer" ] || [ "$$h" = "ai_server" ]; then echo AIServer; \
	elif [ "$$h" = "queennas" ] || [ "$$h" = "dad_nas" ]; then echo dad_nas; \
	elif [ "$$h" = "asus-rog-1070" ] || [ "$$h" = "asus_rog_1070" ]; then echo asus_rog_1070; \
	fi)

# Default target
help:
	@echo "Available targets:"
	@echo "  switch           - Apply this flake to the current host (nixos-rebuild switch)"
	@echo "  upgrade          - Update flake inputs, then switch the current host"
	@echo "  current-host     - Show detected hostname → flake attribute mapping"
	@echo "  verify-local     - Mirror CI: flake check, toplevel dry-runs, statix, scripts"
	@echo "                     STRICT=1 fails a warehouse or pwsh skip"
	@echo "  vm-sam-main      - Build and run a VM for sam-main"
	@echo "  vm-framework13   - Build and run a VM for framework13"
	@echo "  vm-aiserver      - Build and run a VM for AIServer"
	@echo "  vm-dad_nas       - Build and run a VM for dad_nas"
	@echo "  vm-asus_rog_1070 - Build and run a VM for asus_rog_1070"
	@echo "  build-sam-main   - Full nixos-rebuild build for sam-main (does not switch)"
	@echo "  build-framework13 - Full nixos-rebuild build for framework13"
	@echo "  build-aiserver   - Full nixos-rebuild build for AIServer"
	@echo "  build-dad_nas    - Full nixos-rebuild build for dad_nas"
	@echo "  build-asus_rog_1070 - Full nixos-rebuild build for asus_rog_1070"
	@echo "  clean            - Remove 'result' symlinks"

# Resolve flake attr for this machine (fails clearly if unknown)
define require-host-flake
	@if [ -z "$(HOST_FLAKE)" ]; then \
		echo "error: unknown host '$(CURRENT_HOSTNAME)' — add a mapping in the Makefile"; \
		echo "  known flake attrs: sam-main framework13 AIServer dad_nas asus_rog_1070"; \
		exit 1; \
	fi
	@echo "host: $(CURRENT_HOSTNAME) → flake: .#$(HOST_FLAKE)"
endef

current-host:
	$(require-host-flake)

# Apply current locked inputs to this machine
switch:
	$(require-host-flake)
	sudo nixos-rebuild switch --flake .#$(HOST_FLAKE)

# Bump flake.lock, then apply to this machine
upgrade:
	$(require-host-flake)
	nix flake update
	sudo nixos-rebuild switch --flake .#$(HOST_FLAKE)

# VM Targets
vm-sam-main:
	nixos-rebuild build-vm --flake .#sam-main
	./result/bin/run-sam_nixos-vm

vm-framework13:
	nixos-rebuild build-vm --flake .#framework13
	./result/bin/run-framework13-vm

vm-aiserver:
	nixos-rebuild build-vm --flake .#AIServer
	./result/bin/run-AI_Server-vm

vm-dad_nas:
	nixos-rebuild build-vm --flake .#dad_nas
	./result/bin/run-queennas-vm

vm-asus_rog_1070:
	nixos-rebuild build-vm --flake .#asus_rog_1070
	./result/bin/run-asus-rog-1070-vm

# Full nixos-rebuild build. Does not switch. incus_cloud is not a build target.
build-sam-main:
	nixos-rebuild build --flake .#sam-main

build-framework13:
	nixos-rebuild build --flake .#framework13

build-aiserver:
	nixos-rebuild build --flake .#AIServer

build-dad_nas:
	nixos-rebuild build --flake .#dad_nas

build-asus_rog_1070:
	nixos-rebuild build --flake .#asus_rog_1070

# Cleanup
clean:
	rm -f result

# Blank line used to join verify-local into one shell command.
# then/else/fi stay on the same line as a command: `then;` is a syntax error.
define newline


endef

# Local mirror of .github/workflows/ci.yml and statix.yml.
# Does not write system-features into the Nix daemon config.
# incus_cloud is dry-run only (not a switch, vm, or full-build target).
# The host list is read from the flake (nix eval --raw plus concatStringsSep, no jq),
# so a new nixosConfiguration is picked up without editing this recipe.
# When KVM is missing, non-VM checks are read the same way from
# checks.x86_64-linux (everything except warehouse).
# STRICT="$(STRICT)" on the recipe line passes a command-line or environment
# STRICT through to the recipe shell explicitly.
define VERIFY_LOCAL_SCRIPT
set -euo pipefail
hosts="$$(nix eval --raw .#nixosConfigurations --apply "cs: builtins.concatStringsSep \" \" (builtins.attrNames cs)")"
if [ -z "$$hosts" ]; then echo "error: no nixosConfigurations found in the flake" >&2; exit 1; fi
warehouse_skip=""
if [ ! -e /dev/kvm ]; then warehouse_skip="$$warehouse_skip /dev/kvm is missing."; fi
features="$$(nix show-config | sed -n "/^system-features[[:space:]]*=/s/^system-features[[:space:]]*=[[:space:]]*//p")"
if ! printf "%s\n" "$$features" | grep -Eq "(^|[^A-Za-z0-9_-])kvm([^A-Za-z0-9_-]|$$)"; then warehouse_skip="$$warehouse_skip nix show-config system-features has no kvm (value: $${features:-empty})."; fi
if [ -n "$$warehouse_skip" ]; then echo "skip: warehouse VM test.$$warehouse_skip"; echo "skip: full nix flake check builds checks.x86_64-linux.warehouse, so this run uses: nix flake check --no-build"; echo "skip: not running: nix build .#checks.x86_64-linux.warehouse --print-build-logs"; echo "skip: Nix daemon system-features were not modified. Set STRICT=1 to fail this skip."; if [ "$${STRICT:-}" = 1 ]; then echo "error: STRICT=1 and the warehouse VM test was skipped" >&2; exit 1; fi; echo "running flake checks that do not need KVM"; nix flake check --no-build; check_names="$$(nix eval --raw .#checks.x86_64-linux --apply "cs: builtins.concatStringsSep \" \" (builtins.attrNames cs)")"; if [ -z "$$check_names" ]; then echo "error: no checks.x86_64-linux found in the flake" >&2; exit 1; fi; non_vm_checks=(); for check in $$check_names; do if [ "$$check" != warehouse ]; then non_vm_checks+=(".#checks.x86_64-linux.$$check"); fi; done; if [ $${#non_vm_checks[@]} -eq 0 ]; then echo "error: no non-VM checks found under checks.x86_64-linux" >&2; exit 1; fi; nix build --no-link "$${non_vm_checks[@]}"; else nix flake check; nix build .#checks.x86_64-linux.warehouse --print-build-logs; fi
for host in $$hosts; do echo "dry-run toplevel: $$host"; nix build ".#nixosConfigurations.$$host.config.system.build.toplevel" --dry-run; done
nix shell --inputs-from . nixpkgs#statix -c statix check
bash scripts/spark/test-network-self-heal.sh
nix shell --inputs-from . nixpkgs#shellcheck -c shellcheck scripts/spark/*.sh
if ! command -v pwsh >/dev/null 2>&1; then echo "skip: PowerShell parse of scripts/windows/remote-hardening.ps1 (pwsh is not on PATH). Set STRICT=1 to fail this skip."; if [ "$${STRICT:-}" = 1 ]; then echo "error: STRICT=1 and pwsh is missing" >&2; exit 1; fi; else pwsh -NoProfile -Command "\$$path = Join-Path (Get-Location) \"scripts/windows/remote-hardening.ps1\"; \$$tokens = \$$null; \$$parseErrors = \$$null; [void][System.Management.Automation.Language.Parser]::ParseFile(\$$path, [ref]\$$tokens, [ref]\$$parseErrors); if (\$$null -ne \$$parseErrors -and \$$parseErrors.Count -gt 0) { foreach (\$$parseError in \$$parseErrors) { Write-Output \$$parseError.ToString() }; exit 1 }"; fi
endef

verify-local:
	@STRICT="$(STRICT)" bash -euo pipefail -c '$(subst $(newline),;,$(VERIFY_LOCAL_SCRIPT))'
