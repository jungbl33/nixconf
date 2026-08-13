{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
  zedSettings = builtins.fromJSON (builtins.readFile ../.zed/settings.json);
  helixLanguages = builtins.fromTOML (builtins.readFile ../.helix/languages.toml);

  zedNixd = zedSettings.lsp.nixd.settings;
  helixNixd = helixLanguages.language-server.nixd.config.nixd;
  projectExpressionContract = value: {
    nixpkgs.expr = value.nixpkgs.expr;
    options = {
      nixos.expr = value.options.nixos.expr;
      home-manager.expr = value.options.home-manager.expr;
    };
  };

  orionAddresses = orion.config.networking.interfaces.ens3.ipv4.addresses;
  orionAddress =
    if builtins.length orionAddresses == 1 then
      (builtins.head orionAddresses).address
    else
      throw "The Orion access contract requires exactly one ens3 IPv4 address.";
  torvaldsSshConfig = torvalds.config.home-manager.users.jungblee.home.file.".ssh/config".text;
  torvaldsSshConfigFile = pkgs.writeText "torvalds-ssh-config" torvaldsSshConfig;

  extend = system: module: system.extendModules { modules = [ module ]; };

  invalidOrionSsh = extend orion (
    { lib, ... }:
    {
      users.users.jungblee.openssh.authorizedKeys = {
        keys = lib.mkForce [ ];
        keyFiles = lib.mkForce [ ];
      };
    }
  );
  invalidGamingGraphics = extend torvalds (
    { lib, ... }:
    {
      hardware.graphics.enable = lib.mkForce false;
    }
  );
  invalidGamingAudio = extend torvalds (
    { lib, ... }:
    {
      services.pipewire = {
        enable = lib.mkForce false;
        alsa.enable = lib.mkForce false;
      };
    }
  );
  invalidWorkstationAccount = extend torvalds (
    { lib, ... }:
    {
      users.users.jungblee.isNormalUser = lib.mkForce false;
      # Keep Home Manager evaluable so this fixture isolates the role's
      # account-cardinality assertion instead of failing on a derived
      # /var/empty home directory first.
      home-manager.users.jungblee.home.homeDirectory = lib.mkForce "/home/jungblee";
    }
  );
  invalidWorkstationYazi = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.yazi.enable = lib.mkForce false;
    }
  );
  invalidFingerprintScope = extend torvalds (
    { lib, ... }:
    {
      security.pam.services.sudo.fprintAuth = lib.mkForce true;
    }
  );
  invalidGreeterIdentity = extend torvalds (
    { lib, ... }:
    {
      services.greetd.settings.default_session.user = lib.mkForce "root";
    }
  );
  invalidThemeConsumers = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.btop.enable = lib.mkForce false;
    }
  );
  invalidStarshipWriter = extend torvalds (
    { lib, ... }:
    {
      home-manager.users.jungblee.programs.starship.settings = lib.mkForce { add_newline = true; };
    }
  );

  falseAssertion =
    label: assertions: message:
    let
      # Some upstream assertions deliberately leave their message lazy while
      # the assertion is true. Select failures first so those dormant messages
      # are never forced merely to locate the contract under test.
      failures = builtins.filter (entry: !entry.assertion) assertions;
      matches = builtins.filter (entry: entry.message == message) failures;
    in
    if builtins.length matches != 1 then
      throw "${label}: expected exactly one assertion with message: ${message}"
    else if (builtins.head matches).assertion then
      throw "${label}: the owning assertion remained true for an invalid composition."
    else
      true;

  nixosAssertions = system: system.config.assertions;
  homeAssertions = system: system.config.home-manager.users.jungblee.assertions;

  assertionResults = [
    (falseAssertion "Orion key-only administrator" (nixosAssertions invalidOrionSsh)
      "Key-only SSH requires a normal wheel user with a declared authorized key."
    )
    (falseAssertion "gaming graphics prerequisite" (nixosAssertions invalidGamingGraphics)
      "Torvalds gaming requires the workstation graphics stack."
    )
    (falseAssertion "gaming audio prerequisite" (nixosAssertions invalidGamingAudio)
      "Torvalds gaming requires PipeWire with ALSA support."
    )
    (falseAssertion "workstation account pairing" (nixosAssertions invalidWorkstationAccount)
      "Jungblee's workstation role requires Jungblee's user capsule."
    )
    (falseAssertion "workstation Home pairing" (nixosAssertions invalidWorkstationYazi)
      "Jungblee's workstation role requires Yazi from the shared Home environment."
    )
    (falseAssertion "fingerprint PAM scope" (nixosAssertions invalidFingerprintScope) ''
      Only polkit may use PAM fingerprint authentication.
      Noctalia uses fprintd directly; login, sudo, su, and remote
      administration must remain password- or key-authenticated.
    '')
    (falseAssertion "greeter identity" (nixosAssertions invalidGreeterIdentity)
      "Noctalia Greeter must run as an existing, non-root system user."
    )
    (falseAssertion "theme consumer pairing" (homeAssertions invalidThemeConsumers)
      "Jungblee's workstation theme requires Btop and Helix from the shared Home environment."
    )
    (falseAssertion "Starship writer exclusivity" (homeAssertions invalidStarshipWriter)
      "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty."
    )
  ];
in
{
  editor-nixd-contract = pkgs.runCommand "editor-nixd-contract" { } ''
    ${
      if projectExpressionContract zedNixd == projectExpressionContract helixNixd then
        ""
      else
        throw "Zed and Helix disagree on the nixd project expressions."
    }
    touch "$out"
  '';

  orion-access-contract = pkgs.runCommand "orion-access-contract" { } ''
    resolved="$(${pkgs.openssh}/bin/ssh -G -F ${torvaldsSshConfigFile} orion)"
    for expected in \
      ${lib.escapeShellArg "hostname ${orionAddress}"} \
      ${lib.escapeShellArg "user jungblee"} \
      ${lib.escapeShellArg "forwardagent yes"}; do
      if ! printf '%s\n' "$resolved" | ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected"; then
        echo "effective Orion SSH contract is missing: $expected" >&2
        exit 1
      fi
    done
    touch "$out"
  '';

  assertion-contracts = pkgs.runCommand "assertion-contracts" { } ''
    ${
      if lib.all (result: result) assertionResults then
        ""
      else
        throw "At least one invalid composition was not rejected by its owning assertion."
    }
    touch "$out"
  '';
}
