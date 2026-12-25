# NVIDIA NOCA operator-host prerequisites. Default off.
# Enable on a workstation that should run the `noca` CLI. This module
# installs the CLI and the Linux tools NOCA looks up, and it does not
# start the gateway, router, or a target VM, open firewall ports, or
# store model API keys.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.noca;
  dockerCli = "${config.virtualisation.docker.package}/bin/docker";
in
{
  options.services.noca = {
    enable = lib.mkEnableOption "NVIDIA NOCA operator-host CLI and prerequisites";

    user = lib.mkOption {
      type = lib.types.str;
      default = "sam";
      description = "Operator account added to the docker and kvm groups.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.noca;
      defaultText = lib.literalExpression "pkgs.noca";
      description = "NOCA CLI package.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = builtins.hasAttr cfg.user config.users.users;
        message = "services.noca.user must name an existing user.";
      }
    ];

    virtualisation.docker.enable = lib.mkDefault true;

    users.users.${cfg.user}.extraGroups = [
      "docker"
      "kvm"
    ];

    environment.systemPackages = [
      cfg.package
      pkgs.cosign
      pkgs.lsof
      pkgs.curl
      pkgs.gnutar
      pkgs.coreutils
    ];

    environment.sessionVariables = {
      DOCKER_HOST = "unix:///var/run/docker.sock";
      NOCA_COSIGN_BIN = "${pkgs.cosign}/bin/cosign";
    };

    # NOCA resolves docker, cosign, and lsof from these paths only.
    # NixOS does not put those binaries in /usr/bin.
    # tmpfiles L+ does not remove these links if the module is later disabled.
    systemd.tmpfiles.rules = [
      "L+ /usr/bin/docker - - - - ${dockerCli}"
      "L+ /usr/bin/cosign - - - - ${pkgs.cosign}/bin/cosign"
      "L+ /usr/bin/lsof - - - - ${pkgs.lsof}/bin/lsof"
    ];

    # Linux credential store default is Secret Service. Unlock it with
    # the desktop login. The systemd backend remains a runtime choice.
    programs.dconf.enable = true;
    services.gnome.gnome-keyring.enable = true;
    security.pam.services.login.enableGnomeKeyring = true;
    security.pam.services.sddm.enableGnomeKeyring =
      lib.mkIf config.services.displayManager.sddm.enable true;
  };
}
