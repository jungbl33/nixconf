{ zenPackage }:
{
  lib,
  ...
}:
let
  browserProgram =
    let
      mainProgram = zenPackage.meta.mainProgram or null;
    in
    if builtins.isString mainProgram && mainProgram != "" then
      mainProgram
    else
      throw "The trusted Zen package must declare meta.mainProgram.";
  browserExecutable = lib.getExe' zenPackage browserProgram;
  # The pinned Zen package uses nixpkgs' Firefox wrapper, which derives both
  # its launcher and desktop item names from this same main-program contract.
  browserDesktop = "${browserProgram}.desktop";
in
{
  # The executable path and 1Password allowlist entry are derived from the
  # same package contract, so a browser rename cannot silently split them.
  environment.etc."1password/custom_allowed_browsers" = {
    text = "${browserProgram}\n";
    # 1Password requires the allowlist to be writable by root, and only root.
    mode = "0644";
  };

  home-manager.users.jungblee = {
    home.packages = [ zenPackage ];
    wayland.windowManager.niri.settings = {
      binds = {
        "Mod+B" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Open Zen Browser";
          };
          spawn = [ browserExecutable ];
        };
        "Mod+Shift+B" = {
          _props = {
            repeat = false;
            hotkey-overlay-title = "Open Little Zen quick lookup";
          };
          # Route through Zen's external-link Little Zen setting so Linux/Wayland
          # gets a global Little Zen trigger despite ZenGlobalShortcuts being
          # Windows/macOS-only.
          spawn = [
            browserExecutable
            "https://www.google.com/ai"
          ];
        };
      };

      window-rule = lib.mkAfter [
        {
          # Little Zen is an ephemeral quick-lookup window; float it centered
          # above the current workspace instead of claiming a tiling column.
          match._props = {
            app-id = "^zen$";
            title = "(^|— )Little Zen$";
          };
          open-floating = true;
          default-column-width.proportion = 0.65;
          default-window-height.proportion = 0.78;
        }
      ];
    };

    xdg.mimeApps = {
      enable = true;
      defaultApplications = {
        "text/html" = [ browserDesktop ];
        "x-scheme-handler/http" = [ browserDesktop ];
        "x-scheme-handler/https" = [ browserDesktop ];
      };
    };
  };
}
