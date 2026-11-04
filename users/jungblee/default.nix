{
  codexPackage,
  antigravityPackage,
  claudeCodePackage,
  homeManagerModule ? null,
  hjemModule ? null,
  homeStateVersion ? null,
  t3StateRel ? ".t3",
}:
{
  lib,
  pkgs,
  ...
}:
let
  hostSetupAi = pkgs.writeShellApplication {
    name = "host-setup-ai";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      CLAUDE_BIN = lib.getExe claudeCodePackage;
      CODEX_BIN = lib.getExe codexPackage;
      DEFAULT_ANTIGRAVITY_BIN = lib.getExe antigravityPackage;
      T3_STATE_REL = t3StateRel;
      USER_NAME = "jungblee";
    };
    text = builtins.readFile ./host-setup-ai.sh;
  };
  useHomeManager = homeManagerModule != null;
  useHjem = hjemModule != null;
in
assert lib.assertMsg (
  useHomeManager != useHjem
) "users/jungblee requires exactly one of homeManagerModule or hjemModule.";
assert lib.assertMsg (
  !useHomeManager || homeStateVersion != null
) "users/jungblee requires homeStateVersion when using Home Manager.";
{
  imports = lib.optional useHomeManager homeManagerModule ++ lib.optional useHjem hjemModule;

  # This concrete capsule keeps the system identity and its shared user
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
}
// lib.optionalAttrs useHomeManager {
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
        hostSetupAi
      ];
    };
  };
}
// lib.optionalAttrs useHjem {
  # NixOS defaults programs.nano.defaultEditor = true, which exports
  # EDITOR=nano in /etc/set-environment before Hjem's default-only shell
  # loader runs. Disable nano's global default so Hjem's per-user EDITOR=hx
  # takes effect while preserving explicit caller overrides (EDITOR=vim ...).
  programs.nano.defaultEditor = lib.mkDefault false;

  hjem.users.jungblee = {
    imports = [ ../../hjem/jungblee.nix ];
    packages = [
      codexPackage
      antigravityPackage
      claudeCodePackage
      hostSetupAi
    ];
  };
}
