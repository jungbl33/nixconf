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
        zenPkg = findZenPackage host;
        libName = if zenPkg != null then (zenPkg.unwrapped.libName or null) else null;
      in
      lib.optional (zenPkg == null) "${name}:zen-package-missing-or-ambiguous"
      ++ lib.optional (
        zenPkg != null && (zenPkg.meta.mainProgram or null) != "zen"
      ) "${name}:zen-main-program-invalid"
      ++ lib.optional (
        zenPkg != null && libName != "zen-${zenPkg.version}"
      ) "${name}:zen-version-mismatches-unwrapped-libname"
      ++ lib.optional (
        zenPkg != null && torvaldsZen != null && zenPkg.outPath != torvaldsZen.outPath
      ) "${name}:zen-package-diverges-from-torvalds"
    ) workstations
  );
in
pkgs.runCommand "zen-browser-contract" { } ''
  ${
    if failures == [ ] then
      ""
    else
      throw "Zen browser contract failed: ${lib.concatStringsSep ", " failures}"
  }

  ${pkgs.python3}/bin/python3 - ${lib.escapeShellArg "${torvaldsZen}"} ${lib.escapeShellArg torvaldsZen.unwrapped.libName} <<'PY'
  import json
  import pathlib
  import re
  import sys

  zen_root = pathlib.Path(sys.argv[1])
  lib_dir = zen_root / "lib" / sys.argv[2]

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
      prefs[match.group(1)] = json.loads(json.loads(match.group(2)))

  expected_rule = {
      "firstPartyDomain": "discord.com",
      "overrides": "+WindowOuterSize",
  }
  for pref_name in (
      "privacy.baselineFingerprintingProtection.granularOverrides",
      "privacy.fingerprintingProtection.granularOverrides",
  ):
      assert pref_name in prefs, f"missing defaultPref for {pref_name}"
      assert isinstance(prefs[pref_name], list), f"{pref_name} must decode to a JSON array"
      assert expected_rule in prefs[pref_name], (
          f"{pref_name} missing expected Discord WindowOuterSize rule: {prefs[pref_name]!r}"
      )

  policies = json.loads((lib_dir / "distribution/policies.json").read_text(encoding="utf-8"))
  assert policies == {"policies": {}}, (
      f"unexpected enterprise policies would trigger org-managed UI banner: {policies!r}"
  )
  PY

  touch "$out"
''
