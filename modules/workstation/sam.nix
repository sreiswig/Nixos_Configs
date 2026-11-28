# Packages installed for sam on both workstations (sam_main and framework13).
# Host files keep packages that exist on only one of those machines.
# Other hosts do not import this module.
{ pkgs, ... }:
{
  users.users.sam.packages = with pkgs; [
    fprintd
    git-lfs
    grok-bot
    grok-build
    hugo
    kdePackages.krohnkite
    remmina
    vscode-fhs
  ];
}
