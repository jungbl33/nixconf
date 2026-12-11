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
    ./apps/vesktop.nix
    # Small installation-only choices remain visible in this manifest.
    (
      {
        grokBotPackage,
        t3CodeDesktopPackage,
        pkgs,
        ...
      }:
      {
        programs.obsidian = {
          enable = true;
          cli.enable = true;
        };

        home.packages = with pkgs; [
          # Orion client; Local environment remains the user's app preference.
          t3CodeDesktopPackage
          grokBotPackage
          # Ritchie game-streaming client, alongside the shared Remmina client.
          moonlight-qt
          mission-center
          protonplus
          resources
          pwvucontrol
          p7zip
          wl-clipboard
        ];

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
