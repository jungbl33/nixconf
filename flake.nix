{
  description = "Explicit NixOS configurations for Orion, Vega, Torvalds, Turing, and Neumann";

  # Client cache hints for this checkout. Jungblee's user capsule grants Nix
  # administrator authority, so nh can use newly declared URLs/keys before
  # activating the next system. Host modules retain them as daemon defaults.
  # Installed hosts accept these automatically; ./install passes acceptance
  # before a fresh installer's first flake evaluation.
  nixConfig = {
    extra-substituters = [
      "https://cache.numtide.com"
      "https://noctalia.cachix.org"
      "http://vega:8080/nixconf"
    ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
      "nixconf:QZRVz1HIm8dzeD/vKaA60Y6aQJDy+M+8Md+yeY8f0kI="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      # Keep Numtide's pinned nixpkgs graph so its packages stay aligned with
      # cache.numtide.com instead of following the root flake's nixpkgs.
      url = "github:numtide/llm-agents.nix";
    };

    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/preview.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    hjem = {
      url = "github:feel-co/hjem";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-nix = {
      url = "git+https://codeberg.org/BANanaD3V/niri-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-float-ctl = {
      url = "github:jungbl33/niri-float-ctl";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    noctalia = {
      # Keep Noctalia's pinned nixpkgs graph so its build stays aligned with
      # noctalia.cachix.org instead of compiling locally.
      url = "github:noctalia-dev/noctalia/cachix";
    };
    luciole = {
      # Keep Luciole's pinned nixpkgs graph so its Glycin-backed build stays
      # aligned with noctalia.cachix.org instead of compiling locally.
      url = "github:noctalia-dev/luciole/cachix";
    };
    noctalia-greeter = {
      url = "github:noctalia-dev/noctalia-greeter";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    noctalia-jmap-mail-notifier = {
      url = "github:jungbl33/noctalia-jmap-mail-notifier";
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
    ardia = {
      url = "github:ardia-browser/ardia?dir=packaging/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      agenix,
      llm-agents,
      rex,
      home-manager,
      hjem,
      nix-index-database,
      nixos-hardware,
      niri-nix,
      niri-float-ctl,
      noctalia,
      luciole,
      noctalia-greeter,
      noctalia-jmap-mail-notifier,
      stylix,
      zen-browser,
      ardia,
      ...
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      llmAgentsPackages = llm-agents.packages.${system};
      avenPackage = llmAgentsPackages.aven;
      avenDesktopPackage = import ./roles/jungblee-workstation/aven-desktop.nix { inherit pkgs; };
      aiCliPackages = {
        codexPackage = llmAgentsPackages.codex;
        antigravityPackage = llmAgentsPackages.antigravity-cli;
        claudeCodePackage = llmAgentsPackages.claude-code;
      };
      # Keep all three AI agent CLIs wrapped into every host's T3 runtime.
      # Reuse upstream's Connect-enabled build and cached implementation.
      t3CodePackage = llmAgentsPackages.t3code.override {
        providerPackages = [
          aiCliPackages.codexPackage
          aiCliPackages.antigravityPackage
          aiCliPackages.claudeCodePackage
        ];
      };

      niriPackage = niri-nix.packages.${system}.niri-unstable;
      # Consume System76's released exception data through the existing
      # Nixpkgs pin. This builds only the conversion, never COSMIC itself.
      niriWindowRules = import ./roles/jungblee-workstation/window-rules {
        inherit pkgs niriPackage;
        cosmicSource = pkgs.cosmic-comp.src;
      };

      # Bind external implementations once. Host manifests receive complete,
      # concrete capabilities rather than an input registry or anonymous lists.
      jungbleeWorkstationRole = import ./roles/jungblee-workstation (
        aiCliPackages
        // {
          inherit
            avenDesktopPackage
            niriPackage
            niriWindowRules
            t3CodePackage
            ;
          niriNixosModule = niri-nix.nixosModules.default;
          niriHomeModule = niri-nix.homeModules.default;
          niriFloatCtlPackage = niri-float-ctl.packages.${system}.default;
          noctaliaGreeterModule = noctalia-greeter.nixosModules.default;
          noctaliaHomeModule = noctalia.homeModules.default;
          noctaliaPackage = noctalia.packages.${system}.default;
          jmapMailPluginSource = noctalia-jmap-mail-notifier.outPath;
          luciolePackage = luciole.packages.${system}.default;
          lucioleHomeModule = luciole.homeModules.default;
          stylixHomeModule = stylix.homeModules.stylix;
          zenPackage = zen-browser.packages.${system}.default;
          agenixNixosModule = agenix.nixosModules.default;
          ardiaPackage = ardia.packages.${system}.default;
        }
      );

      orion = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/orion (
            aiCliPackages
            // {
              inherit
                avenPackage
                t3CodePackage
                ;
              hjemModule = hjem.nixosModules.default;
              agenixNixosModule = agenix.nixosModules.default;
              rexNixosModule = rex.nixosModules.default;
            }
          ))
        ];
      };

      vega = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [ ./hosts/vega ];
      };

      torvalds = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/torvalds (
            aiCliPackages
            // {
              inherit jungbleeWorkstationRole;
              hardwareModule = nixos-hardware.nixosModules.lenovo-thinkpad-t14s-amd-gen1;
              homeManagerModule = home-manager.nixosModules.home-manager;
              agenixNixosModule = agenix.nixosModules.default;
              nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
            }
          ))
        ];
      };

      turing = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/turing (
            aiCliPackages
            // {
              inherit jungbleeWorkstationRole;
              hardwareModules = [
                "${nixos-hardware}/common/gpu/nvidia/turing"
                nixos-hardware.nixosModules.common-cpu-intel
                nixos-hardware.nixosModules.common-gpu-nvidia
                nixos-hardware.nixosModules.common-pc-laptop
                nixos-hardware.nixosModules.common-pc-ssd
              ];
              homeManagerModule = home-manager.nixosModules.home-manager;
              agenixNixosModule = agenix.nixosModules.default;
              nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
            }
          ))
        ];
      };

      neumann = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/neumann (
            aiCliPackages
            // {
              inherit jungbleeWorkstationRole;
              hardwareModules = [
                nixos-hardware.nixosModules.common-cpu-intel
                nixos-hardware.nixosModules.common-gpu-nvidia-nonprime
                nixos-hardware.nixosModules.common-pc-ssd
              ];
              homeManagerModule = home-manager.nixosModules.home-manager;
              agenixNixosModule = agenix.nixosModules.default;
              nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
            }
          ))
        ];
      };
      grimoireHome = home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        modules = [ ./home/grimoire-standalone.nix ];
      };

      portableDotfiles = import ./portable-dotfiles.nix {
        inherit pkgs;
        inherit (nixpkgs) lib;
      };
      guestCli = import ./guest-cli.nix {
        inherit pkgs portableDotfiles;
        inherit (nixpkgs) lib;
      };
    in
    {
      nixosConfigurations = {
        inherit
          neumann
          orion
          torvalds
          turing
          vega
          ;
      };

      homeConfigurations = {
        "jungblee@grimoire" = grimoireHome;
      };

      packages.${system} = {
        agenix = agenix.packages.${system}.default;
        bootvine = pkgs.bootvine;
        vega-bootstrap-disk = import ./hosts/vega/bootstrap-disk.nix { inherit pkgs; };
        portable-dotfiles = portableDotfiles;
        guest-cli = guestCli;
      };

      checks.${system} =
        (import ./checks {
          inherit
            pkgs
            portableDotfiles
            guestCli
            orion
            neumann
            torvalds
            turing
            vega
            grimoireHome
            ;
        })
        // {
          niri-window-rules = niriWindowRules;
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
