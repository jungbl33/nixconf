{
  guestCli,
  lib,
  pkgs,
  portableDotfiles,
}:
let
  languagePolicy = import ../home/language-policy.nix;
  expectedTyRulesJson = builtins.toJSON languagePolicy.tySettings.configuration.rules;
in
pkgs.runCommand "portable-dotfiles-contract" { } ''
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg "${portableDotfiles}"} \
    ${lib.escapeShellArg expectedTyRulesJson} \
    ${lib.escapeShellArg "${../home/apps/jj-base.toml}"} <<'PY'
  import json
  import os
  import sys
  import tomllib
  from pathlib import Path

  root = Path(sys.argv[1])
  expected_ty_rules = json.loads(sys.argv[2])
  jj_base_src = Path(sys.argv[3])

  # Ensure guest-safe jj-base.toml carries zero personal identity or signing keys.
  jj_base_parsed = tomllib.loads(jj_base_src.read_text(encoding="utf-8"))
  assert "user" not in jj_base_parsed and "signing" not in jj_base_parsed, jj_base_parsed

  expected_files = [
      "README.md",
      "env.sh",
      "config/helix/config.toml",
      "config/helix/languages.toml",
      "config/jj/config.toml",
      "config/jjui/config.toml",
      "config/nushell/config.nu",
      "config/starship.toml",
      "config/tmux/tmux.conf",
  ]
  forbidden_tokens = [
      "/nix/store",
      "op-login",
      "OP_SESSION",
      "watchman",
      "ssh-ed25519",
      "git-sign-on-push",
  ]

  actual_files = sorted(
      str(p.relative_to(root)) for p in root.rglob("*") if not p.is_dir()
  )
  assert actual_files == sorted(expected_files), (actual_files, expected_files)

  for rel in expected_files:
      path = root / rel
      assert path.is_file() and not path.is_symlink(), f"must be materialized regular file: {rel}"
      text = path.read_text(encoding="utf-8")
      for token in forbidden_tokens:
          assert token not in text, f"forbidden token {token!r} leaked into {rel}"

  assert os.access(root / "env.sh", os.X_OK), "env.sh must be executable"

  for rel in (
      "config/helix/config.toml",
      "config/helix/languages.toml",
      "config/jj/config.toml",
      "config/jjui/config.toml",
      "config/starship.toml",
  ):
      parsed = tomllib.loads((root / rel).read_text(encoding="utf-8"))
      assert isinstance(parsed, dict) and parsed, rel

  helix_langs = tomllib.loads((root / "config/helix/languages.toml").read_text(encoding="utf-8"))
  assert helix_langs["language-server"]["ty"]["config"]["configuration"]["rules"] == expected_ty_rules

  jj_portable = tomllib.loads((root / "config/jj/config.toml").read_text(encoding="utf-8"))
  assert jj_portable["user"]["name"] == "jungblee" and "signing" not in jj_portable

  starship = tomllib.loads((root / "config/starship.toml").read_text(encoding="utf-8"))
  assert starship["custom"]["jj"]["shell"] == ["jj-starship"]
  PY

  # Exercise the 42-PC env.sh loader (both command mode and bash source mode).
  loaded_xdg="$(${pkgs.runtimeShell} ${portableDotfiles}/env.sh ${pkgs.runtimeShell} -c 'printf "%s\n" "$XDG_CONFIG_HOME"')"
  test "$loaded_xdg" = "${portableDotfiles}/config"
  sourced_cfg="$(${lib.getExe pkgs.bash} -c 'cd "$TMPDIR" && . "${portableDotfiles}/env.sh" && printf "%s|%s|%s\n" "$XDG_CONFIG_HOME" "$JJ_CONFIG" "$TMUX_CONF"')"
  test "$sourced_cfg" = "${portableDotfiles}/config|${portableDotfiles}/config/jj/config.toml|${portableDotfiles}/config/tmux/tmux.conf"

  # Exercise the portable Nushell config with an empty PATH to verify bare-host
  # non-Nix sessions do not fail when optional completers or zoxide are absent.
  mkdir -p "$TMPDIR/sub"
  env -i HOME="$TMPDIR" PATH="" ${lib.getExe pkgs.nushell} --no-config-file -c '
    source ${portableDotfiles}/config/nushell/config.nu
    if ($env.config.show_banner != false) {
      error make { msg: "show_banner was not disabled" }
    }
    cd ($env.HOME | path join "sub")
    if ($env.PWD != ($env.HOME | path join "sub")) {
      error make { msg: "built-in cd broke without zoxide" }
    }
    for cmd in [["git" "st"] ["ls" "-"] ["__zoxide_z" "foo"]] {
      let completions = (do $env.config.completions.external.completer $cmd)
      if ($completions | length) != 0 {
        error make { msg: $"unexpected completions with empty PATH for ($cmd)" }
      }
    }
  '

  # Exercise wrapped `guest-cli` against an empty $HOME and verify zero writes
  # to $HOME/.config while hx, jj, starship, tmux, and nu resolve bundled configs.
  guest_home="$TMPDIR/guest-home"
  mkdir -p "$guest_home/sub"
  env -i HOME="$guest_home" PATH="${guestCli}/bin:${lib.makeBinPath [ pkgs.coreutils ]}" \
    hx --health nix | ${pkgs.gnugrep}/bin/grep -Fq "nixd:"
  test "$(env -i HOME="$guest_home" PATH="${guestCli}/bin" jj config get ui.editor)" = "hx"
  test "$(env -i HOME="$guest_home" PATH="${guestCli}/bin" jj config get user.name)" = "jungblee"
  test "$(env -i HOME="$guest_home" PATH="${guestCli}/bin" jj config get signing.backend)" = "none"
  env -i HOME="$guest_home" PATH="${guestCli}/bin" jjui -version >/dev/null
  env -i HOME="$guest_home" PATH="${guestCli}/bin" starship print-config | ${pkgs.gnugrep}/bin/grep -Fq "jj-starship"

  tmux_sock="guest-cli-$$"
  env -i HOME="$guest_home" PATH="${guestCli}/bin:${lib.makeBinPath [ pkgs.coreutils ]}" \
    tmux -L "$tmux_sock" new-session -d -s s "sleep 10"
  env -i HOME="$guest_home" PATH="${guestCli}/bin:${lib.makeBinPath [ pkgs.coreutils ]}" \
    tmux -L "$tmux_sock" source-file -F '#{?#{!=:#{E:TMUX_CONF},},#{E:TMUX_CONF},#{?#{!=:#{E:XDG_CONFIG_HOME},},#{E:XDG_CONFIG_HOME},#{E:HOME}/.config}/tmux/tmux.conf}'
  env -i HOME="$guest_home" PATH="${guestCli}/bin" tmux -L "$tmux_sock" kill-server

  env -i HOME="$guest_home" PATH="${guestCli}/bin:${lib.makeBinPath [ pkgs.coreutils ]}" \
    nu -c '
      if ($env.config.show_banner != false) { error make { msg: "guest-cli nu banner" } }
      cd ($env.HOME | path join "sub")
      if ($env.PWD != ($env.HOME | path join "sub")) { error make { msg: "guest-cli nu cd" } }
    '
  test ! -e "$guest_home/.config/helix"
  test ! -e "$guest_home/.config/tmux"
  test ! -e "$guest_home/.config/jj"

  touch "$out"
''
