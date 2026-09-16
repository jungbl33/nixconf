{ ... }:
{
  # Avoid stopping NetworkManager before activation. Changes still trigger a
  # single restart in the new configuration, rather than an early stop/late start.
  systemd.services.NetworkManager.stopIfChanged = false;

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
