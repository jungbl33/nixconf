{
  codexPackage,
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

  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  # The agent packages come from Numtide's independently pinned unstable
  # graph. Keep its cache trust explicit rather than accepting flake config.
  nix.settings = {
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };

  home-manager.users.jungblee = {
    imports = [ ./home ];
    home = {
      username = "jungblee";
      homeDirectory = "/home/jungblee";
      stateVersion = homeStateVersion;
      packages = [
        codexPackage
        claudeCodePackage
      ];
    };
  };
}
