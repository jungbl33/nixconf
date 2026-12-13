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

  matchProps = rule: map (m: m._props or { }) (lib.toList (rule.match or [ ]));
  isPipRule =
    r:
    (r.open-floating or false)
    && !(r.open-focused or true)
    && (r.opacity or null) == 1.0
    && builtins.any (
      m: (m.app-id or null) == "(firefox|zen)$" && (m.title or null) == "^(Picture-in-Picture|화면 속 화면)$"
    ) (matchProps r);

  failures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        settings = host.config.home-manager.users.jungblee.wayland.windowManager.niri.settings;
        rules = settings.window-rule or [ ];
        binds = settings.binds or { };
        indexed = lib.imap0 (i: rule: { inherit i rule; }) rules;
        pipIndices = map (x: x.i) (builtins.filter (x: isPipRule x.rule) indexed);
        lastPipIdx = if pipIndices == [ ] then -1 else lib.last pipIndices;
        # Keep the PiP opacity=1.0 rule after any generic opacity rule so PiP never fades.
        laterOpacityOverride =
          lastPipIdx >= 0
          && builtins.any (
            x:
            x.i > lastPipIdx
            && (x.rule ? opacity)
            && (x.rule.opacity != 1.0)
            && !(builtins.any (m: (m ? app-id) || (m ? title)) (matchProps x.rule))
          ) indexed;
        hasRule = pred: builtins.any pred rules;
        littleZenRuleOk = hasRule (
          r:
          (r.open-floating or false)
          && builtins.any (m: (m.app-id or null) == "^zen$" && lib.hasInfix "Little Zen" (m.title or "")) (
            matchProps r
          )
        );
        lucioleChooserRuleOk = hasRule (
          r:
          (r.open-floating or false)
          && builtins.any (m: (m.app-id or null) == "^dev\\.noctalia\\.luciole-chooser$") (matchProps r)
        );
        modBSpawn = (binds."Mod+B" or { }).spawn or [ ];
        modShiftB = binds."Mod+Shift+B" or { };
        modShiftBSpawn = modShiftB.spawn or [ ];
        littleZenBindOk =
          builtins.length modBSpawn == 1
          && builtins.length modShiftBSpawn == 2
          && builtins.head modShiftBSpawn == builtins.head modBSpawn
          && builtins.match "^https://[^/?#]+(/.*)?$" (builtins.elemAt modShiftBSpawn 1) != null
          && (modShiftB._props.repeat or true) == false;
      in
      lib.optional (lastPipIdx < 0) "${name}:pip-rule-missing"
      ++ lib.optional laterOpacityOverride "${name}:pip-opacity-overridden-by-later-rule"
      ++ lib.optional (!littleZenRuleOk) "${name}:little-zen-rule-missing"
      ++ lib.optional (!lucioleChooserRuleOk) "${name}:luciole-chooser-rule-missing"
      ++ lib.optional (!littleZenBindOk) "${name}:little-zen-binding-invalid"
    ) workstations
  );
in
if failures != [ ] then
  throw "Workstation Niri rules contract failed: ${lib.concatStringsSep ", " failures}"
else
  pkgs.runCommand "workstation-niri-rules-contract" { } ''
    touch "$out"
  ''
