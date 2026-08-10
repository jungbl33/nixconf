{
  appearance,
  noctaliaPackage,
}:
{
  imports = [
    ./session.nix
    (import ./dynamic-theme.nix { inherit appearance noctaliaPackage; })
    ./apps.nix
    ./development.nix
    ./remote-access.nix
  ];
}
