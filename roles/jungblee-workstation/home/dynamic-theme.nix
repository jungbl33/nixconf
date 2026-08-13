{
  appearance,
  communityThemeIds,
  noctaliaPackage,
}:
{
  # Public capability boundary: Home Manager declares projection topology and
  # stable selectors; Noctalia owns live palette, mode, wallpaper, and leaves.
  imports = [
    (import ./theme {
      inherit appearance communityThemeIds noctaliaPackage;
    })
  ];
}
