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
          # Ritchie game-streaming client, alongside the shared Remmina client.
          moonlight-qt
          telegram-desktop
          mission-center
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
