{
  appearance,
  noctaliaPackage,
}:
{
  imports = [
    ./session.nix
    (import ./dynamic-theme.nix { inherit appearance noctaliaPackage; })
    ./apps.nix
    (import ./development.nix { inherit appearance; })
    ./remote-access.nix
  ];
}
