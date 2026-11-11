{
  description = "Explicit NixOS configurations for Orion, Torvalds, Turing, and Neumann";

  # Bootstrap projection for the caches consumed by this flake.  The same
  # URLs and keys are retained in the evaluated NixOS modules so the running
  # system keeps using them after activation.  This is only the client-side
  # bootstrap projection; the daemon allowlist below is what permits an
  # unprivileged client to use the URLs. Fleet policy still leaves
  # accept-flake-config disabled, so the operator must explicitly opt in.
  # A new URL/key also needs a reviewed privileged cache-only bootstrap when
  # the running daemon has not yet activated that host's cache policy.
  nixConfig = {
    extra-substituters = [
      "https://cache.numtide.com"
      "https://noctalia.cachix.org"
    ];
    extra-trusted-public-keys = [
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
      "noctalia.cachix.org-1:pCOR47nnMEo5thcxNDtzWpOxNFQsBRglJzxWPp3dkU4="
    ];
  };

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-stable.url = "github:NixOS/nixpkgs/nixos-26.05";

    llm-agents = {
      # Keep Numtide's pinned nixpkgs graph. Its packages are tested against
      # nixpkgs-unstable; Orion's stable nixpkgs must not be followed here.
      url = "github:numtide/llm-agents.nix";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager-stable = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs-stable";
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
    noctalia = {
      # Keep the upstream configuration module; select runtime packages below.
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
      llm-agents,
      home-manager,
      home-manager-stable,
      nix-index-database,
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
      llmAgentsPackages = llm-agents.packages.${system};
      codexPackage = llmAgentsPackages.codex;
      claudeCodePackage = llmAgentsPackages.claude-code;
      grokBotPackage = llmAgentsPackages.grok-bot;
      bbPackage = llmAgentsPackages.bb-app;
      herdrPackage = llmAgentsPackages.herdr;
      # Orion runs T3 with Codex; Torvalds uses its desktop output to connect.
      # Keep the cached upstream implementation and supported wrappers without
      # pulling disabled providers into their PATH. Activity collection stays
      # outside this package boundary.
      t3CodePackage = llmAgentsPackages.t3code.override {
        providerPackages = [ codexPackage ];
      };

      # Bind external implementations once. Host manifests receive complete,
      # concrete capabilities rather than an input registry or anonymous lists.
      jungbleeWorkstationRole = import ./roles/jungblee-workstation {
        ghosttyPackage = pkgs.ghostty;
        niriNixosModule = niri-nix.nixosModules.default;
        niriHomeModule = niri-nix.homeModules.default;
        noctaliaGreeterModule = noctalia-greeter.nixosModules.default;
        noctaliaHomeModule = noctalia.homeModules.default;
        # Use cached Nixpkgs releases built against the same libc as Mesa.
        noctaliaPackage = pkgs.noctalia;
        noctaliaGreeterPackage = pkgs.noctalia-greeter;
        fcitx5MozcPackage = pkgs.fcitx5-mozc;
        stylixHomeModule = stylix.homeModules.stylix;
        zenPackage = zen-browser.packages.${system}.default;
      };

      orion = nixpkgs-stable.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/orion {
            inherit
              codexPackage
              claudeCodePackage
              grokBotPackage
              bbPackage
              herdrPackage
              t3CodePackage
              ;
            homeManagerModule = home-manager-stable.nixosModules.home-manager;
          })
        ];
      };

      torvalds = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/torvalds {
            inherit
              codexPackage
              claudeCodePackage
              grokBotPackage
              jungbleeWorkstationRole
              ;
            t3CodeDesktopPackage = t3CodePackage.desktop;
            hardwareModule = nixos-hardware.nixosModules.lenovo-thinkpad-t14s-amd-gen1;
            homeManagerModule = home-manager.nixosModules.home-manager;
            nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
          })
        ];
      };

      turing = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/turing {
            inherit codexPackage claudeCodePackage jungbleeWorkstationRole;
            hardwareModules = [
              "${nixos-hardware}/common/gpu/nvidia/turing"
              nixos-hardware.nixosModules.common-cpu-intel
              nixos-hardware.nixosModules.common-gpu-nvidia
              nixos-hardware.nixosModules.common-pc-laptop
              nixos-hardware.nixosModules.common-pc-ssd
            ];
            homeManagerModule = home-manager.nixosModules.home-manager;
            nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
          })
        ];
      };

      neumann = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          (import ./hosts/neumann {
            inherit codexPackage claudeCodePackage jungbleeWorkstationRole;
            hardwareModules = [
              nixos-hardware.nixosModules.common-cpu-intel
              nixos-hardware.nixosModules.common-gpu-nvidia-nonprime
              nixos-hardware.nixosModules.common-pc-ssd
            ];
            homeManagerModule = home-manager.nixosModules.home-manager;
            nixIndexDatabaseHomeModule = nix-index-database.homeModules.default;
          })
        ];
      };
    in
    {
      nixosConfigurations = {
        inherit
          neumann
          orion
          torvalds
          turing
          ;
      };

      checks.${system} =
        (import ./checks/contracts.nix {
          inherit
            neumann
            orion
            pkgs
            torvalds
            turing
            ;
          lib = nixpkgs.lib;
        })
        // {
          package-search = import ./checks/package-search.nix {
            inherit orion pkgs torvalds;
            lib = nixpkgs.lib;
          };
          project-shell = import ./checks/project-shell.nix {
            inherit orion pkgs torvalds;
            lib = nixpkgs.lib;
          };
          doctor-syntax =
            let
              yaziFlavorFixture = pkgs.writeText "doctor-yazi-flavor.toml" ''
                [mgr]
                cwd = { fg = "#112233" }
                [status]
                overall = { fg = "#223344" }
                [mode]
                normal_main = { bg = "#334455" }
                [input]
                border = { fg = "#445566" }
                [tabs]
                active = { bg = "#556677" }
              '';
              tmThemeFixture = pkgs.writeText "doctor-noctalia.tmTheme" ''
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict>
                  <key>name</key><string>Noctalia</string>
                  <key>semanticClass</key><string>theme.noctalia</string>
                  <key>settings</key><array><dict><key>settings</key><dict>
                    <key>background</key><string>#112233</string>
                  </dict></dict></array>
                </dict></plist>
              '';
              vesktopFixture = pkgs.writeText "doctor-vesktop.css" ''
                /** @name Noctalia Midnight */
                @import url('https://refact0r.github.io/midnight-discord/build/midnight.css');
                body { --font: ""; }
                :root {
                  --text-0: #112233;
                  --text-1: #445566;
                  --bg-4: #556677;
                  --accent-1: #334455;
                }
              '';
              markerOnlyVesktopFixture = pkgs.writeText "doctor-vesktop-marker-only.css" ''
                /** @name Noctalia Midnight */
              '';
              commentedVesktopFixture = pkgs.writeText "doctor-vesktop-commented.css" ''
                /*
                @name Noctalia Midnight
                @import url('https://refact0r.github.io/midnight-discord/build/midnight.css');
                body { }
                :root {
                  --text-0: #112233;
                  --bg-4: #223344;
                  --accent-1: #334455;
                }
                */
              '';
              zenChromeFixture = pkgs.writeText "doctor-zen-userChrome.css" ''
                @media (prefers-color-scheme: dark) {
                  * {
                    --base: #112233;
                    --primary: #223344;
                  }
                }
                @media (prefers-color-scheme: light) {
                  * {
                    --base: #334455;
                    --primary: #445566;
                  }
                }
                :root { --zen-primary-color: var(--primary) !important; }
                #navigator-toolbox,
                #zen-tabbox-wrapper { background: var(--base); }
              '';
              zenContentFixture = pkgs.writeText "doctor-zen-userContent.css" ''
                @media (prefers-color-scheme: dark) {
                  * {
                    --base: #112233;
                    --primary: #223344;
                  }
                }
                @media (prefers-color-scheme: light) {
                  * {
                    --base: #334455;
                    --primary: #445566;
                  }
                }
                @-moz-document url-prefix("about:") {
                  :root { --in-content-page-background: var(--overlay) !important; }
                }
              '';
              obsidianFixture = pkgs.writeText "doctor-obsidian.css" ''
                /* Obsidian theme snippet generated by noctalia */
                .theme-dark {
                  --background-primary: #112233;
                  --text-normal: #223344;
                  --interactive-accent: #334455;
                }
                .theme-light {
                  --background-primary: #445566;
                  --text-normal: #556677;
                  --interactive-accent: #667788;
                }
              '';
              fastfetchThemeFixture = pkgs.writeText "doctor-fastfetch-theme.jsonc" ''
                {
                  "logo": { "color": { "1": "#fff59b", "2": "#c8a0dc" } },
                  "display": {
                    "color": { "keys": "#112233", "title": "#223344" },
                    "percent": { "color": {
                      "green": "#334455", "yellow": "#445566", "red": "#556677"
                    } }
                  }
                }
              '';
              fastfetchRootFixture = pkgs.writeText "doctor-fastfetch-root.jsonc" ''
                {
                  "logo": { "color": { "1": "#fff563", "2": "#c863dc" } },
                  "display": {
                    "color": { "keys": "#112233", "title": "#223344" },
                    "percent": { "color": {
                      "green": "#334455", "yellow": "#445566", "red": "#556677"
                    } }
                  },
                  "modules": ["title"]
                }
              '';
              fastfetchWrongLogoFixture = pkgs.writeText "doctor-fastfetch-wrong-logo.jsonc" ''
                {
                  "logo": { "color": { "1": "#fff59b", "2": "#c8a0dc" } },
                  "display": {
                    "color": { "keys": "#112233", "title": "#223344" },
                    "percent": { "color": {
                      "green": "#334455", "yellow": "#445566", "red": "#556677"
                    } }
                  }
                }
              '';
              fastfetchJsoncFixture = pkgs.writeText "doctor-fastfetch-invalid.jsonc" ''
                { "logo": {}, // JSONC is deliberately outside the hook contract
                  "display": {} }
              '';
              zedThemeFixture = pkgs.writeText "doctor-zed-theme.json" (
                builtins.toJSON {
                  name = "Noctalia";
                  themes = [
                    {
                      name = "Noctalia Dark";
                      appearance = "dark";
                      style.background = "#112233";
                    }
                    {
                      name = "Noctalia Light";
                      appearance = "light";
                      style.background = "#223344";
                    }
                    {
                      name = "Noctalia Dark Transparent";
                      appearance = "dark";
                      style.background = "#112233B6";
                    }
                    {
                      name = "Noctalia Light Transparent";
                      appearance = "light";
                      style.background = "#223344B6";
                    }
                  ];
                }
              );
              zedIncompleteFixture = pkgs.writeText "doctor-zed-incomplete.json" ''
                {"themes":[{"name":"Noctalia Dark","appearance":"dark","style":{"background":"#112233"}}]}
              '';
              yaziBraceCommentFixture = pkgs.writeText "doctor-yazi-brace-comment.txt" ''
                # : Icons {{{
              '';
              unresolvedTemplateFixture = pkgs.writeText "doctor-unresolved-template.txt" ''
                color = "{{ colors.primary.default.hex }}"
              '';
              gtkSettingsFixture = pkgs.writeText "doctor-gtk-settings.ini" ''
                [Settings]
                gtk-cursor-theme-name=Maple
                gtk-cursor-theme-size=64
                gtk-font-name=Sarasa Gothic J 12
                gtk-icon-theme-name=WhiteSur
              '';
            in
            pkgs.runCommand "nixconf-doctor-syntax"
              {
                nativeBuildInputs = [
                  pkgs.jujutsu
                  pkgs.jq
                  pkgs.python3
                ];
              }
              ''
                  ln -s missing-runtime-target broken-runtime-link
                  ln -s ${gtkSettingsFixture} gtk-settings-link
                  export NIXCONF_BROKEN_RUNTIME_LINK="$PWD/broken-runtime-link"
                  export NIXCONF_GTK_SETTINGS_LINK="$PWD/gtk-settings-link"
                  export NIXCONF_MISSING_RUNTIME_PATH="$PWD/missing-runtime-path"
                  ${pkgs.nushell}/bin/nu --no-config-file -c 'if not (nu-check "${./scripts/doctor.nu}") { exit 1 }'
                  ${pkgs.nushell}/bin/nu --no-config-file ${./scripts/doctor.nu} --help >/dev/null
                  ${pkgs.nushell}/bin/nu --no-config-file -c '
                    source "${./scripts/doctor.nu}"
                    let process = (parse-process-row "   385713    1035 node ob sync --continuous")
                    if ($process.pid != 385713) or ($process.ppid != 1035) or ($process.command != "node ob sync --continuous") { exit 1 }
                    let invalid_processes = (["not a process row"] | each { |line| parse-process-row $line } | compact)
                    if not ($invalid_processes | is-empty) { exit 1 }
                    let pass = (observation "pass" "PASS" "fixture")
                    let skip = (observation "skip" "SKIP" "fixture")
                    let fail = (observation "fail" "FAIL" "fixture")
                    let unproven = (observation "unproven" "UNPROVEN" "fixture")
                    let push_signing = (jj-publication-signing-observation ["--config" "revsets.git-sign-on-push=\"~signed() & mine()\"" "--config" "git.sign-on-push=false"])
                    if $push_signing.status != "PASS" { exit 1 }
                    let push_signing_disabled = (jj-publication-signing-observation ["--config" "revsets.git-sign-on-push=\"none()\"" "--config" "git.sign-on-push=true"])
                    if $push_signing_disabled.status != "FAIL" { exit 1 }
                    let push_signing_broadened = (jj-publication-signing-observation ["--config" "revsets.git-sign-on-push=\"~signed()\""])
                    if $push_signing_broadened.status != "FAIL" { exit 1 }
                    let push_signing_unreadable = (jj-publication-signing-observation ["--config-file" "/nonexistent/nixconf-jj-config"])
                    if $push_signing_unreadable.status != "UNPROVEN" { exit 1 }
                    if (guarded-runtime-file-state $env.NIXCONF_BROKEN_RUNTIME_LINK).state != "unsafe" { exit 1 }
                    if (guarded-runtime-file-state $env.NIXCONF_MISSING_RUNTIME_PATH).state != "absent" { exit 1 }
                    if (guarded-runtime-file-state "${vesktopFixture}").state != "file" { exit 1 }
                    let gtk_store_inspection = (inspect-store-projection
                      $env.NIXCONF_GTK_SETTINGS_LINK
                      { |text| gtk-settings-valid $text 3 })
                    if not $gtk_store_inspection.ok { exit 1 }
                    if (store-backed-selector-observation "fixture" [$gtk_store_inspection]).status != "PASS" { exit 1 }
                    let unlinked_store_inspection = (inspect-store-projection
                      "${gtkSettingsFixture}"
                      { |text| gtk-settings-valid $text 3 })
                    if $unlinked_store_inspection.ok { exit 1 }
                    let missing_store_inspection = (inspect-store-projection
                      $env.NIXCONF_MISSING_RUNTIME_PATH
                      { |text| gtk-settings-valid $text 3 })
                    if (store-backed-selector-observation "fixture" [$missing_store_inspection]).status != "FAIL" { exit 1 }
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
                    let orion_serve = {
                      TCP: {"443": {HTTPS: true}}
                      Web: {"orion.example.ts.net:443": {Handlers: {
                        "/": {Proxy: "http://127.0.0.1:39773"}
                        "/launch": {Proxy: "unix:/run/t3code-tailnet-launch/launch.sock"}
                      }}}
                    }
                    if not (orion-serve-config-valid $orion_serve) { exit 1 }
                    if not (tailscale-funnel-disabled $orion_serve) { exit 1 }
                    let top_level_funnel = ($orion_serve | upsert AllowFunnel {"orion.example.ts.net:443": true})
                    if (tailscale-funnel-disabled $top_level_funnel) { exit 1 }
                    let foreground_funnel = ($orion_serve | upsert Foreground {
                      "session-1": {AllowFunnel: {"orion.example.ts.net:443": true}}
                    })
                    if (orion-serve-config-valid $foreground_funnel) { exit 1 }
                    if (tailscale-funnel-disabled $foreground_funnel) { exit 1 }
                    let absent = [{ exists: false, ok: false }]
                    let uninitialized = (rendered-projection-observation "theme" false $absent)
                    let missing = (rendered-projection-observation "theme" true $absent)
                    if $uninitialized.status != "UNPROVEN" { exit 1 }
                    if $missing.status != "FAIL" { exit 1 }

                    let yazi = (open --raw "${yaziFlavorFixture}")
                    let tmtheme = (open --raw "${tmThemeFixture}")
                    let vesktop = (open --raw "${vesktopFixture}")
                    let marker_only = (open --raw "${markerOnlyVesktopFixture}")
                    let zen_chrome = (open --raw "${zenChromeFixture}")
                    let zen_content = (open --raw "${zenContentFixture}")
                  let obsidian = (open --raw "${obsidianFixture}")
                  let zed = (open --raw "${zedThemeFixture}")
                    if not (yazi-flavor-toml-valid $yazi) { exit 1 }
                    if not (tmtheme-valid $tmtheme) { exit 1 }
                    if not (vesktop-css-valid $vesktop) { exit 1 }
                    if (vesktop-css-valid $marker_only) { exit 1 }
                    if (vesktop-css-valid (open --raw "${commentedVesktopFixture}")) { exit 1 }
                    let vesktop_unterminated = ($vesktop | str replace "@import url" "/* unterminated\n@import url")
                    if (vesktop-css-valid $vesktop_unterminated) { exit 1 }
                    if (vesktop-css-valid ($vesktop + "\n:root {\n  --accent-1: #000000;\n}")) { exit 1 }
                    if not (zen-chrome-css-valid $zen_chrome) { exit 1 }
                    if (zen-chrome-css-valid $zen_content) { exit 1 }
                    if (zen-chrome-css-valid ($zen_chrome + "\n:root {\n  --primary: #000000;\n}")) { exit 1 }
                    if not (zen-content-css-valid $zen_content) { exit 1 }
                    if (zen-content-css-valid $zen_chrome) { exit 1 }
                  if not (obsidian-css-valid $obsidian) { exit 1 }
                  if (obsidian-css-valid "/* Obsidian theme snippet generated by noctalia */") { exit 1 }
                  if (obsidian-css-valid ($obsidian + "\n.theme-dark {\n  --interactive-accent: #000000;\n}")) { exit 1 }
                  if not (zed-theme-json-valid $zed) { exit 1 }
                  if (zed-theme-json-valid (open --raw "${zedIncompleteFixture}")) { exit 1 }
                  if (zed-theme-json-valid ($zed | str replace "#112233B6" "#112233XX")) { exit 1 }
                  if not (resolved-template-text (open --raw "${yaziBraceCommentFixture}")) { exit 1 }
                  if (resolved-template-text (open --raw "${unresolvedTemplateFixture}")) { exit 1 }

                    if not (bat-theme-selector-valid "--theme=noctalia\n") { exit 1 }
                    if (bat-theme-selector-valid "--theme=noctalia\n--theme=TwoDark\n") { exit 1 }
                    if (bat-theme-selector-valid "--theme TwoDark\n--theme=noctalia\n") { exit 1 }
                    if not (bat-theme-selector-valid "# --theme=ignored\n--theme=noctalia\n") { exit 1 }
                    let true_pref = "user_pref(\"devtools.chrome.enabled\", true);"
                    let competing_prefs = $true_pref + "\n" + "user_pref(\"devtools.chrome.enabled\", false);"
                    let spaced_competitor = $true_pref + "\n" + "user_pref ( \"devtools.chrome.enabled\", false);"
                    let commented_pref = "/*\n" + $true_pref + "\n*/"
                    if not (zen-user-pref-valid $true_pref "devtools.chrome.enabled") { exit 1 }
                    if (zen-user-pref-valid $competing_prefs "devtools.chrome.enabled") { exit 1 }
                    if (zen-user-pref-valid $spaced_competitor "devtools.chrome.enabled") { exit 1 }
                    if (zen-user-pref-valid $commented_pref "devtools.chrome.enabled") { exit 1 }
                    if (zen-user-pref-valid ("/* unterminated\n" + $true_pref) "devtools.chrome.enabled") { exit 1 }
                    if (exact-trimmed-line-count "@import \"leaf.css\";\n@import \"leaf.css\";" "@import \"leaf.css\";") != 2 { exit 1 }
                    if (exact-trimmed-line-count "/*\n@import \"leaf.css\";\n*/" "@import \"leaf.css\";") != 0 { exit 1 }

                    if (nudge-fastfetch-logo-color "#fff59b") != "#fff563" { exit 1 }
                    if (nudge-fastfetch-logo-color "#646464") != "#636464" { exit 1 }
                    if (nudge-fastfetch-logo-color "#123456") != "#123456" { exit 1 }
                    let fastfetch_theme = (strict-json-object-inspection "${fastfetchThemeFixture}")
                    let fastfetch_root = (strict-json-object-inspection "${fastfetchRootFixture}")
                    let fastfetch_wrong = (strict-json-object-inspection "${fastfetchWrongLogoFixture}")
                    let fastfetch_jsonc = (strict-json-object-inspection "${fastfetchJsoncFixture}")
                    if not $fastfetch_theme.ok or not (fastfetch-theme-record-valid $fastfetch_theme.value) { exit 1 }
                    if not $fastfetch_root.ok or not (fastfetch-theme-applied $fastfetch_root.value $fastfetch_theme.value) { exit 1 }
                    if not $fastfetch_wrong.ok or (fastfetch-theme-applied $fastfetch_wrong.value $fastfetch_theme.value) { exit 1 }
                    if $fastfetch_jsonc.ok { exit 1 }

                    let cache_unobserved = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: false, catalog_valid: false,
                      states: [{ id: "bat", observed: false, current: false }]
                    })
                    let cache_drift = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: true, catalog_valid: true,
                      states: [{ id: "bat", observed: true, current: false }]
                    })
                    let cache_current = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: true, catalog_valid: true,
                      states: [{ id: "bat", observed: true, current: true }]
                    })
                    let cache_invalid_catalog = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: true, catalog_valid: false,
                      states: [{ id: "bat", observed: false, current: false }]
                    })
                    let cache_missing_catalog_entry = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: true, catalog_valid: true,
                      states: [{ id: "bat", observed: false, current: false, reason: "catalog_entry_absent" }]
                    })
                    let cache_not_downloaded = (community-cache-observation {
                      ok: true, reason: "", catalog_observed: true, catalog_valid: true,
                      states: [{ id: "bat", observed: false, current: false, reason: "manifest_missing" }]
                    })
                    if $cache_unobserved.status != "UNPROVEN" { exit 1 }
                    if $cache_drift.status != "FAIL" { exit 1 }
                    if $cache_current.status != "PASS" { exit 1 }
                    if $cache_invalid_catalog.status != "FAIL" { exit 1 }
                    if $cache_missing_catalog_entry.status != "FAIL" { exit 1 }
                    if $cache_not_downloaded.status != "UNPROVEN" { exit 1 }

                    let helper_report = (community-cache-inspection
                      "${./roles/jungblee-workstation/home/theme/community-cache-ready.py}"
                      "/nonexistent/nixconf-doctor-community-cache"
                      $noctalia_community_template_ids
                    )
                    if not $helper_report.ok { exit 1 }
                    if $helper_report.catalog_observed { exit 1 }
                    if (($helper_report.states | length) != ($noctalia_community_template_ids | length)) { exit 1 }

                    let btop = "theme[main_bg]=\"#112233\"\ntheme[main_fg]=\"#223344\"\ntheme[title]=\"#334455\"\n"
                    let ghostty = ((0..15 | each { |index| $"palette = ($index)=#112233" }) | append [
                      "background = #112233" "foreground = #223344"
                      "cursor-color = #334455" "cursor-text = #445566"
                    ] | str join "\n")
                    let gtk = "@define-color accent_color #112233;\n@define-color window_bg_color #223344;\n@define-color window_fg_color #334455;\n"
                    let helix = "[palette]\nprimary = \"#112233\"\nbackground = \"#223344\"\nerror = \"#334455\"\nonSurface = \"#445566\"\n"
                    let niri = "layout {\n focus-ring {\n active-color \"#112233\"\n inactive-color \"#223344\"\n urgent-color \"#334455\"\n }\n border {\n active-color \"#112233\"\n inactive-color \"#223344\"\n urgent-color \"#334455\"\n }\n}\n"
                    let qt = "[ColorScheme]\nactive_colors=#112233, #223344\ndisabled_colors=#112233, #223344\ninactive_colors=#112233, #223344\n"
                    let gtk_settings = (open --raw "${gtkSettingsFixture}")
                    let gtk_root_css = "/* Home Manager owns this selector. */\n@import url(\"noctalia.css\");\n"
                    let qt5_color_path = "/home/jungblee/.config/qt5ct/colors/noctalia.conf"
                    let qt6_color_path = "/home/jungblee/.config/qt6ct/colors/noctalia.conf"
                    let qt5_settings = $"[Appearance]\ncolor_scheme_path=($qt5_color_path)\ncustom_palette=true\nicon_theme=WhiteSur\nstandard_dialogs=xdgdesktopportal\nstyle=Fusion\n\n[Fonts]\nfixed=\"Sarasa Term J,12,-1,5,50,0,0,0,0,0\"\ngeneral=\"Sarasa Gothic J,12,-1,5,50,0,0,0,0,0\"\n"
                    let qt6_settings = $"[Appearance]\ncolor_scheme_path=($qt6_color_path)\ncustom_palette=true\nicon_theme=WhiteSur\nstandard_dialogs=xdgdesktopportal\nstyle=Fusion\n\n[Fonts]\nfixed=\"Sarasa Term J,12,-1,5,400,0,0,0,0,0,0,0,0,0,100,1\"\ngeneral=\"Sarasa Gothic J,12,-1,5,400,0,0,0,0,0,0,0,0,0,100,1\"\n"
                    let starship = {
                      palette: "noctalia"
                      palettes: { noctalia: {
                        blue: "#112233", red: "#112233", green: "#112233", yellow: "#112233",
                        cyan: "#112233", magenta: "#112233", white: "#112233", black: "#112233",
                        text: "#112233", base: "#112233"
                      } }
                    }
                    if not (btop-theme-valid $btop) { exit 1 }
                    if not (ghostty-theme-valid $ghostty) { exit 1 }
                    if not (gtk-theme-valid $gtk) { exit 1 }
                    if not (gtk-settings-valid $gtk_settings 3) { exit 1 }
                    if not (gtk-settings-valid $gtk_settings 4) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "gtk-theme-name=adw-gtk3\n") 3) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "gtk-application-prefer-dark-theme=true\n") 3) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "gtk-interface-color-scheme=2\n") 3) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "gtk-interface-color-scheme=2\n") 4) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "gtk-icon-theme-name=WhiteSur\n") 3) { exit 1 }
                    if (gtk-settings-valid ($gtk_settings + "not-an-assignment\n") 3) { exit 1 }
                    if (gtk-settings-valid $gtk_settings 5) { exit 1 }
                    if not (gtk-root-css-valid $gtk_root_css) { exit 1 }
                    if (gtk-root-css-valid "") { exit 1 }
                    if (gtk-root-css-valid ($gtk_root_css + "@import url(\"noctalia.css\");\n")) { exit 1 }
                    if (gtk-root-css-valid ($gtk_root_css + "window { color: red; }\n")) { exit 1 }
                    if not (helix-theme-valid $helix) { exit 1 }
                    if not (niri-theme-valid $niri) { exit 1 }
                    if not (qt-theme-valid $qt) { exit 1 }
                    if not (qtct-settings-valid $qt5_settings $qt5_color_path 5) { exit 1 }
                    if not (qtct-settings-valid $qt6_settings $qt6_color_path 6) { exit 1 }
                    if (qtct-settings-valid $qt5_settings $qt5_color_path 7) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "style=Fusion" "style=kvantum") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "custom_palette=true" "custom_palette=false") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "icon_theme=WhiteSur" "icon_theme=Adwaita") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "standard_dialogs=xdgdesktopportal" "standard_dialogs=default") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "fixed=\"Sarasa Term J,12,-1,5,50,0,0,0,0,0\"" "fixed=\"monospace,12,-1,5,50,0,0,0,0,0\"") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "general=\"Sarasa Gothic J,12,-1,5,50,0,0,0,0,0\"\n" "") $qt5_color_path 5) { exit 1 }
                    if (qtct-settings-valid $qt5_settings $qt6_color_path 5) { exit 1 }
                    if (qtct-settings-valid ($qt5_settings | str replace "style=Fusion\n\n[Fonts]" "style=Fusion\nstyle=Fusion\n\n[Fonts]") $qt5_color_path 5) { exit 1 }
                    if not (starship-theme-valid $starship) { exit 1 }
                    for invalid in ["" "{{ colors.primary.default.hex }}"] {
                      if (btop-theme-valid $invalid) { exit 1 }
                      if (ghostty-theme-valid $invalid) { exit 1 }
                      if (gtk-theme-valid $invalid) { exit 1 }
                      if (helix-theme-valid $invalid) { exit 1 }
                      if (niri-theme-valid $invalid) { exit 1 }
                      if (qt-theme-valid $invalid) { exit 1 }
                    }

                    let quote = (char single_quote)
                    let dark_theme_result = {
                      exit_code: 0,
                      stdout: $"($quote)adw-gtk3-dark($quote)\n",
                      stderr: ""
                    }
                    let dark_scheme_result = {
                      exit_code: 0,
                      stdout: $"($quote)prefer-dark($quote)\n",
                      stderr: ""
                    }
                    let light_theme_result = {
                      exit_code: 0,
                      stdout: $"($quote)adw-gtk3($quote)\n",
                      stderr: ""
                    }
                    let light_scheme_result = {
                      exit_code: 0,
                      stdout: $"($quote)prefer-light($quote)\n",
                      stderr: ""
                    }
                    let failed_gsettings = { exit_code: 1, stdout: "", stderr: "D-Bus unavailable" }
                    if (gtk-appearance-observation "active" true "dark" $dark_theme_result $dark_scheme_result).status != "PASS" { exit 1 }
                    if (gtk-appearance-observation "active" true "light" $light_theme_result $light_scheme_result).status != "PASS" { exit 1 }
                    if (gtk-appearance-observation "active" true "dark" $light_theme_result $dark_scheme_result).status != "FAIL" { exit 1 }
                    if (gtk-appearance-observation "inactive" true "dark" $dark_theme_result $dark_scheme_result).status != "UNPROVEN" { exit 1 }
                    if (gtk-appearance-observation "unobservable" true "dark" $dark_theme_result $dark_scheme_result).status != "UNPROVEN" { exit 1 }
                    if (gtk-appearance-observation "active" false "dark" $dark_theme_result $dark_scheme_result).status != "UNPROVEN" { exit 1 }
                    if (gtk-appearance-observation "active" true "dark" $failed_gsettings $dark_scheme_result).status != "UNPROVEN" { exit 1 }

                  let valid_receipt = {
                    schema: 1,
                    mode: "dark",
                    inspector_sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    frontier: ["bat:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"],
                    palette: {
                      primary: "#112233", on_primary: "#223344",
                      background: "#334455", on_background: "#445566",
                      surface: "#556677", on_surface: "#667788", error: "#778899"
                    }
                  }
                  if not (theme-apply-receipt-valid $valid_receipt) { exit 1 }
                  if (theme-apply-receipt-valid ($valid_receipt | upsert palette.error "unresolved")) { exit 1 }
                  if (theme-apply-receipt-valid []) { exit 1 }
                  let valid_bootstrap_status = {
                    schema: 1,
                    inspector_sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    receipt_sha256: "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
                    frontier: ["bat:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"]
                  }
                  if not (theme-bootstrap-status-valid $valid_bootstrap_status) { exit 1 }
                  if (theme-bootstrap-status-valid ($valid_bootstrap_status | upsert receipt_sha256 "stale")) { exit 1 }
                  if (theme-bootstrap-status-valid ($valid_bootstrap_status | upsert receipt_sha256 7)) { exit 1 }
                  let projection_receipt = (
                    $valid_receipt
                    | upsert palette.primary "#334455"
                    | upsert palette.background "#112233"
                    | upsert palette.on_background "#445566"
                    | upsert palette.surface "#556677"
                  )
                  if not (live-theme-projections-match-receipt $projection_receipt $vesktop $zed) { exit 1 }
                  if (live-theme-projections-match-receipt ($projection_receipt | upsert palette.background "#ffffff") $vesktop $zed) { exit 1 }
                  if (live-theme-projections-match-receipt $projection_receipt $vesktop ($zed | str replace "\"#112233\"" "\"#445566\"")) { exit 1 }
                  if (live-theme-projections-match-receipt $projection_receipt $vesktop ($zed | str replace "\"#112233\"" "\"#112233B6\"")) { exit 1 }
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
          neumann = neumann.config.system.build.toplevel;
          torvalds = torvalds.config.system.build.toplevel;
          turing = turing.config.system.build.toplevel;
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
