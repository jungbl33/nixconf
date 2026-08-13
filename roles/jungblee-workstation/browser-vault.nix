{
  userName,
  zenPackage,
}:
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
  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ userName ];
  };

  # The executable path and 1Password allowlist entry are derived from the
  # same package contract, so a browser rename cannot silently split them.
  environment.etc."1password/custom_allowed_browsers" = {
    text = "${browserProgram}\n";
    mode = "0444";
  };

  home-manager.users.${userName} = {
    home.packages = [ zenPackage ];
    wayland.windowManager.niri.settings.binds."Mod+B".spawn = [ browserExecutable ];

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
