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

  findZenPackage =
    host:
    let
      matches = builtins.filter (
        pkg: (pkg.pname or null) == "zen-browser"
      ) host.config.home-manager.users.jungblee.home.packages;
    in
    if builtins.length matches == 1 then builtins.head matches else null;

  torvaldsZen = findZenPackage torvalds;

  failures = lib.concatLists (
    lib.mapAttrsToList (
      name: host:
      let
        sysCfg = host.config;
        home = sysCfg.home-manager.users.jungblee;
        zenPkg = findZenPackage host;
        libName = if zenPkg != null then (zenPkg.unwrapped.libName or null) else null;
        allowlist = sysCfg.environment.etc."1password/custom_allowed_browsers" or { };
        mime = home.xdg.mimeApps.defaultApplications or { };
        modBSpawn = (home.wayland.windowManager.niri.settings.binds."Mod+B" or { }).spawn or [ ];
      in
      lib.optional (zenPkg == null) "${name}:zen-package-missing-or-ambiguous"
      ++ lib.optional (
        zenPkg != null && (zenPkg.meta.mainProgram or null) != "zen"
      ) "${name}:zen-main-program-invalid"
      ++ lib.optional (
        zenPkg != null && libName != "zen-${zenPkg.version}"
      ) "${name}:zen-version-mismatches-unwrapped-libname"
      ++ lib.optional (
        zenPkg != null && (zenPkg.unwrapped.version or null) != (zenPkg.unwrapped.firefoxVersion or null)
      ) "${name}:zen-unwrapped-version-mismatches-firefox-abi"
      ++ lib.optional (
        zenPkg != null && torvaldsZen != null && zenPkg.outPath != torvaldsZen.outPath
      ) "${name}:zen-package-diverges-from-torvalds"
      ++ lib.optional (
        (allowlist.text or null) != "zen\n" || (allowlist.mode or null) != "0644"
      ) "${name}:zen-1password-allowlist-invalid"
      ++ lib.optional (
        (mime."text/html" or null) != [ "zen.desktop" ]
        || (mime."x-scheme-handler/http" or null) != [ "zen.desktop" ]
        || (mime."x-scheme-handler/https" or null) != [ "zen.desktop" ]
      ) "${name}:zen-mime-defaults-invalid"
      ++ lib.optional (
        zenPkg != null && modBSpawn != [ (lib.getExe' zenPkg "zen") ]
      ) "${name}:zen-mod-b-binding-invalid"
    ) workstations
  );
in
if failures != [ ] then
  throw "Zen browser contract failed: ${lib.concatStringsSep ", " failures}"
else
  pkgs.runCommand "zen-browser-contract" { } ''
    ${pkgs.python3}/bin/python3 - ${lib.escapeShellArg "${torvaldsZen}"} ${lib.escapeShellArg torvaldsZen.unwrapped.libName} <<'PY'
    import json
    import pathlib
    import re
    import sys

    zen_root = pathlib.Path(sys.argv[1])
    lib_dir = zen_root / "lib" / sys.argv[2]

    assert (zen_root / "bin/zen").is_file(), f"missing launcher binary: {zen_root / 'bin/zen'}"
    assert (zen_root / "share/applications/zen.desktop").is_file(), (
        f"missing desktop entry: {zen_root / 'share/applications/zen.desktop'}"
    )

    autoconfig = (lib_dir / "defaults/pref/autoconfig.js").read_text(encoding="utf-8")
    assert 'pref("general.config.filename", "mozilla.cfg");' in autoconfig, (
        f"autoconfig.js missing mozilla.cfg loader:\n{autoconfig}"
    )
    assert 'pref("general.config.obscure_value", 0);' in autoconfig, (
        f"autoconfig.js missing unobscured flag:\n{autoconfig}"
    )

    mozilla_cfg = (lib_dir / "mozilla.cfg").read_text(encoding="utf-8")
    # Firefox AutoConfig skips the first line as a required comment.
    assert mozilla_cfg.startswith("//"), "mozilla.cfg must start with a comment line"

    prefs = {}
    for match in re.finditer(
        r'^defaultPref\("([^"]+)",\s*("(?:\\.|[^"\\])*")\);\s*$',
        mozilla_cfg,
        re.MULTILINE,
    ):
        prefs[match.group(1)] = json.loads(match.group(2))

    expected_rule = {
        "firstPartyDomain": "discord.com",
        "overrides": "+WindowOuterSize",
    }
    for pref_name in (
        "privacy.baselineFingerprintingProtection.granularOverrides",
        "privacy.fingerprintingProtection.granularOverrides",
    ):
        assert pref_name in prefs, f"missing defaultPref for {pref_name}"
        parsed_overrides = json.loads(prefs[pref_name])
        assert isinstance(parsed_overrides, list), f"{pref_name} must decode to a JSON array"
        assert expected_rule in parsed_overrides, (
            f"{pref_name} missing expected Discord WindowOuterSize rule: {parsed_overrides!r}"
        )

    policies_path = lib_dir / "distribution/policies.json"
    if policies_path.exists():
        policies = json.loads(policies_path.read_text(encoding="utf-8"))
        assert policies == {"policies": {}}, (
            f"unexpected enterprise policies would trigger org-managed UI banner: {policies!r}"
        )
    PY

    touch "$out"
  ''
