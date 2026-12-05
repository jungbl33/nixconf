{
  config,
  lib,
  pkgs,
}:
let
  communityThemeIds = import ./community-inventory.nix;
  communityThemeIdsCsv = lib.concatStringsSep "," communityThemeIds;
  noctaliaPackage = config.programs.noctalia.package;
  noctaliaTemplateDirectory = "${noctaliaPackage}/share/noctalia/assets/templates";
  noctalia = lib.getExe noctaliaPackage;
  stateDirectory = "${config.xdg.stateHome}/noctalia";
  receiptPath = "${stateDirectory}/theme-apply-receipt.json";
  stagedReceiptPath = "${receiptPath}.next";

  communityCacheInspectorSource = ./community-cache-ready.py;
  communityCacheInspector = pkgs.writeText "community-cache-ready.py" (
    builtins.readFile communityCacheInspectorSource
  );
  communityCacheInspectorSha256 = builtins.hashFile "sha256" communityCacheInspectorSource;

  themeRuntimeScript = pkgs.writeText "theme-runtime.py" (builtins.readFile ./theme-runtime.py);

  batConfigPath = "${config.xdg.configHome}/bat/config";
  fastfetchConfigPath = "${config.xdg.configHome}/fastfetch/config.jsonc";

  publishThemeApplyReceipt = pkgs.writeShellApplication {
    name = "publish-noctalia-theme-apply-receipt";
    runtimeInputs = [
      pkgs.bash
      pkgs.coreutils
      pkgs.glib
      pkgs.python3
    ];
    text = ''
      default_state_home=${lib.escapeShellArg config.xdg.stateHome}
      state_home="''${XDG_STATE_HOME:-$default_state_home}"

      exec python3 ${lib.escapeShellArg themeRuntimeScript} publish-receipt \
        --state-dir "$state_home/noctalia" \
        --noctalia-bin ${lib.escapeShellArg noctalia} \
        --gtk-apply-script ${lib.escapeShellArg "${noctaliaTemplateDirectory}/gtk/apply.sh"} \
        --inspector-path ${lib.escapeShellArg communityCacheInspector} \
        --inspector-sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
        --community-ids ${lib.escapeShellArg communityThemeIdsCsv} \
        "$@"
    '';
  };

  # Community downloads are asynchronous in Noctalia 5.0. Its ready callback
  # can be deduplicated against the pre-download render, so wait until every
  # catalog file has matching cache metadata and bytes. Request an idempotent
  # apply whenever another selected ID or catalog content generation becomes
  # ready, so one bad download does not prevent already-ready templates from
  # being projected and a same-ID catalog update is not mistaken for old work.
  # This worker is independent from shell startup: its failure cannot prevent
  # Noctalia from running.
  applyCommunityThemes = pkgs.writeShellApplication {
    name = "apply-noctalia-community-themes";
    runtimeInputs = [
      pkgs.python3
    ];
    text = ''
      default_config_home=${lib.escapeShellArg config.xdg.configHome}
      default_state_home=${lib.escapeShellArg config.xdg.stateHome}
      config_home="''${XDG_CONFIG_HOME:-$default_config_home}"
      state_home="''${XDG_STATE_HOME:-$default_state_home}"

      exec python3 ${lib.escapeShellArg themeRuntimeScript} apply-community \
        --config-home "$config_home" \
        --state-dir "$state_home/noctalia" \
        --noctalia-bin ${lib.escapeShellArg noctalia} \
        --inspector-path ${lib.escapeShellArg communityCacheInspector} \
        --inspector-sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
        --community-ids ${lib.escapeShellArg communityThemeIdsCsv} \
        "$@"
    '';
  };
in
{
  inherit
    applyCommunityThemes
    batConfigPath
    communityCacheInspector
    communityThemeIds
    fastfetchConfigPath
    publishThemeApplyReceipt
    stagedReceiptPath
    ;
}
