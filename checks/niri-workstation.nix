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

  # Niri searches string properties and applies the last matching value
  # independently for each setting. Match alternatives are disjunctive.
  effectiveRule =
    rules: window:
    let
      matches =
        condition:
        lib.all (
          key:
          let
            pattern = condition._props.${key};
            value = window.${key} or null;
          in
          if builtins.isString pattern then
            value != null && builtins.match ".*(${pattern}).*" value != null
          else
            value == pattern
        ) (builtins.attrNames (condition._props or { }));
      applies =
        rule:
        let
          alternatives = lib.toList (rule.match or [ ]);
          exclusions = lib.toList (rule.exclude or [ ]);
        in
        (alternatives == [ ] || lib.any matches alternatives) && !(lib.any matches exclusions);
    in
    lib.foldl' (result: rule: if applies rule then result // rule else result) { } rules;

  window = app-id: title: { inherit app-id title; };
  pipWindows = lib.attrsets.cartesianProduct {
    app-id = [
      "firefox"
      "org.mozilla.firefox"
      "zen"
    ];
    title = [
      "Picture-in-Picture"
      "화면 속 화면"
    ];
  };
  littleZenWindows = [
    (window "zen" "Little Zen")
    (window "zen" "Search — Little Zen")
  ];
  lucioleChooserWindows = [
    (window "dev.noctalia.luciole-chooser" "Open File")
    (window "dev.noctalia.luciole-chooser" "Save As")
    (window "dev.noctalia.luciole-chooser" "")
  ];
  ordinaryWindows = [
    (window "other" "Picture-in-Picture")
    (window "firefox-beta" "화면 속 화면")
    (window "firefox" "About Picture-in-Picture")
    (window "zen" "Picture-in-Picture settings")
    (window "zen" "About Little Zen")
    (window "zen" "Little Zen settings")
    (window "firefox" "Little Zen")
    (window "other.zen" "Search — Little Zen")
    (window "dev.noctalia.luciole" "Files")
    (window "other.dev.noctalia.luciole-chooser" "Open File")
    (window "dev.noctalia.luciole-chooser-preview" "Open File")
    (window "devXnoctalia.luciole-chooser" "Open File")
    (window "dev.noctaliaXluciole-chooser" "Open File")
  ];

  failures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        settings = host.config.home-manager.users.jungblee.wayland.windowManager.niri.settings;
        rules = settings.window-rule or [ ];
        binds = settings.binds or { };
        forWindow =
          w: is-active: is-floating:
          effectiveRule rules (w // { inherit is-active is-floating; });
        atOpen = w: forWindow w false false;
        checkWindows =
          windows: predicate: label:
          map (w: "${name}:${label} (${w.app-id}, ${w.title})") (builtins.filter (w: !(predicate w)) windows);
        pipMatches =
          w:
          let
            opening = atOpen w;
            opaque = active: ((forWindow w active true).opacity or null) == 1.0;
          in
          (opening.open-floating or false) && !(opening.open-focused or true) && opaque false && opaque true;
        modB = binds."Mod+B" or { };
        modShiftB = binds."Mod+Shift+B" or { };
        modBSpawn = modB.spawn or [ ];
        modShiftBSpawn = modShiftB.spawn or [ ];
      in
      checkWindows pipWindows pipMatches "pip-window-rule-invalid"
      ++ checkWindows littleZenWindows (w: (atOpen w).open-floating or false) "little-zen-not-floating"
      ++ checkWindows lucioleChooserWindows (
        w: (atOpen w).open-floating or false
      ) "luciole-chooser-not-floating"
      ++ checkWindows ordinaryWindows (
        w:
        let
          opening = atOpen w;
        in
        !(opening.open-floating or false) && (opening.open-focused or true)
      ) "unexpected-window-rule"
      ++ lib.optional (
        !(
          builtins.length modBSpawn == 1
          && builtins.length modShiftBSpawn == 2
          && builtins.head modShiftBSpawn == builtins.head modBSpawn
          && builtins.match "^https://[^/?#]+(/.*)?$" (builtins.elemAt modShiftBSpawn 1) != null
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
