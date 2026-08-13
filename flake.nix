{
  description = "Explicit NixOS configurations for Orion and Torvalds";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";

    codex-cli-nix = {
      # Upstream Nixpkgs is part of the published Cachix artifact identity.
      # Do not add inputs.nixpkgs.follows here.
      url = "github:sadjow/codex-cli-nix";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager-stable = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs-stable";
    };

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-nix = {
      url = "git+https://codeberg.org/BANanaD3V/niri-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    noctalia = {
      # Upstream Nixpkgs pin is part of the Cachix artifact identity.
      # Do not add inputs.nixpkgs.follows here.
      url = "github:noctalia-dev/noctalia/cachix";
    };
    noctalia-greeter = {
      url = "github:noctalia-dev/noctalia-greeter";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    stylix = {
      url = "github:nix-community/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zen-browser = {
      url = "github:youwen5/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      nixpkgs-stable,
      codex-cli-nix,
      home-manager,
      home-manager-stable,
      nixos-hardware,
      niri-nix,
      noctalia,
      noctalia-greeter,
      stylix,
      zen-browser,
      ...
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      codexPackage = codex-cli-nix.packages.${system}.default;

      # Bind external implementations once. Host manifests receive complete,
      # concrete capabilities rather than an input registry or anonymous lists.
      jungbleeWorkstationRole = import ./roles/jungblee-workstation {
        niriNixosModule = niri-nix.nixosModules.default;
        niriHomeModule = niri-nix.homeModules.default;
        noctaliaGreeterModule = noctalia-greeter.nixosModules.default;
        noctaliaHomeModule = noctalia.homeModules.default;
        noctaliaPackage = noctalia.packages.${system}.default;
        noctaliaGreeterPackage = noctalia-greeter.packages.${system}.default;
        stylixHomeModule = stylix.homeModules.stylix;
        zenPackage = zen-browser.packages.${system}.default;
      };

      orion = nixpkgs-stable.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/orion {
            inherit codexPackage;
            homeManagerModule = home-manager-stable.nixosModules.home-manager;
          })
        ];
      };

      torvalds = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/torvalds {
            inherit codexPackage jungbleeWorkstationRole;
            hardwareModule = nixos-hardware.nixosModules.lenovo-thinkpad-t14s-amd-gen1;
            homeManagerModule = home-manager.nixosModules.home-manager;
          })
        ];
      };
    in
    {
      nixosConfigurations = { inherit orion torvalds; };

      checks.${system} =
        (import ./checks/contracts.nix {
          inherit orion pkgs torvalds;
          lib = nixpkgs.lib;
        })
        // {
          doctor-syntax = pkgs.runCommand "nixconf-doctor-syntax" { } ''
            ${pkgs.nushell}/bin/nu --no-config-file -c 'if not (nu-check "${./scripts/doctor.nu}") { exit 1 }'
            ${pkgs.nushell}/bin/nu --no-config-file ${./scripts/doctor.nu} --help >/dev/null
            ${pkgs.nushell}/bin/nu --no-config-file -c '
              source "${./scripts/doctor.nu}"
              let pass = (observation "pass" "PASS" "fixture")
              let skip = (observation "skip" "SKIP" "fixture")
              let fail = (observation "fail" "FAIL" "fixture")
              let unproven = (observation "unproven" "UNPROVEN" "fixture")
              if (result-exit-code [$pass $skip]) != 0 { exit 1 }
              if (result-exit-code [$pass $unproven]) != 2 { exit 1 }
              if (result-exit-code [$pass $fail $unproven]) != 1 { exit 1 }
              if (helix-health-confirms-tools "nixd: /bin/nixd\nnixfmt: /bin/nixfmt") != true { exit 1 }
              if (helix-health-confirms-tools "nixd: not found\nnixfmt: not found") != false { exit 1 }
              if (has-enrolled-fingerprint "no fingers enrolled") != false { exit 1 }
              if (has-enrolled-fingerprint "- #0: right-index-finger") != true { exit 1 }
              if (explicit-sync-path ["ob" "sync" "--continuous"]) != "" { exit 1 }
              if (explicit-sync-path ["ob" "sync" "--path" "/vault" "--continuous"]) != "/vault" { exit 1 }
              if (explicit-sync-path ["node" "cli.js" "sync" "--path=/vault" "--continuous"]) != "/vault" { exit 1 }
              let uninitialized = (rendered-projection-observation "theme" false ["/missing"])
              let missing = (rendered-projection-observation "theme" true ["/missing"])
              if $uninitialized.status != "UNPROVEN" { exit 1 }
              if $missing.status != "FAIL" { exit 1 }
            '
            if ${pkgs.nushell}/bin/nu --no-config-file ${./scripts/doctor.nu} --host invalid >/dev/null 2>&1; then
              echo "doctor accepted an invalid host selector" >&2
              exit 1
            fi
            touch "$out"
          '';
          formatting = pkgs.runCommand "nixconf-formatting" { } ''
            while IFS= read -r -d "" file; do
              ${pkgs.nixfmt}/bin/nixfmt --check "$file"
            done < <(${pkgs.findutils}/bin/find ${./.} -type f -name '*.nix' -print0)
            touch "$out"
          '';
          orion = orion.config.system.build.toplevel;
          torvalds = torvalds.config.system.build.toplevel;
        };

      formatter.${system} = pkgs.nixfmt;
      devShells.${system}.default = pkgs.mkShell {
        packages = [
          pkgs.nixd
          pkgs.nixfmt
          pkgs.nushell
        ];
      };
    };
}
