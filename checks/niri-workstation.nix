{
  lib,
  neumann,
  pkgs,
  torvalds,
  turing,
}:
let
  workstations = {
    inherit
      neumann
      torvalds
      turing
      ;
  };

  findIndex =
    pred: list:
    let
      indexed = lib.imap0 (i: v: { inherit i v; }) list;
      matched = builtins.filter (entry: pred entry.v) indexed;
    in
    if matched == [ ] then null else (builtins.head matched).i;

  findLastIndex =
    pred: list:
    let
      indexed = lib.imap0 (i: v: { inherit i v; }) list;
      matched = builtins.filter (entry: pred entry.v) indexed;
    in
    if matched == [ ] then null else (lib.last matched).i;

  isPipRule =
    rule:
    let
      props = rule.match._props or { };
      pos = rule.default-floating-position._props or { };
    in
    (props.app-id or null) == "(firefox|zen)$"
    && (props.title or null) == "^(Picture-in-Picture|화면 속 화면)$"
    && (rule.open-floating or false)
    && !(rule.open-focused or true)
    && (pos.relative-to or null) == "bottom-right"
    && (pos.x or null) == 20
    && (pos.y or null) == 20
    && (rule.default-column-width.proportion or null) == 0.25
    && (rule.default-window-height.proportion or null) == 0.25
    && (rule.opacity or null) == 1.0;

  isLittleZenRule =
    rule:
    let
      props = rule.match._props or { };
    in
    (props.app-id or null) == "^zen$"
    && (props.title or null) == "(^|— )Little Zen$"
    && (rule.open-floating or false)
    && (rule.default-column-width.proportion or null) == 0.65
    && (rule.default-window-height.proportion or null) == 0.78;

  failures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        settings = host.config.home-manager.users.jungblee.wayland.windowManager.niri.settings;
        rules = settings.window-rule or [ ];
        binds = settings.binds or { };
        pipIdx = findIndex isPipRule rules;
        lastTranslucentIdx = findLastIndex (
          rule: builtins.hasAttr "opacity" rule && rule.opacity != 1.0
        ) rules;
        littleZenIdx = findIndex isLittleZenRule rules;
        modB = binds."Mod+B" or { };
        modShiftB = binds."Mod+Shift+B" or { };
        modBSpawn = modB.spawn or [ ];
        modShiftBSpawn = modShiftB.spawn or [ ];
      in
      lib.optional (pipIdx == null) "${name}:pip-window-rule-missing"
      ++ lib.optional (
        pipIdx != null && lastTranslucentIdx != null && pipIdx <= lastTranslucentIdx
      ) "${name}:pip-rule-must-follow-translucent-rules"
      ++ lib.optional (littleZenIdx == null) "${name}:little-zen-window-rule-missing"
      ++ lib.optional (
        !(
          builtins.length modBSpawn == 1
          &&
            modShiftBSpawn == [
              (builtins.head modBSpawn)
              "https://www.google.com/ai"
            ]
          && (modShiftB._props.repeat or true) == false
        )
      ) "${name}:little-zen-binding-invalid"
    ) workstations
  );
in
pkgs.runCommand "workstation-niri-rules-contract" { } ''
  ${
    if failures == [ ] then
      ""
    else
      throw "Workstation Niri rules contract failed: ${lib.concatStringsSep ", " failures}"
  }
  touch "$out"
''
