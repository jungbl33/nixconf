{
  codexPackage,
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

  # The package and daemon trust form one concrete user capability. Preserve
  # the upstream input graph so this output matches the published Cachix path.
  nix.settings = {
    extra-substituters = [ "https://codex-cli.cachix.org" ];
    extra-trusted-public-keys = [
      "codex-cli.cachix.org-1:1Br3H1hHoRYG22n//cGKJOk3cQXgYobUel6O8DgSing="
    ];
  };

  # Zed와 에이전트가 내려받은 일반 Linux 실행 파일은
  # 실제 실행 호스트에서도 동작해야 한다.
  programs.nix-ld.enable = true;

  home-manager.users.jungblee = {
    imports = [ ./home ];
    home = {
      username = "jungblee";
      homeDirectory = "/home/jungblee";
      stateVersion = homeStateVersion;
      packages = [ codexPackage ];
    };
  };
}
