{ pkgs, ... }:
{
  # One host-local selection owns the course applications and their OS access.
  home-manager.users.jungblee.home.packages = [ pkgs.cisco-packet-tracer_9 ];

  # The native module supplies the GUI, matching kernel modules and device
  # permissions. Keep its hardening, networking and extension-pack defaults.
  virtualisation.virtualbox.host.enable = true;
  users.users.jungblee.extraGroups = [ "vboxusers" ];
}
