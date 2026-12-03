{
  disabledModules = [ "programs/noctalia" ];

  imports = [
    ./desktop/noctalia.nix
    ./desktop/niri.nix
    ./apps/ghostty.nix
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
        lib,
        pkgs,
        t3CodeDesktopPackage,
        ...
      }:
      let
        hostSetupGrokBot = pkgs.writeShellApplication {
          name = "host-setup-grok-bot";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.jq
            pkgs.procps
          ];
          runtimeEnv = {
            GROK_BOT_BIN = lib.getExe grokBotPackage;
            ROUTING_POLICY = "off";
            USER_NAME = "jungblee";
          };
          text = builtins.readFile ../profiles/host-setup-grok-bot.sh;
        };
        hostSetupGuiApps = pkgs.writeShellApplication {
          name = "host-setup-gui-apps";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.procps
          ];
          text = builtins.readFile ../roles/jungblee-workstation/host-setup-gui-apps.sh;
        };
      in
      {
        programs.obsidian = {
          enable = true;
          cli.enable = true;
        };

        home.packages = [
          hostSetupGrokBot
          hostSetupGuiApps
        ]
        ++ (with pkgs; [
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
