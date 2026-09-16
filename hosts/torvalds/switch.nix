{ ... }:
{
  # Work around switch-to-configuration racing the greeter's user-manager exit.
  # Keep this host-local until the pinned nixpkgs handles logout during activation.
  nixpkgs.overlays = [
    (_final: prev: {
      switch-to-configuration-ng = prev.switch-to-configuration-ng.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./switch-user-logout.patch ];
      });
    })
  ];
}
