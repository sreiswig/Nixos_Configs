{ config, pkgs, ... }:

{
  imports = [
    # Shared Modules
    ../../modules/common
    ../../modules/desktop
    ../../modules/services/opentelemetry.nix

    # Local Configuration
    ./hardware-configuration.nix
    ../../modules/security/workstation-baseline.nix
  ];

  # Disabled until the Cyber-SOC pipeline is actually wired (AI Server + Loki/LLM).
  services.my-opentelemetry.enable = false;
  services.my-opentelemetry.role = "agent";

  # Power management is nixos-hardware's framework-13-7040-amd module,
  # passed in from flake.nix (amd-pstate, power-profiles-daemon, fwupd).
  # First boot of this module: `sudo nixos-rebuild test --flake .#framework13`
  # (no new boot entry). Confirm password sudo still works, then switch.
  # Rollback is the previous systemd-boot generation.
  networking.hostName = "framework13";

  # Specific Services
  services.printing.enable = true;
  services.fprintd.enable = true;
  virtualisation.docker.enable = true;
  environment.sessionVariables.NIXOS_OZONE_WL = "1";

  # User Packages specific to this host
  users.users.sam.extraGroups = [ "docker" ];
  users.users.sam.packages = with pkgs; [
     fprintd
     cbmc
     kdePackages.konsole
     hugo
     remmina
     vscode-fhs
     kdePackages.dolphin
     kdePackages.krohnkite
     lynx
     conda
     catppuccin-sddm
     kdePackages.qtwayland
     zoom-us
     grok-build
     grok-bot
     git-lfs
  ];
  
  system.stateVersion = "23.11";
}
