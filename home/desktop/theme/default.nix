{
  config,
  lib,
  pkgs,
  ...
}:
let
  communityThemeIds = import ./community-inventory.nix;
  noctaliaPackage = config.programs.noctalia.package;
  noctaliaTemplateDirectory = "${noctaliaPackage}/share/noctalia/assets/templates";
  noctalia = lib.getExe noctaliaPackage;

  # Noctalia also writes GSettings asynchronously while resolving a theme.
  # Query the mode only when this terminal hook runs, after every local leaf
  # has rendered, so an earlier wallpaper transition cannot reapply stale mode.
  # The full GTK hook keeps GTK4/libadwaita on its native Adwaita structure,
  # while selecting the matching adw-gtk3 variant for legacy GTK3 clients.
  syncGtkAppearance = pkgs.writeShellScript "sync-noctalia-gtk-appearance" ''
    set -eu

    mode="$(${noctalia} msg theme-mode-get)"
    case "$mode" in
      dark|light) ;;
      *)
        echo "Noctalia returned an invalid resolved theme mode: $mode" >&2
        exit 1
        ;;
    esac

    export PATH=${lib.makeBinPath [ pkgs.glib ]}:$PATH
    exec ${lib.getExe pkgs.bash} ${lib.escapeShellArg "${noctaliaTemplateDirectory}/gtk/apply.sh"} \
      "$mode"
  '';

  noctaliaStateDirectory = "${config.xdg.stateHome}/noctalia";
  communityCacheDirectory = "${noctaliaStateDirectory}/community-templates";
  communityCacheInspectorSource = ./community-cache-ready.py;
  communityCacheInspector = pkgs.writeText "community-cache-ready.py" (
    builtins.readFile communityCacheInspectorSource
  );
  communityCacheInspectorSha256 = builtins.hashFile "sha256" communityCacheInspectorSource;
  themeApplyReceiptPath = "${noctaliaStateDirectory}/theme-apply-receipt.json";
  stagedThemeApplyReceiptPath = "${themeApplyReceiptPath}.next";
  themeBootstrapStatusPath = "${noctaliaStateDirectory}/theme-bootstrap-status.json";
  publishThemeApplyReceipt = pkgs.writeShellScript "publish-noctalia-theme-apply-receipt" ''
    set -eu

    staged=${lib.escapeShellArg stagedThemeApplyReceiptPath}
    final=${lib.escapeShellArg themeApplyReceiptPath}
    status=${lib.escapeShellArg themeBootstrapStatusPath}
    publish="$(${lib.getExe' pkgs.coreutils "mktemp"} "$final.nixconf-publish.XXXXXX")"
    cleanup() {
      ${lib.getExe' pkgs.coreutils "rm"} -f -- "$publish"
    }
    trap cleanup EXIT

    frontier="$(${lib.getExe pkgs.python3} ${lib.escapeShellArg communityCacheInspector} \
      --frontier \
      ${lib.escapeShellArg communityCacheDirectory} \
      ${lib.escapeShellArgs communityThemeIds})"
    frontier_json="$(${lib.getExe' pkgs.coreutils "printf"} '%s' "$frontier" \
      | ${lib.getExe pkgs.jq} -Rsc 'split("\n") | map(select(length > 0)) | sort')"

    ${lib.getExe pkgs.jq} \
      --argjson frontier "$frontier_json" \
      --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
      '. + { frontier: $frontier, inspector_sha256: $inspector_sha256 }' \
      "$staged" > "$publish"
    ${lib.getExe pkgs.jq} -e '
      (.schema == 1)
      and (.frontier | type == "array")
      and (.frontier == (.frontier | sort | unique))
      and (all(.frontier[]; type == "string" and test("^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")))
      and (.inspector_sha256 | test("^[0-9a-f]{64}$"))
    ' "$publish" >/dev/null

    # This is the final local-template hook. Do not race Noctalia's wallpaper
    # transition with a per-GTK-leaf mode snapshot; sync the current resolved
    # mode only after GTK3 and GTK4 palette leaves are both rendered.
    ${lib.escapeShellArg (toString syncGtkAppearance)}

    ${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$publish" "$final"
    ${lib.getExe' pkgs.coreutils "rm"} -f -- "$staged"

    # Once startup has proven that every selected generation crossed a full
    # request-to-terminal boundary, keep that proof correlated with later
    # normal palette receipts while the exact cache frontier is unchanged.
    # A changed frontier deliberately leaves the status stale/UNPROVEN.
    if [ ! -L "$status" ] && [ -f "$status" ] \
      && ${lib.getExe pkgs.jq} -e \
        --arg inspector_sha256 ${lib.escapeShellArg communityCacheInspectorSha256} \
        --argjson frontier "$frontier_json" '
          (.schema == 1)
          and (.inspector_sha256 == $inspector_sha256)
          and (.receipt_sha256 | type == "string" and test("^[0-9a-f]{64}$"))
          and (.frontier | type == "array")
          and (.frontier == (.frontier | sort | unique))
          and (all(.frontier[]; type == "string" and test("^[A-Za-z0-9_.-]+:[0-9a-f]{64}$")))
          and (.frontier == $frontier)
        ' "$status" >/dev/null 2>&1; then
      status_publish="$(${lib.getExe' pkgs.coreutils "mktemp"} "$status.nixconf-publish.XXXXXX")"
      receipt_sha256="$(${lib.getExe' pkgs.coreutils "sha256sum"} "$final" | ${lib.getExe' pkgs.coreutils "cut"} -d ' ' -f 1)"
      ${lib.getExe pkgs.jq} --arg receipt_sha256 "$receipt_sha256" \
        '.receipt_sha256 = $receipt_sha256' "$status" > "$status_publish"
      ${lib.getExe' pkgs.coreutils "mv"} -f -T -- "$status_publish" "$status"
    fi
    trap - EXIT
  '';

  normalizeHomeFileTarget =
    target:
    let
      absolute = if lib.hasPrefix "/" target then target else "${config.home.homeDirectory}/${target}";
      components = lib.splitString "/" absolute;
      normalized = lib.foldl' (
        stack: component:
        if component == "" || component == "." then
          stack
        else if component == ".." then
          if stack == [ ] then [ ] else lib.init stack
        else
          stack ++ [ component ]
      ) [ ] components;
    in
    "/${lib.concatStringsSep "/" normalized}";
  pathsOverlap =
    left: right: left == right || lib.hasPrefix "${left}/" right || lib.hasPrefix "${right}/" left;
  homeFileOverlaps =
    target:
    lib.any (file: file.enable && pathsOverlap target (normalizeHomeFileTarget file.target)) (
      builtins.attrValues config.home.file
    );
  mutableCommunityRoots = [
    "${config.xdg.configHome}/bat/config"
    "${config.xdg.configHome}/fastfetch/config.jsonc"
    "${config.xdg.configHome}/lazygit/config.yml"
    "${config.xdg.configHome}/yazi/theme.toml"
  ];
in
{
  programs.noctalia.settings = {
    shell.greeter_sync.auto_sync = true;
    # Home Manager supplies reviewed template defaults. Noctalia remains the
    # runtime owner of its app-managed settings and may override these defaults
    # through the Templates UI.
    theme.templates = {
      enable_builtin_templates = false;
      builtin_ids = [ ];
      # Noctalia has no wildcard. This reviewed inventory follows every
      # compatible consumer installed by the role while excluding templates
      # whose mutable roots or prerequisites are not yet under contract.
      enable_community_templates = true;
      community_ids = communityThemeIds;
      user = {
        nix_apply_receipt = {
          enabled = true;
          input_path = ./apply-receipt.json;
          output_path = stagedThemeApplyReceiptPath;
          post_hook = toString publishThemeApplyReceipt;
          # Community templates run before the user-template batch. Within that
          # batch this receipt publishes last, after every projection and hook.
          index = 1100;
        };
      };
    };
  };

  # Keep mutable-hook prerequisites and the GTK3 theme selected by the final
  # GTK appearance hook in the graphical user profile.
  home.packages = [
    pkgs.adw-gtk3
    pkgs.glib
    pkgs.jq
  ];

  # Runtime evidence must use the same immutable inspector that the activated
  # session bootstrap embeds, never the mutable repository checkout.
  xdg.configFile."nixconf/community-cache-ready.py".source = communityCacheInspector;

  assertions = [
    {
      assertion = config.programs.btop.enable && config.programs.helix.enable;
      message = "Jungblee's workstation theme requires Btop and Helix from the shared Home environment.";
    }
    {
      assertion =
        config.programs.bat.enable
        && config.programs.fastfetch.enable
        && config.programs.lazygit.enable
        && config.programs.obsidian.enable
        && config.programs.vesktop.enable
        && config.programs.yazi.enable
        && config.programs.zed-editor.enable;
      message = "Noctalia community themes require every declared workstation consumer.";
    }
    {
      assertion =
        config.programs.bat.config == { }
        && !config.programs.ghostty.installBatSyntax
        && config.programs.fastfetch.settings == { }
        && config.programs.lazygit.settings == { }
        && config.programs.yazi.theme == { }
        && lib.all (target: !homeFileOverlaps target) mutableCommunityRoots;
      message = "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots.";
    }
    {
      assertion = config.programs.starship.settings == { } && config.programs.starship.presets == [ ];
      message = "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty.";
    }
  ];
}
