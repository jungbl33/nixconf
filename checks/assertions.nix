{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
  requireRejection =
    label: expectedMessage: assertions:
    let
      failedMessages = map (entry: entry.message) (builtins.filter (entry: !entry.assertion) assertions);
    in
    if builtins.any (message: lib.hasInfix expectedMessage message) failedMessages then
      true
    else
      throw "${label}: expected rejection matching '${expectedMessage}', got: ${lib.concatStringsSep " | " failedMessages}";

  invalidConfig = system: overrides: (system.extendModules { modules = [ overrides ]; }).config;
  rejectSystem =
    system: label: expectedMessage: overrides:
    requireRejection label expectedMessage (invalidConfig system overrides).assertions;
  rejectHome =
    label: expectedMessage: overrides:
    requireRejection label expectedMessage
      (invalidConfig torvalds overrides).home-manager.users.jungblee.assertions;

  baselineAssertions = [
    orion.config.assertions
    torvalds.config.assertions
    torvalds.config.home-manager.users.jungblee.assertions
  ];
  assertionResults = [
    (rejectSystem orion "Orion key-only administrator"
      "Key-only SSH requires a normal wheel user with a declared authorized key."
      {
        users.users.jungblee.openssh.authorizedKeys = {
          keys = lib.mkForce [ ];
          keyFiles = lib.mkForce [ ];
        };
      }
    )
    (rejectSystem torvalds "workstation account pairing"
      "Jungblee's workstation role requires Jungblee's user capsule."
      {
        users.users.jungblee.isNormalUser = lib.mkForce false;
        # Keep Home Manager evaluable so this fixture isolates the role's
        # account-cardinality assertion instead of failing on a derived
        # /var/empty home directory first.
        home-manager.users.jungblee.home.homeDirectory = lib.mkForce "/home/jungblee";
      }
    )
    (rejectSystem torvalds "fingerprint PAM scope" "Only polkit may use PAM fingerprint authentication."
      {
        security.pam.services.sudo.fprintAuth = lib.mkForce true;
      }
    )
    (rejectSystem torvalds "greeter identity"
      "Noctalia Greeter must run as an existing, non-root system user."
      {
        services.greetd.settings.default_session.user = lib.mkForce "root";
      }
    )
    (rejectHome "community theme writer target alias"
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
      {
        home-manager.users.jungblee.home.file.theme-writer-alias = {
          target = ".config/bat/config";
          text = "competing Bat writer";
        };
      }
    )
    (rejectHome "community theme writer ancestor"
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
      {
        home-manager.users.jungblee.home.file.theme-writer-ancestor = {
          target = ".config/fastfetch";
          text = "competing Fastfetch ancestor writer";
        };
      }
    )
    (rejectHome "community theme writer dot-dot alias"
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
      {
        home-manager.users.jungblee.home.file.theme-writer-dot-dot = {
          target = ".config/other/../bat/config";
          text = "competing Bat writer through dot-dot";
        };
      }
    )
    (rejectHome "community theme writer double-slash alias"
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
      {
        home-manager.users.jungblee.home.file.theme-writer-double-slash = {
          target = ".config//bat/config";
          text = "competing Bat writer through an empty path component";
        };
      }
    )
    (rejectHome "community theme writer leading-dot alias"
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
      {
        home-manager.users.jungblee.home.file.theme-writer-leading-dot = {
          target = "./.config/bat/config";
          text = "competing Bat writer through a leading dot";
        };
      }
    )
  ];
in
{
  assertion-contracts = pkgs.runCommand "assertion-contracts" { } ''
    ${
      assert lib.assertMsg (lib.all (
        entries: lib.all (entry: entry.assertion) entries
      ) baselineAssertions) "The baseline configurations for the rejection checks must be valid.";
      assert lib.all lib.id assertionResults;
      ""
    }
    touch "$out"
  '';

}
