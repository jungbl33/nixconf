{ nixIndexDatabaseHomeModule }:
{
  home-manager.users.jungblee = {
    imports = [ nixIndexDatabaseHomeModule ];

    # The prebuilt database module supplies both wrapped packages. Keep the
    # interactive fallback in the actual login shell instead of the Bash
    # trampoline or Fish completion dependency.
    programs.nix-index = {
      enable = true;
      enableBashIntegration = false;
      enableFishIntegration = false;
      enableZshIntegration = false;
      enableNushellIntegration = true;
    };
    programs.nix-index-database.comma.enable = true;

    # Re-evaluate the selected package against the current Nixpkgs reference
    # instead of retaining a realized store path until garbage collection.
    home.sessionVariables.COMMA_CACHING = "1";
  };
}
