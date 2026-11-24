{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
  requireRejection =
    label: assertions:
    if builtins.any (entry: !entry.assertion) assertions then
      true
    else
      throw "${label}: invalid configuration was accepted";

  invalidConfig = system: overrides: (system.extendModules { modules = [ overrides ]; }).config;
  rejectSystem =
    system: label: overrides:
    requireRejection label (invalidConfig system overrides).assertions;
  rejectHome =
    label: overrides:
    requireRejection label (invalidConfig torvalds overrides).home-manager.users.jungblee.assertions;

  baselineAssertions = [
    orion.config.assertions
    torvalds.config.assertions
    torvalds.config.home-manager.users.jungblee.assertions
  ];
  assertionResults = [
    (rejectSystem orion "flake-provided Nix configuration" {
      nix.settings.accept-flake-config = lib.mkForce false;
    })
    (rejectSystem orion "substitute signature enforcement" {
      nix.settings.require-sigs = lib.mkForce false;
    })
    (rejectSystem orion "Orion key-only administrator" {
      users.users.jungblee.openssh.authorizedKeys = {
        keys = lib.mkForce [ ];
        keyFiles = lib.mkForce [ ];
      };
    })
    (rejectSystem torvalds "workstation gaming graphics prerequisite" {
      hardware.graphics.enable = lib.mkForce false;
    })
    (rejectSystem torvalds "workstation gaming audio prerequisite" {
      services.pipewire = {
        enable = lib.mkForce false;
        alsa.enable = lib.mkForce false;
      };
    })
    (rejectSystem torvalds "workstation account pairing" {
      users.users.jungblee.isNormalUser = lib.mkForce false;
      # Keep Home Manager evaluable so this fixture isolates the role's
      # account-cardinality assertion instead of failing on a derived
      # /var/empty home directory first.
      home-manager.users.jungblee.home.homeDirectory = lib.mkForce "/home/jungblee";
    })
    (rejectSystem torvalds "workstation Home pairing" {
      home-manager.users.jungblee.programs.yazi.enable = lib.mkForce false;
    })
    (rejectSystem torvalds "fingerprint PAM scope" {
      security.pam.services.sudo.fprintAuth = lib.mkForce true;
    })
    (rejectSystem torvalds "greeter identity" {
      services.greetd.settings.default_session.user = lib.mkForce "root";
    })
    (rejectHome "theme consumer pairing" {
      home-manager.users.jungblee.programs.btop.enable = lib.mkForce false;
    })
    (rejectHome "community theme consumer pairing" {
      home-manager.users.jungblee.programs.bat.enable = lib.mkForce false;
    })
    (rejectHome "community theme writer exclusivity" {
      home-manager.users.jungblee.programs.bat.config = lib.mkForce { theme = "invalid"; };
    })
    (rejectHome "community theme writer target alias" {
      home-manager.users.jungblee.home.file.theme-writer-alias = {
        target = ".config/bat/config";
        text = "competing Bat writer";
      };
    })
    (rejectHome "community theme writer ancestor" {
      home-manager.users.jungblee.home.file.theme-writer-ancestor = {
        target = ".config/fastfetch";
        text = "competing Fastfetch ancestor writer";
      };
    })
    (rejectHome "community theme writer dot-dot alias" {
      home-manager.users.jungblee.home.file.theme-writer-dot-dot = {
        target = ".config/other/../bat/config";
        text = "competing Bat writer through dot-dot";
      };
    })
    (rejectHome "community theme writer double-slash alias" {
      home-manager.users.jungblee.home.file.theme-writer-double-slash = {
        target = ".config//bat/config";
        text = "competing Bat writer through an empty path component";
      };
    })
    (rejectHome "community theme writer leading-dot alias" {
      home-manager.users.jungblee.home.file.theme-writer-leading-dot = {
        target = "./.config/bat/config";
        text = "competing Bat writer through a leading dot";
      };
    })
    (rejectHome "Fastfetch theme writer exclusivity" {
      home-manager.users.jungblee.programs.fastfetch.settings = lib.mkForce {
        display.separator = "invalid";
      };
    })
    (rejectHome "Lazygit theme writer exclusivity" {
      home-manager.users.jungblee.programs.lazygit.settings = lib.mkForce {
        gui.theme.activeBorderColor = [ "invalid" ];
      };
    })
    (rejectHome "Yazi theme writer exclusivity" {
      home-manager.users.jungblee.programs.yazi.theme = lib.mkForce {
        flavor.dark = "invalid";
      };
    })
    (rejectHome "Starship writer exclusivity" {
      home-manager.users.jungblee.programs.starship.settings = lib.mkForce { add_newline = true; };
    })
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
