{
  config,
  lib,
  pkgs,
  ...
}:
let
  onePassword = lib.getExe pkgs._1password-cli;
  osc = lib.getExe pkgs.osc;
  hostSetupOnePassword = pkgs.writeShellApplication {
    name = "host-setup-onepassword";
    runtimeInputs = [
      pkgs._1password-cli
      pkgs.coreutils
      pkgs.jq
    ];
    runtimeEnv = {
      USER_NAME = config.user;
    };
    text = builtins.readFile ./host-setup-onepassword.sh;
  };

  # Helix's built-in termcode provider can write OSC 52 but cannot read it
  # (Helix #12816). `osc` names its subcommands from the terminal's viewpoint
  # (`osc paste` writes stdin to the terminal clipboard; `osc copy` reads it),
  # making Space-y and Space-p bidirectional through the local Ghostty session;
  # clipboard reads still require Ghostty approval.
  orionHelixConfig = (pkgs.formats.toml { }).generate "orion-helix-config.toml" (
    lib.recursiveUpdate (builtins.fromTOML (builtins.readFile ../../home/apps/helix/config.toml)) {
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
in
{
  xdg.config.files = {
    "helix/config.toml".source = orionHelixConfig;

    # `--env` makes the session available to following commands in the current
    # Nushell without exposing its token in shell history.
    "nushell/config.nu".text = lib.mkAfter ''
      def --env op-login [] {
        $env.OP_SESSION_my = (
          ${onePassword} signin --account my --raw
          | str trim
        )
      }
    '';
  };

  packages = [
    hostSetupOnePassword
    pkgs._1password-cli
    pkgs.osc
  ];
}
