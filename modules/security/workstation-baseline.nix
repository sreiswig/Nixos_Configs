# Low-risk settings for machines Sam sits in front of (sam_main, framework13).
# Does not change SSH listen addresses, ports, openFirewall, password
# authentication, root login, or keyboard-interactive authentication.
# Those stay as modules/common sets them. Keyboard-interactive is
# covered by open PR #33, not here.
{ config, lib, ... }:
{
  # NixOS already defaults this to true. Pin it so a later module cannot
  # turn the firewall off with mkDefault. This file does not add or
  # remove allowed ports. The assertion below fails the eval if a
  # higher-priority value turns the firewall off.
  networking.firewall.enable = lib.mkDefault true;

  # sshd's own default. A normal-priority true in some other module
  # would still win; mkDefault blocks an accidental mkDefault true.
  services.openssh.settings.X11Forwarding = lib.mkDefault false;

  # sam is in wheel via modules/common. Accounts outside wheel cannot sudo.
  # The assertion fails the build if wheel is dropped, instead of
  # bricking sudo on the next switch.
  security.sudo.execWheelOnly = lib.mkDefault true;

  # Ignore ICMP redirects. These hosts are not routers. SSH and
  # Tailscale do not use redirects. mkDefault so a host can override
  # one key without an eval conflict.
  boot.kernel.sysctl = {
    "net.ipv4.conf.all.accept_redirects" = lib.mkDefault false;
    "net.ipv4.conf.default.accept_redirects" = lib.mkDefault false;
    "net.ipv4.conf.all.send_redirects" = lib.mkDefault false;
    "net.ipv4.conf.default.send_redirects" = lib.mkDefault false;
    "net.ipv6.conf.all.accept_redirects" = lib.mkDefault false;
    "net.ipv6.conf.default.accept_redirects" = lib.mkDefault false;
  };

  assertions = [
    {
      assertion = config.networking.firewall.enable;
      message = "workstation-baseline: firewall must stay enabled";
    }
    {
      assertion = lib.elem "wheel" config.users.users.sam.extraGroups;
      message = "workstation-baseline: sam must stay in wheel (execWheelOnly would lock sudo out)";
    }
  ];
}
