# Wrapped CLI bundle for `nix shell github:jungbl33/nixconf#guest-cli` on
# external Nix machines: bakes Jungblee's portable CLI configs into wrapper
# invocations without modifying the host's $HOME or ~/.config.
{
  lib,
  pkgs,
  portableDotfiles,
}:
let
  languagePolicy = import ./home/language-policy.nix;

  zoxideInit = pkgs.runCommandLocal "guest-cli-zoxide-init.nu" { } ''
    ${lib.getExe pkgs.zoxide} init nushell > "$out"
  '';

  starshipInit = pkgs.runCommandLocal "guest-cli-starship-init.nu" { } ''
    ${lib.getExe pkgs.starship} init nu > "$out"
  '';

  # Wrapper-specific Nushell config uses the bundled store tools (zoxide,
  # starship, fzf) without touching the host's ~/.config/nushell.
  guestNuConfig = pkgs.writeText "guest-cli-config.nu" ''
    ${builtins.readFile ./home/apps/nushell-core.nu}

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

    alias cd = z
    alias cdi = zi
    alias jjbla = jj b l -a
  '';

  companionPackages =
    languagePolicy.sharedLanguageTools pkgs
    ++ (with pkgs; [
      bat
      btop
      carapace
      dust
      eza
      fastfetch-unwrapped
      fd
      fish
      fzf
      jj-starship
      lazygit
      ripgrep
      tree
      yazi
      zoxide
    ]);

  companionPath = lib.makeBinPath companionPackages;

  wrappedHx =
    pkgs.runCommandLocal "guest-cli-hx" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.helix)} "$out/bin/hx" \
          --set XDG_CONFIG_HOME ${lib.escapeShellArg "${portableDotfiles}/config"} \
          --prefix PATH : ${lib.escapeShellArg companionPath}
      '';

  wrappedTmux =
    pkgs.runCommandLocal "guest-cli-tmux" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.tmux)} "$out/bin/tmux" \
          --set TMUX_CONF ${lib.escapeShellArg "${portableDotfiles}/config/tmux/tmux.conf"} \
          --add-flag -f \
          --add-flag ${lib.escapeShellArg "${portableDotfiles}/config/tmux/tmux.conf"}
      '';

  wrappedJj =
    pkgs.runCommandLocal "guest-cli-jj" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.jujutsu)} "$out/bin/jj" \
          --set JJ_CONFIG ${lib.escapeShellArg "${portableDotfiles}/config/jj/config.toml"}
      '';

  wrappedJjui =
    pkgs.runCommandLocal "guest-cli-jjui" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.jjui)} "$out/bin/jjui" \
          --set JJ_CONFIG ${lib.escapeShellArg "${portableDotfiles}/config/jj/config.toml"} \
          --set JJUI_CONFIG_DIR ${lib.escapeShellArg "${portableDotfiles}/config/jjui"} \
          --prefix PATH : ${lib.escapeShellArg "${wrappedJj}/bin:${wrappedHx}/bin"}
      '';

  wrappedStarship =
    pkgs.runCommandLocal "guest-cli-starship" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.starship)} "$out/bin/starship" \
          --set STARSHIP_CONFIG ${lib.escapeShellArg "${portableDotfiles}/config/starship.toml"} \
          --prefix PATH : ${lib.escapeShellArg (lib.makeBinPath [ pkgs.jj-starship ])}
      '';

  wrappedNu =
    pkgs.runCommandLocal "guest-cli-nu" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
      ''
        mkdir -p "$out/bin"
        makeWrapper ${lib.escapeShellArg (lib.getExe pkgs.nushell)} "$out/bin/nu" \
          --set STARSHIP_CONFIG ${lib.escapeShellArg "${portableDotfiles}/config/starship.toml"} \
          --set JJ_CONFIG ${lib.escapeShellArg "${portableDotfiles}/config/jj/config.toml"} \
          --set JJUI_CONFIG_DIR ${lib.escapeShellArg "${portableDotfiles}/config/jjui"} \
          --set TMUX_CONF ${lib.escapeShellArg "${portableDotfiles}/config/tmux/tmux.conf"} \
          --prefix PATH : ${lib.escapeShellArg "${wrappedHx}/bin:${wrappedTmux}/bin:${wrappedJj}/bin:${wrappedJjui}/bin:${wrappedStarship}/bin:${companionPath}"} \
          --add-flag --config \
          --add-flag ${lib.escapeShellArg "${guestNuConfig}"}
      '';
in
pkgs.symlinkJoin {
  name = "guest-cli";
  paths = [
    wrappedHx
    wrappedTmux
    wrappedJj
    wrappedJjui
    wrappedStarship
    wrappedNu
  ]
  ++ companionPackages;
}
