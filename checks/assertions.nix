{
  lib,
  orion,
  pkgs,
  torvalds,
}:
let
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
    else
      true;

  assertionResults = [
    (falseAssertion "flake-provided Nix configuration" ((orion.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            nix.settings.accept-flake-config = lib.mkForce false;
          }
        )
      ];
    }).config.assertions
    ) "The fleet workflow must accept flake-provided Nix configuration without a per-command flag.")
    (falseAssertion "substitute signature enforcement" ((orion.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            nix.settings.require-sigs = lib.mkForce false;
          }
        )
      ];
    }).config.assertions
    ) "The fleet trust policy must require signatures for substituted paths.")
    (falseAssertion "Orion key-only administrator" ((orion.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            users.users.jungblee.openssh.authorizedKeys = {
              keys = lib.mkForce [ ];
              keyFiles = lib.mkForce [ ];
            };
          }
        )
      ];
    }).config.assertions
    ) "Key-only SSH requires a normal wheel user with a declared authorized key.")
    (falseAssertion "workstation gaming graphics prerequisite" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            hardware.graphics.enable = lib.mkForce false;
          }
        )
      ];
    }).config.assertions
    ) "Workstation gaming requires the graphics stack.")
    (falseAssertion "workstation gaming audio prerequisite" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            services.pipewire = {
              enable = lib.mkForce false;
              alsa.enable = lib.mkForce false;
            };
          }
        )
      ];
    }).config.assertions
    ) "Workstation gaming requires PipeWire with ALSA support.")
    (falseAssertion "workstation account pairing" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            users.users.jungblee.isNormalUser = lib.mkForce false;
            # Keep Home Manager evaluable so this fixture isolates the role's
            # account-cardinality assertion instead of failing on a derived
            # /var/empty home directory first.
            home-manager.users.jungblee.home.homeDirectory = lib.mkForce "/home/jungblee";
          }
        )
      ];
    }).config.assertions
    ) "Jungblee's workstation role requires Jungblee's user capsule.")
    (falseAssertion "workstation Home pairing" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            home-manager.users.jungblee.programs.yazi.enable = lib.mkForce false;
          }
        )
      ];
    }).config.assertions
    ) "Jungblee's workstation role requires Yazi from the shared Home environment.")
    (falseAssertion "fingerprint PAM scope"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              security.pam.services.sudo.fprintAuth = lib.mkForce true;
            }
          )
        ];
      }).config.assertions
      )
      ''
        Only polkit may use PAM fingerprint authentication.
        Noctalia uses fprintd directly; login, sudo, su, and remote
        administration must remain password- or key-authenticated.
      ''
    )
    (falseAssertion "greeter identity" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            services.greetd.settings.default_session.user = lib.mkForce "root";
          }
        )
      ];
    }).config.assertions
    ) "Noctalia Greeter must run as an existing, non-root system user.")
    (falseAssertion "theme consumer pairing" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            home-manager.users.jungblee.programs.btop.enable = lib.mkForce false;
          }
        )
      ];
    }).config.home-manager.users.jungblee.assertions
    ) "Jungblee's workstation theme requires Btop and Helix from the shared Home environment.")
    (falseAssertion "community theme consumer pairing" ((torvalds.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            home-manager.users.jungblee.programs.bat.enable = lib.mkForce false;
          }
        )
      ];
    }).config.home-manager.users.jungblee.assertions
    ) "Noctalia community themes require every declared workstation consumer.")
    (falseAssertion "community theme writer exclusivity"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.jungblee.programs.bat.config = lib.mkForce { theme = "invalid"; };
            }
          )
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer target alias"
      ((torvalds.extendModules {
        modules = [
          ({
            home-manager.users.jungblee.home.file.theme-writer-alias = {
              target = ".config/bat/config";
              text = "competing Bat writer";
            };
          })
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer ancestor"
      ((torvalds.extendModules {
        modules = [
          ({
            home-manager.users.jungblee.home.file.theme-writer-ancestor = {
              target = ".config/fastfetch";
              text = "competing Fastfetch ancestor writer";
            };
          })
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer dot-dot alias"
      ((torvalds.extendModules {
        modules = [
          ({
            home-manager.users.jungblee.home.file.theme-writer-dot-dot = {
              target = ".config/other/../bat/config";
              text = "competing Bat writer through dot-dot";
            };
          })
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer double-slash alias"
      ((torvalds.extendModules {
        modules = [
          ({
            home-manager.users.jungblee.home.file.theme-writer-double-slash = {
              target = ".config//bat/config";
              text = "competing Bat writer through an empty path component";
            };
          })
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "community theme writer leading-dot alias"
      ((torvalds.extendModules {
        modules = [
          ({
            home-manager.users.jungblee.home.file.theme-writer-leading-dot = {
              target = "./.config/bat/config";
              text = "competing Bat writer through a leading dot";
            };
          })
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Fastfetch theme writer exclusivity"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.jungblee.programs.fastfetch.settings = lib.mkForce {
                display.separator = "invalid";
              };
            }
          )
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Lazygit theme writer exclusivity"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.jungblee.programs.lazygit.settings = lib.mkForce {
                gui.theme.activeBorderColor = [ "invalid" ];
              };
            }
          )
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Yazi theme writer exclusivity"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.jungblee.programs.yazi.theme = lib.mkForce {
                flavor.dark = "invalid";
              };
            }
          )
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia community hooks exclusively own the mutable Bat, Fastfetch, Lazygit, and Yazi theme roots."
    )
    (falseAssertion "Starship writer exclusivity"
      ((torvalds.extendModules {
        modules = [
          (
            { lib, ... }:
            {
              home-manager.users.jungblee.programs.starship.settings = lib.mkForce { add_newline = true; };
            }
          )
        ];
      }).config.home-manager.users.jungblee.assertions
      )
      "Noctalia owns the complete Starship document; Home Manager settings and presets must stay empty."
    )
  ];
in
{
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
