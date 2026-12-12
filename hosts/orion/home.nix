{
  config,
  lib,
  pkgs,
  ...
}:
let
  onePassword = lib.getExe pkgs._1password-cli;
  osc = lib.getExe pkgs.osc;
  python = lib.getExe pkgs.python3;
  api42Script = "${config.home.homeDirectory}/Projects/42api/coalition_circles.py";
  hostSetupOnePassword = pkgs.writeShellApplication {
    name = "host-setup-onepassword";
    runtimeInputs = [
      pkgs._1password-cli
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      USER_NAME = config.home.username;
    };
    text = builtins.readFile ./host-setup-onepassword.sh;
  };
in
{
  # Orion has no dynamic theme provider, so Home Manager owns the complete
  # static Starship configuration for this host.
  programs.starship.settings = import ../../home/prompt-policy.nix {
    inherit lib pkgs;
  };

  # Orion provides Zed's remote settings without installing a graphical
  # client. Workstation clients install and manage their remote server.
  programs.zed-editor.package = null;

  # Keep account authentication separate from the project that consumes its
  # secrets. `--env` makes the session available to following commands in the
  # current Nushell without exposing its token in shell history.
  programs.nushell.extraConfig = lib.mkAfter ''
    def --env op-login [] {
      $env.OP_SESSION_my = (
        ${onePassword} signin --account my --raw
        | str trim
      )
    }

    def api42 [...args] {
      with-env {
        FT_CLIENT_ID: "op://Personal/Winter/username"
        FT_CLIENT_SECRET: "op://Personal/Winter/credential"
      } {
        ${onePassword} run --account my -- ${python} "${api42Script}" ...$args
      }
    }
  '';

  # Helix's built-in termcode provider can write OSC 52 but cannot read it
  # (Helix #12816). `osc` names its subcommands from the terminal's viewpoint
  # (`osc paste` writes stdin to the terminal clipboard; `osc copy` reads it),
  # making Space-y and Space-p bidirectional through the local Ghostty session;
  # clipboard reads still require Ghostty approval.
  programs.helix.settings.editor."clipboard-provider".custom = {
    yank = {
      command = osc;
      args = [ "paste" ];
    };
    paste = {
      command = osc;
      args = [ "copy" ];
    };
  };

  # Exo remains a writable checkout. Nix supplies its host-side build tools;
  # mise installs the language versions declared by Exo itself. npm continues
  # to own the optional Obsidian Headless CLI.
  home = {
    packages = [
      hostSetupOnePassword
      pkgs._1password-cli
      pkgs.gcc
      pkgs.gnumake
      pkgs.mise
      pkgs.nodejs_22
      pkgs.osc
      pkgs.pkg-config
    ];
    sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];
  };
}
