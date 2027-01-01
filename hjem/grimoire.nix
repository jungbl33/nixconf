# Standalone Hjem environment for the shared club NixOS host `grimoire`.
# Composes the persona-neutral `hjem/base.nix` layer while omitting forwarded
# SSH agent plumbing, `grimoire-build` client wrappers, AI agent CLIs/policies,
# secret/auth tooling (1Password, gh, SSH signing), and watchman so shared-host
# boundaries stay intact under `Trusted: 0`.
{ hjemPackage }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  osc = lib.getExe pkgs.osc;
  standaloneProfile = "${config.xdg.state.directory}/hjem/standalone/current-profile";
  standaloneProfileBin = "${standaloneProfile}/bin";
  standaloneTerminfoDir = "${standaloneProfile}/share/terminfo";

  posixProfilePrelude = ''
    case ":$PATH:" in
      *:${lib.escapeShellArg standaloneProfileBin}:*) ;;
      *) export PATH=${lib.escapeShellArg standaloneProfileBin}"''${PATH:+:$PATH}" ;;
    esac
    case ":''${TERMINFO_DIRS-}:" in
      *:${lib.escapeShellArg standaloneTerminfoDir}:*) ;;
      *) export TERMINFO_DIRS=${lib.escapeShellArg standaloneTerminfoDir}:"''${TERMINFO_DIRS-}" ;;
    esac
    # Shared NixOS hosts we do not administer default programs.nano.defaultEditor
    # to true (exporting EDITOR=nano in /etc/set-environment). Override only that
    # system default while preserving explicit caller overrides such as EDITOR=vim.
    if [ "''${EDITOR-}" = "nano" ]; then
      export EDITOR="hx"
    fi
    if [ "''${VISUAL-}" = "nano" ]; then
      export VISUAL="hx"
    fi
  '';

  # Enable bidirectional OSC 52 clipboard in Helix through Ghostty over SSH.
  grimoireHelixConfig = (pkgs.formats.toml { }).generate "grimoire-helix-config.toml" (
    lib.recursiveUpdate (builtins.fromTOML (builtins.readFile ../home/apps/helix/config.toml)) {
      editor."clipboard-provider".custom = {
        yank = {
          command = osc;
          args = [ "paste" ];
        };
        paste = {
          command = osc;
          args = [ "copy" ];
        };
      };
    }
  );

  # Provide Zed Remote language/LSP settings without installing a GUI client.
  grimoireZedSettings = (pkgs.formats.json { }).generate "grimoire-zed-settings.json" (
    import ../home/apps/zed/base-settings.nix
  );
in
{
  imports = [ ./base.nix ];

  user = "jungblee";
  directory = "/home/jungblee";
  clobberFiles = false;

  packages = [
    hjemPackage
    pkgs.ghostty.terminfo
    pkgs.git
    pkgs.osc
  ];

  files = {
    ".profile".text = lib.mkBefore posixProfilePrelude;
    # Order 100 runs before base.nix's interactive guard (200) and exec-to-Nu
    # trampoline (900) so standalone packages and Ghostty terminfo are exposed
    # on PATH/TERMINFO_DIRS for both interactive Bash and Nushell sessions.
    ".bashrc".text = lib.mkOrder 100 posixProfilePrelude;
  };

  xdg.config.files = {
    "environment.d/20-hjem-standalone.conf".text = ''
      PATH="${standaloneProfileBin}:''${PATH}"
      TERMINFO_DIRS="${standaloneTerminfoDir}:''${TERMINFO_DIRS}"
    '';

    "git/config".text = lib.generators.toGitINI {
      user = {
        name = "jungblee";
        email = "jungblee@student.42gyeongsan.kr";
      };
    };

    "helix/config.toml".source = grimoireHelixConfig;

    # Local VCS ergonomics without 1Password SSH signing, push-main, gh, or
    # watchman on the shared host.
    "jj/conf.d/10-identity.toml".source = ../home/apps/jj-identity.toml;

    "nushell/env.nu".text = lib.mkBefore ''
      let _hjem_profile_bin = ${builtins.toJSON standaloneProfileBin}
      let _cur_path = ($env.PATH? | default [])
      if ($_hjem_profile_bin not-in $_cur_path) {
        $env.PATH = ($_cur_path | prepend $_hjem_profile_bin)
      }
      let _hjem_terminfo = ${builtins.toJSON standaloneTerminfoDir}
      let _cur_terminfo = ($env.TERMINFO_DIRS? | default "")
      if not ($":($_cur_terminfo):" | str contains $":($_hjem_terminfo):") {
        $env.TERMINFO_DIRS = $"($_hjem_terminfo):($_cur_terminfo)"
      }
      if ($env.EDITOR? == "nano") {
        $env.EDITOR = "hx"
      }
      if ($env.VISUAL? == "nano") {
        $env.VISUAL = "hx"
      }
    '';

    "zed/settings.json".source = grimoireZedSettings;
  };
}
