{
  disabledModules = [ "programs/noctalia" ];

  imports = [
    ./desktop/noctalia.nix
    ./desktop/niri.nix
    ./apps/ghostty.nix
    ./apps/luciole.nix
    ./desktop/toolkits.nix
    ./desktop/appearance.nix
    ./apps/btop.nix
    ./apps/starship.nix
    ./apps/helix/desktop.nix
    ./apps/mail.nix
    ./apps/vesktop.nix
    # Small installation-only choices remain visible in this manifest.
    (
      {
        grokBotPackage,
        lib,
        pkgs,
        t3CodeDesktopPackage,
        ...
      }:
      let
        hostSetupGrokBot = import ../profiles/grok-bot-setup.nix {
          inherit lib pkgs grokBotPackage;
          routingPolicy = "off";
        };
        # Temporary workaround for NixOS/nixpkgs#607267 (4f79413b2a): Cargo 1.100
        # moved magpie-platform-linux's build directory under
        # build/magpie-platform-linux/. Remove once that fix reaches nixos-unstable.
        missionCenter = pkgs.mission-center.overrideAttrs (old: {
          postPatch =
            builtins.replaceStrings
              [ "build/subprojects/magpie/src/debug/build/native/nvtop-src" ]
              [ "build/subprojects/magpie/src/debug/build/magpie-platform-linux/native/nvtop-src" ]
              (old.postPatch or "");
        });
      in
      {
        programs.obsidian = {
          enable = true;
          cli.enable = true;
        };

        home.packages = [
          hostSetupGrokBot
        ]
        ++ (with pkgs; [
          # T3 Code desktop client; t3-workstation-prepare-runtime disables Local environment.
          t3CodeDesktopPackage
          grokBotPackage
          # Ritchie game-streaming client, alongside the shared SDL3 FreeRDP client.
          moonlight-qt
          beeper
          telegram-desktop
          missionCenter
          protonplus
          resources
          pwvucontrol
          p7zip
          wl-clipboard
        ]);

        xdg.mimeApps.defaultApplications = {
          "x-scheme-handler/grokbot" = [ "grok-bot.desktop" ];
          "x-scheme-handler/sand" = [ "grok-bot.desktop" ];
        };
      }
    )
    ./apps/zed/desktop.nix
    ./desktop/remote-access.nix
  ];
}
