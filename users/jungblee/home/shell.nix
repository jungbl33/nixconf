{ lib, pkgs, ... }:
{
  imports = [ ./fzf.nix ];

  # Fish is an implementation dependency of the Nushell completer, not a
  # second interactive shell policy.
  home.packages = [ pkgs.fish ];

  # Bash is only a user-scoped login trampoline. Program integrations belong
  # to Nushell and must not make the trampoline stateful.
  home.shell.enableBashIntegration = false;

  programs = {
    bash = {
      enable = true;
      enableCompletion = false;
      initExtra = lib.mkBefore ''
        # Home Manager has already returned from non-interactive Bash above.
        # From Nushell, use `bash --norc` when an explicit recovery shell is
        # needed without re-entering this trampoline.
        # Start Nushell only for a human interactive terminal. Zed and other
        # tools may start interactive Bash without a TTY to capture the login
        # environment.
        if [[ -t 0 && -t 1 && -z "''${BASH_EXECUTION_STRING-}" && "''${TERM-}" != dumb ]]; then
          exec ${lib.getExe pkgs.nushell}
        fi
      '';
    };

    carapace = {
      enable = true;
      # The generated integration installs a second external completer. The
      # dispatcher below is the single owner of Nushell completion policy.
      enableNushellIntegration = false;
    };

    # Nushell is the sole interactive owner of directory transitions. Keep the
    # Bash trampoline and Fish completion helper free of direnv hooks.
    direnv = {
      enable = true;
      enableBashIntegration = false;
      enableFishIntegration = false;
      enableNushellIntegration = true;
      enableZshIntegration = false;
      nix-direnv.enable = true;
    };

    eza.enable = true;

    nushell = {
      enable = true;

      shellAliases = {
        # Keep the main attach-or-create workflow under one short command.
        a = "tmux new-session -A -s main";
        tn = "tmux new-session -A -s";
        cd = "z";
        cdi = "zi";
        nano = "hx";
        vi = "hx";
        vim = "hx";
      };

      extraConfig = ''
        def l [...args] {
          ls ...(if ($args | is-empty) { ["."] } else { $args })
          | sort-by type name -i
        }

        def ll [...args] {
          ls -l ...(if ($args | is-empty) { ["."] } else { $args })
          | sort-by type name -i
        }

        def la [...args] {
          ls -a ...(if ($args | is-empty) { ["."] } else { $args })
          | sort-by type name -i
        }

        def lla [...args] {
          ls -la ...(if ($args | is-empty) { ["."] } else { $args })
          | sort-by type name -i
        }

        $env.CARAPACE_BRIDGES = "fish,bash"
        $env.CARAPACE_LENIENT = 1

        let carapace_completer = {|spans: list<string>|
          carapace $spans.0 nushell ...$spans | from json
        }

        let fish_completer = {|spans|
          ${lib.getExe pkgs.fish} --command $"complete '--do-complete=($spans | str replace --all "'" "\\'" | str join ' ')'"
          | from tsv --flexible --noheaders --no-infer
          | rename value description
          | update value {|row|
            let value = $row.value
            let need_quote = [
              '\'
              ','
              '['
              ']'
              '('
              ')'
              ' '
              '\t'
              "'"
              '"'
              '`'
            ] | any { $in in $value }

            if ($need_quote and ($value | path exists)) {
              let expanded_path = if ($value starts-with ~) {
                $value | path expand --no-symlink
              } else {
                $value
              }

              let escaped_path = $expanded_path | str replace --all '"' '\"'
              $'"($escaped_path)"'
            } else {
              $value
            }
          }
        }

        let zoxide_completer = {|spans|
          $spans
          | skip 1
          | zoxide query -l ...$in
          | lines
          | where {|path| $path != $env.PWD }
        }

        let multiple_completers = {|place|
          # Completion providers always receive command words.
          let spans = match $place {
            {command: $command} => $command
            _ => $place
          }
          match $spans.0 {
            __zoxide_z | __zoxide_zi => $zoxide_completer
            git | nu => $fish_completer
            _ => $carapace_completer
          } | do $in $spans
        }

        $env.config.show_banner = false
        $env.config.completions.case_sensitive = false
        $env.config.completions.quick = true
        $env.config.completions.partial = true
        $env.config.completions.algorithm = "fuzzy"
        $env.config.completions.external.enable = true
        $env.config.completions.external.max_results = 100
        $env.config.completions.external.completer = $multiple_completers
      '';
    };

    starship = {
      enable = true;
      enableBashIntegration = false;
      enableNushellIntegration = true;
      settings = { };
      presets = [ ];
    };

    tmux = {
      enable = true;
      baseIndex = 1;
      clock24 = true;
      customPaneNavigationAndResize = true;
      escapeTime = 0;
      focusEvents = true;
      historyLimit = 100000;
      keyMode = "vi";
      mouse = true;
      prefix = "C-a";
      terminal = "tmux-256color";

      extraConfig = ''
        set -g renumber-windows on
        set -g detach-on-destroy off
        set -g set-titles on
        set -g set-titles-string '#S:#W'

        # Preserve terminal capabilities through the tmux boundary. This lets
        # Helix and other TUI applications use true colour and OSC 52.
        set -g set-clipboard on
        set -g allow-passthrough on
        set -as terminal-features ',xterm-ghostty:RGB:clipboard'

        # New workspaces inherit the active pane's directory.
        unbind %
        unbind '"'
        bind | split-window -h -c '#{pane_current_path}'
        bind - split-window -v -c '#{pane_current_path}'
        bind c new-window -c '#{pane_current_path}'
        bind r source-file ~/.config/tmux/tmux.conf \; display-message 'tmux config reloaded'

        # Keep the status line useful without taking ownership of the terminal
        # palette managed by Noctalia on Torvalds.
        set -g status-style 'fg=colour7,bg=colour0'
        set -g status-left '#[bold] #S '
        set -g status-right ' %Y-%m-%d %H:%M '
        setw -g window-status-format ' #I:#W '
        setw -g window-status-current-format '#[bold,reverse] #I:#W '
      '';
    };

    yazi = {
      enable = true;
      shellWrapperName = "y";
      enableNushellIntegration = true;
    };

    zoxide = {
      enable = true;
      enableNushellIntegration = true;
    };
  };
}
