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
    ${pkgs.nodejs-slim}/bin/node - ${lib.escapeShellArg "${torvaldsZen}"} ${lib.escapeShellArg torvaldsZen.unwrapped.libName} <<'JS'
    const assert = require("node:assert/strict");
    const fs = require("node:fs");
    const { join } = require("node:path");
    const { isDeepStrictEqual } = require("node:util");
    const vm = require("node:vm");
    const [root, libName] = process.argv.slice(2);
    const libDir = join(root, "lib", libName);

    for (const path of ["bin/zen", "share/applications/zen.desktop"]) {
      assert(fs.statSync(join(root, path)).isFile(), path);
    }

    // Let the JS parser handle comments, escapes and line breaks. Record
    // the last declaration for each key in the generated preference files.
    function preferences(file, method) {
      const filename = join(libDir, file);
      const source = fs.readFileSync(filename, "utf8");
      if (file === "mozilla.cfg") {
        assert(source.startsWith("//"), "mozilla.cfg must start with a comment line");
      }
      const prefs = new Map();
      vm.runInNewContext(source, {
        [method](key, value) { prefs.set(key, value); }
      }, { filename, timeout: 1000 });
      return prefs;
    }

    const loader = preferences("defaults/pref/autoconfig.js", "pref");
    assert.equal(loader.get("general.config.filename"), "mozilla.cfg");
    assert.equal(loader.get("general.config.obscure_value"), 0);

    const prefs = preferences("mozilla.cfg", "defaultPref");
    const expectedRule = { firstPartyDomain: "discord.com", overrides: "+WindowOuterSize" };
    for (const name of [
      "privacy.baselineFingerprintingProtection.granularOverrides",
      "privacy.fingerprintingProtection.granularOverrides",
    ]) {
      assert(prefs.has(name), "missing defaultPref for " + name);
      const rules = JSON.parse(prefs.get(name));
      assert(Array.isArray(rules) && rules.some(rule => isDeepStrictEqual(rule, expectedRule)),
        name + " missing Discord WindowOuterSize override");
    }

    const policies = join(libDir, "distribution/policies.json");
    if (fs.existsSync(policies)) {
      assert.deepEqual(JSON.parse(fs.readFileSync(policies, "utf8")), { policies: {} },
        "unexpected enterprise policies would trigger org-managed UI banner");
    }
    JS

    touch "$out"
  ''
