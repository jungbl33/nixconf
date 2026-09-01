{ ... }:

{
  # Noctalia v5 merges config-directory TOML files lexically.  This portable
  # user-UI profile loads before Home Manager's generated config.toml. Those
  # files provide shared defaults; Noctalia's later app-managed settings layer
  # remains the final runtime override.
  #
  # App-managed settings.toml remains per-host runtime state and intentionally
  # does not become a shared, store-backed file.
  xdg.configFile."noctalia/10-shared-ui.toml".source = ./noctalia/10-shared-ui.toml;
}
