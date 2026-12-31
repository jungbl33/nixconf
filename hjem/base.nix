# Persona-neutral Hjem base environment shared by interactive accounts
# (including future ephemeral guest accounts). Keep operator-specific identity,
# signing keys, SSH agent forwarding, and personal tools out of this module.
{
  config,
  hjem-lib,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  languagePolicy = import ../home/language-policy.nix;
  promptPolicy = import ../home/prompt-policy.nix { };
  tomlFormat = pkgs.formats.toml { };

  zoxideInit = pkgs.runCommandLocal "zoxide-init.nu" { } ''
    ${lib.getExe pkgs.zoxide} init nushell > "$out"
  '';

  starshipInit = pkgs.runCommandLocal "starship-init.nu" { } ''
    ${lib.getExe pkgs.starship} init nu > "$out"
  '';

  sessionVarsMap = lib.mapAttrs (_: hjem-lib.toEnv) config.environment.sessionVariables;
  sessionVarsJson = pkgs.writeText "hjem-session-vars.json" (builtins.toJSON sessionVarsMap);

  escapeEnvD =
    value:
    lib.replaceStrings
      [
        "\\"
        "\""
        "\n"
      ]
      [
        "\\\\"
        "\\\""
        "\\n"
      ]
      value;

  # POSIX default-only loader so caller-supplied overrides (such as Ghostty's
  # STARSHIP_CONFIG or an explicit EDITOR=...) are never clobbered.
  loadEnvDefaults = pkgs.writeText "hjem-load-env-defaults.sh" (
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (
        name: value: "if [ -z \"\${${name}+x}\" ]; then export ${name}=${lib.escapeShellArg value}; fi"
      ) sessionVarsMap
    )
    + "\n"
  );

  helixLanguagesFile = tomlFormat.generate "helix-languages.toml" languagePolicy.helixLanguages;
  starshipConfigFile = tomlFormat.generate "starship.toml" promptPolicy;
in
{
  packages =
    languagePolicy.sharedLanguageTools pkgs
    ++ (with pkgs; [
      bat
      btop
      carapace
      direnv
      dust
      eza
      fastfetch-unwrapped
      fd
      # Fish is an implementation dependency of the Nushell completer, not a
      # second interactive shell policy.
      fish
      fzf
      helix
      jj-starship
      jjui
      jujutsu
      lazygit
      nushell
      python3
      ripgrep
      starship
      tmux
      tree
      yazi
      zoxide
    ]);

  environment.sessionVariables = {
    EDITOR = "hx";
    VISUAL = "hx";
    STARSHIP_CONFIG = lib.mkDefault "${config.xdg.config.directory}/starship.toml";
  }
  // lib.optionalAttrs (osConfig.programs.nix-index.enable or false) {
    # Re-evaluate the selected package against the current Nixpkgs reference
    # instead of retaining a realized store path until garbage collection.
    COMMA_CACHING = "1";
  };

  files = {
    ".profile".text = ''
      if [ -z "''${__HJEM_SESS_VARS_SOURCED-}" ]; then
        . ${lib.escapeShellArg (toString loadEnvDefaults)}
        export __HJEM_SESS_VARS_SOURCED=1
      fi
      export TMUX_TMPDIR="''${TMUX_TMPDIR:-''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}}"
    '';

    ".bash_profile".text = ''
      [[ -f ~/.profile ]] && . ~/.profile
      [[ -f ~/.bashrc ]] && . ~/.bashrc
    '';

    # Bash is only a user-scoped login trampoline. Explicit mkOrder 200 / 900
    # reserves middle ordering (e.g. 500) for account hooks such as forwarded
    # SSH agent setup before exec replaces Bash with Nushell.
    ".bashrc".text = lib.mkMerge [
      (lib.mkOrder 200 ''
        [[ $- == *i* ]] || return

        HISTFILESIZE=100000
        HISTSIZE=10000
        shopt -s histappend extglob globstar checkjobs

        if [[ -z "''${__HJEM_SESS_VARS_SOURCED-}" ]]; then
          . ${lib.escapeShellArg (toString loadEnvDefaults)}
          export __HJEM_SESS_VARS_SOURCED=1
        fi
        export TMUX_TMPDIR="''${TMUX_TMPDIR:-''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}}"
      '')
      (lib.mkOrder 900 ''
        # From Nushell, use `bash --norc` when an explicit recovery shell is
        # needed without re-entering this trampoline.
        # Start Nushell only for a human interactive terminal. Zed and other
        # tools may start interactive Bash without a TTY to capture the login
        # environment.
        if [[ -t 0 && -t 1 && -z "''${BASH_EXECUTION_STRING-}" && "''${TERM-}" != dumb ]]; then
          exec ${lib.getExe pkgs.nushell}
        fi
      '')
    ];
  };

  xdg.config.files = {
    "environment.d/10-hjem.conf".text =
      lib.concatStringsSep "\n" (
        lib.mapAttrsToList (name: value: ''${name}="${escapeEnvD value}"'') sessionVarsMap
      )
      + "\n";

    "direnv/lib/nix-direnv.sh".source = "${pkgs.nix-direnv}/share/nix-direnv/direnvrc";

    "helix/config.toml".source = lib.mkDefault ../home/apps/helix/config.toml;
    "helix/languages.toml".source = helixLanguagesFile;

    "jj/config.toml".source = ../home/apps/jj-base.toml;
    "jjui/config.toml".source = ../home/apps/jjui.toml;

    "starship.toml".source = lib.mkDefault starshipConfigFile;

    "tmux/tmux.conf".source = ../home/apps/tmux.conf;

    "nushell/env.nu".text = ''
      if ($env.__HJEM_SESS_VARS_SOURCED? | is-empty) {
        open --raw ${lib.escapeShellArg (toString sessionVarsJson)}
        | from json
        | items {|key, value| if ($key not-in $env) { [$key $value] } }
        | compact
        | into record
        | load-env
        $env.__HJEM_SESS_VARS_SOURCED = "1"
      }
      if ("TMUX_TMPDIR" not-in $env) and ("XDG_RUNTIME_DIR" in $env) {
        $env.TMUX_TMPDIR = $env.XDG_RUNTIME_DIR
      }
    '';

    "nushell/config.nu".text = ''
      ${builtins.readFile ../home/apps/nushell-core.nu}

      source ${zoxideInit}
      source ${starshipInit}
      source ${pkgs.fzf}/share/fzf/key-bindings.nu
      source ${pkgs.fzf}/share/fzf/completion.nu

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

      $env.config = ($env.config? | default {})
      $env.config.hooks = ($env.config.hooks? | default {})
      ${lib.optionalString (osConfig.programs.nix-index.enable or false) ''
        $env.config.hooks.command_not_found = (source ${osConfig.programs.nix-index.package}/etc/profile.d/command-not-found.nu)
      ''}
      $env.config.hooks.pre_prompt = (
        $env.config.hooks.pre_prompt?
        | default []
        | append {||
          let direnv = (
            ${lib.getExe pkgs.direnv} export json e> /dev/stderr
            | complete
            | get stdout
            | from json --strict
            | default {}
          )

          for key in ($direnv | columns) {
            if ($direnv | get $key) == null {
              hide-env --ignore-errors $key
            }
          }

          $direnv
          | items {|key, value|
            let value = do (
              {
                "PATH": {
                  from_string: {|s| $s | split row (char esep) | path expand --no-symlink }
                  to_string: {|v| $v | path expand --no-symlink | str join (char esep) }
                }
              }
              | merge ($env.ENV_CONVERSIONS? | default {})
              | get ([[value, optional, insensitive]; [$key, true, true] [from_string, true, false]] | into cell-path)
              | if ($in | is-empty) { {|x| $x} } else { $in }
            ) $value
            return [ $key $value ]
          }
          | where {|pair| $pair.1 != null }
          | into record
          | load-env
        }
      )

      alias cd = z
      alias cdi = zi
      alias jjbla = jj b l -a
    '';
  };
}
