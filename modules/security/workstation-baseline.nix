# Low-risk settings for machines Sam sits in front of (sam_main, framework13).
# Does not change SSH listen addresses, ports, openFirewall, password
# authentication, root login, or keyboard-interactive authentication.
# Those stay as modules/common sets them. Keyboard-interactive is
# covered by open PR #33, not here.
{ lib, ... }:
{
  # NixOS already defaults this to true. Pin it so a later module cannot
  # turn the firewall off with mkDefault. This file does not add or
  # remove allowed ports.
  networking.firewall.enable = lib.mkDefault true;

  # sshd's own default. A normal-priority true in some other module
  # would still win; mkDefault blocks an accidental mkDefault true.
  services.openssh.settings.X11Forwarding = lib.mkDefault false;

  # sam is in wheel via modules/common. Accounts outside wheel cannot sudo.
  security.sudo.execWheelOnly = lib.mkDefault true;

  # Ignore ICMP redirects. These hosts are not routers. SSH and
  # Tailscale do not use redirects.
  boot.kernel.sysctl = {
    "net.ipv4.conf.all.accept_redirects" = false;
    "net.ipv4.conf.default.accept_redirects" = false;
    "net.ipv4.conf.all.send_redirects" = false;
    "net.ipv4.conf.default.send_redirects" = false;
    "net.ipv6.conf.all.accept_redirects" = false;
    "net.ipv6.conf.default.accept_redirects" = false;
  };
}
