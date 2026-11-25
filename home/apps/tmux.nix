{
  programs.tmux = {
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
      # palette managed by Noctalia on graphical workstations.
      set -g status-style 'fg=colour7,bg=colour0'
      set -g status-left '#[bold] #S '
      set -g status-right ' %Y-%m-%d %H:%M '
      setw -g window-status-format ' #I:#W '
      setw -g window-status-current-format '#[bold,reverse] #I:#W '
    '';
  };

}
