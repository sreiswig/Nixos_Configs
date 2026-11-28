{ pkgs, lib, ... }:

{
  # Bootloader.
  boot.loader.systemd-boot.enable = lib.mkDefault true;
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  # Networking
  networking.networkmanager.enable = lib.mkDefault true;

  # Time & Locale
  time.timeZone = "America/Chicago";
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_US.UTF-8";
    LC_IDENTIFICATION = "en_US.UTF-8";
    LC_MEASUREMENT = "en_US.UTF-8";
    LC_MONETARY = "en_US.UTF-8";
    LC_NAME = "en_US.UTF-8";
    LC_NUMERIC = "en_US.UTF-8";
    LC_PAPER = "en_US.UTF-8";
    LC_TELEPHONE = "en_US.UTF-8";
    LC_TIME = "en_US.UTF-8";
  };

  # Sound
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # Bluetooth
  hardware.bluetooth.enable = true;
  hardware.bluetooth.powerOnBoot = true;

  # Nix Settings
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nixpkgs.config.allowUnfree = true;

  # Weekly store maintenance. Do not use nix-collect-garbage
  # --delete-older-than: that deletes system generations by age, including
  # the last rollback target on a host that is rebuilt rarely.
  # nh clean keeps the newest 5 generations and anything younger than 14d.
  # nix.gc.automatic must stay off or nh refuses to enable clean.
  nix.gc.automatic = lib.mkForce false;
  programs.nh = {
    enable = true;
    clean = {
      enable = true;
      dates = "weekly";
      extraArgs = "--keep 5 --keep-since 14d";
    };
  };
  systemd.services.nh-clean.postStart = lib.mkDefault ''
    /nix/var/nix/profiles/system/bin/switch-to-configuration boot
  '';
  systemd.timers.nh-clean.timerConfig.RandomizedDelaySec = lib.mkDefault "45min";
  # Optimise is a timer, not auto-optimise-store on every build.
  nix.optimise = {
    automatic = lib.mkDefault true;
    dates = lib.mkDefault "weekly";
    randomizedDelaySec = lib.mkDefault "45min";
  };

  # Common Environment
  environment.variables.EDITOR = "nvim";
  environment.variables.VAULT_ADDR = "https://aiserver.tail93ec7d.ts.net/vault";

  # Common Services
  services.tailscale.enable = lib.mkDefault true;
  services.openssh = {
    enable = lib.mkDefault true;
    settings.PasswordAuthentication = lib.mkDefault false;
    # NixOS defaults this to true. With UsePAM, keyboard-interactive still
    # prompts for a password when PasswordAuthentication is false.
    settings.KbdInteractiveAuthentication = lib.mkDefault false;
    settings.PermitRootLogin = lib.mkDefault "no";
  };
  
  environment.systemPackages = with pkgs; [
    git
    gnumake
    btop
    ripgrep
    wget
    curl
    fastfetch
    zoxide
    eza
    lazygit
    lazydocker
    lazyssh
    direnv
    nix-direnv
    nh # Nice to have for flake management
    yazi
    zellij
    vault
    gh
    antigravity-cli
    grok-cli
    opencode
    devenv
    attic-client
  ];

  # Basic User (Sam)
  users.users.sam = {
    isNormalUser = true;
    description = "Sam";
    extraGroups = [ "networkmanager" "wheel" ];
    shell = pkgs.bash; # Default to bash, can be changed
  };
}
