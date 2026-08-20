{ ... }:

{
  # Noctalia v5 merges config-directory TOML files lexically.  This portable
  # user-UI profile loads before Home Manager's generated config.toml, so the
  # latter keeps ownership of template topology and lockscreen policy.
  #
  # App-managed settings.toml remains per-host runtime state and intentionally
  # does not become a shared, store-backed file.
  xdg.configFile."noctalia/10-shared-ui.toml".source = ./noctalia/10-shared-ui.toml;
}
