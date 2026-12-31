{ nixIndexDatabaseNixosModule }:
{
  imports = [ nixIndexDatabaseNixosModule ];

  # The prebuilt database module supplies both wrapped packages system-wide.
  # Keep the interactive fallback in Nushell (wired by hjem/base.nix when
  # programs.nix-index.enable is true) instead of the Bash trampoline or Fish
  # completion dependency.
  programs.nix-index = {
    enable = true;
    enableBashIntegration = false;
    enableFishIntegration = false;
    enableZshIntegration = false;
  };
  programs.nix-index-database.comma.enable = true;
}
