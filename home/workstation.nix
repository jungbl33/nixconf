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
        pkgs,
        t3CodeDesktopPackage,
        ...
      }:
      {
        programs.obsidian = {
          enable = true;
          cli.enable = true;
        };

        home.packages = with pkgs; [
          # T3 Code desktop client; t3-workstation-prepare-runtime disables Local environment.
          t3CodeDesktopPackage
          # Ritchie game-streaming client, alongside the shared SDL3 FreeRDP client.
          moonlight-qt
          beeper
          telegram-desktop
          mission-center
          protonplus
          resources
          pwvucontrol
          p7zip
          wl-clipboard
        ];
      }
    )
    ./apps/zed/desktop.nix
    ./desktop/remote-access.nix
  ];
}
