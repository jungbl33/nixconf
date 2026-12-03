{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  homeManagerModule,
  homeStateVersion,
}:
{ pkgs, ... }:
{
  imports = [ homeManagerModule ];

  # This concrete capsule keeps the system identity and its shared Home
  # environment atomic without introducing a generic user registry or DSL.
  users.users.jungblee = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    shell = pkgs.bash;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIObyLWrqdxvh8RNxAzKdwvcndApAK3Tu9KtQhcVvkgyk"
    ];
  };

  # The named operator may supply reviewed cache URLs/keys to nh's first
  # build, before activation. This grants Nix administrator authority to
  # every process running as this user, including agents.
  nix.settings.trusted-users = [ "jungblee" ];

  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  home-manager.users.jungblee = {
    imports = [ ../../home/common.nix ];
    home = {
      username = "jungblee";
      homeDirectory = "/home/jungblee";
      stateVersion = homeStateVersion;
      packages = [
        codexPackage
        antigravityPackage
        claudeCodePackage
      ];
    };
  };
}
