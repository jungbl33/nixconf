# Materialize a Nix-free XDG_CONFIG_HOME bundle from nixconf's app-colocated
# sources so non-Nix hosts (such as 42 cluster PCs or temporary servers) can
# consume Jungblee's CLI configurations without duplicating source files in main.
{ lib, pkgs }:
let
  languagePolicy = import ./home/language-policy.nix;
  promptPolicy = import ./home/prompt-policy.nix { };
  tomlFormat = pkgs.formats.toml { };

  helixLanguages = tomlFormat.generate "portable-helix-languages.toml" languagePolicy.helixLanguages;
  starshipConfig = tomlFormat.generate "portable-starship.toml" promptPolicy;

  # Combine guest-safe jj base ergonomics with Jungblee's personal identity
  # (omitting trusted-host SSH signing keys and watchman).
  jjPortableConfig = tomlFormat.generate "portable-jj-config.toml" (
    lib.recursiveUpdate (builtins.fromTOML (builtins.readFile ./home/apps/jj-base.toml)) (
      builtins.fromTOML (builtins.readFile ./home/apps/jj-identity.toml)
    )
  );

  nushellConfig = pkgs.writeText "portable-nushell-config.nu" ''
    ${builtins.readFile ./home/apps/nushell-core.nu}

    def --env y [...args] {
      let tmp = (mktemp -t "yazi-cwd.XXXXX")
      ^yazi ...$args --cwd-file $tmp
      let cwd = (open $tmp)
      if $cwd != "" and $cwd != $env.PWD {
        cd $cwd
      }
      rm -fp $tmp
    }

    def --env lg [...args] {
      $env.LAZYGIT_NEW_DIR_FILE = ("~/.lazygit/newdir" | path expand)
      ^lazygit ...$args
      if ($env.LAZYGIT_NEW_DIR_FILE | path exists) {
        cd (open $env.LAZYGIT_NEW_DIR_FILE)
        rm -f $env.LAZYGIT_NEW_DIR_FILE
      }
    }

    alias jjbla = jj b l -a
  '';

  envLoader = pkgs.writeText "portable-dotfiles-env.sh" ''
    #!/bin/sh
    # Load Jungblee's portable dotfiles on a non-Nix host without modifying ~/.config.
    #   Source in current shell: . /path/to/portable-dotfiles/env.sh
    #   Run a single command:    sh /path/to/portable-dotfiles/env.sh hx file.c
    if [ -n "''${BASH_SOURCE:-}" ]; then
      _pd_script="''${BASH_SOURCE[0]}"
    elif [ -n "''${ZSH_VERSION:-}" ]; then
      # shellcheck disable=SC2296
      _pd_script="''${(%):-%x}"
    else
      _pd_script="$0"
    fi
    _pd_dir="$(CDPATH="" cd -- "$(dirname -- "$_pd_script")" && pwd)"
    _pd_cfg="$_pd_dir/config"
    if [ ! -d "$_pd_cfg" ]; then
      printf 'env.sh: config directory not found at %s (run from the bundle directory or under bash/zsh)\n' "$_pd_cfg" >&2
      return 1 2>/dev/null || exit 1
    fi

    if [ "$#" -gt 0 ]; then
      exec env \
        XDG_CONFIG_HOME="$_pd_cfg" \
        STARSHIP_CONFIG="$_pd_cfg/starship.toml" \
        JJ_CONFIG="$_pd_cfg/jj/config.toml" \
        TMUX_CONF="$_pd_cfg/tmux/tmux.conf" \
        "$@"
    fi

    export XDG_CONFIG_HOME="$_pd_cfg"
    export STARSHIP_CONFIG="$_pd_cfg/starship.toml"
    export JJ_CONFIG="$_pd_cfg/jj/config.toml"
    export TMUX_CONF="$_pd_cfg/tmux/tmux.conf"
    unset _pd_script _pd_dir _pd_cfg
  '';

  readme = pkgs.writeText "portable-dotfiles-README.md" ''
    # Portable CLI Dotfiles

    Generated from `nixconf` (`nix build .#portable-dotfiles`) with all Nix store
    paths, SSH signing keys, filesystem-monitor hooks, and host-only helpers stripped.

    ## Included (`config/`)

    - `helix/config.toml`, `helix/languages.toml`
    - `jj/config.toml`, `jjui/config.toml`
    - `nushell/config.nu` (degrades gracefully when optional completers are absent)
    - `starship.toml`
    - `tmux/tmux.conf`

    ## Quick use on a non-Nix host

    Run one command without touching `~/.config`:

    ```sh
    sh ./env.sh hx file.c
    ```

    Or load for the current shell session:

    ```sh
    . ./env.sh
    ```
  '';
in
pkgs.runCommandLocal "portable-dotfiles" { } ''
  mkdir -p \
    "$out/config/helix" \
    "$out/config/jj" \
    "$out/config/jjui" \
    "$out/config/nushell" \
    "$out/config/tmux"

  cp -- ${lib.escapeShellArg "${readme}"} "$out/README.md"
  cp -- ${lib.escapeShellArg "${envLoader}"} "$out/env.sh"
  chmod 0755 "$out/env.sh"
  cp -- ${lib.escapeShellArg "${./home/apps/helix/config.toml}"} "$out/config/helix/config.toml"
  cp -- ${lib.escapeShellArg "${helixLanguages}"} "$out/config/helix/languages.toml"
  cp -- ${lib.escapeShellArg "${jjPortableConfig}"} "$out/config/jj/config.toml"
  cp -- ${lib.escapeShellArg "${./home/apps/jjui.toml}"} "$out/config/jjui/config.toml"
  cp -- ${lib.escapeShellArg "${nushellConfig}"} "$out/config/nushell/config.nu"
  cp -- ${lib.escapeShellArg "${starshipConfig}"} "$out/config/starship.toml"
  cp -- ${lib.escapeShellArg "${./home/apps/tmux.conf}"} "$out/config/tmux/tmux.conf"
  chmod -R u+w,go+rX,go-w "$out"
  chmod 0755 "$out/env.sh"
''
