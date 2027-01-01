{
  grimoireHjemConfigJson,
  grimoireHjemEval,
  hjemCli,
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  getUserEnv = import ./user-env.nix { inherit lib; };
  fleetEnvs = [
    {
      name = "orion";
      env = getUserEnv orion;
    }
    {
      name = "neumann";
      env = getUserEnv neumann;
    }
    {
      name = "torvalds";
      env = getUserEnv torvalds;
    }
    {
      name = "turing";
      env = getUserEnv turing;
    }
  ];

  sshConfigs = map (entry: {
    inherit (entry) name;
    file = (entry.env.file ".ssh/config").source;
  }) fleetEnvs;

  findGrimoireBuild =
    entry:
    let
      pkg = lib.findFirst (candidate: lib.getName candidate == "grimoire-build") null entry.env.packages;
    in
    if pkg == null then
      throw "${entry.name} is missing the grimoire-build wrapper."
    else
      lib.getExe pkg;

  grimoireBuildBins = map findGrimoireBuild fleetEnvs;
  grimoireBuildExe = builtins.head grimoireBuildBins;
  allHostsShareWrapper = lib.all (bin: bin == grimoireBuildExe) grimoireBuildBins;

  grimoireCfg = grimoireHjemEval.config;
  grimoirePkgNames = map lib.getName grimoireCfg.packages;
  forbiddenGrimoirePackages = [
    "1password-cli"
    "antigravity-cli"
    "aven"
    "claude-code"
    "codex"
    "gh"
    "grimoire-build"
    "host-setup-ai"
    "host-setup-gh"
    "host-setup-onepassword"
    "t3code"
    "watchman"
  ];
  leakedGrimoirePackages = builtins.filter (
    name: builtins.elem name grimoirePkgNames
  ) forbiddenGrimoirePackages;
  requiredGrimoirePackages = [
    hjemCli
    pkgs.ghostty.terminfo
    pkgs.git
    pkgs.jjui
    pkgs.jujutsu
    pkgs.lazygit
    pkgs.nixd
    pkgs.nixfmt
    pkgs.osc
    pkgs.ruff
    pkgs.ty
  ];
  missingGrimoirePackages = builtins.filter (
    pkg: !(builtins.elem pkg grimoireCfg.packages)
  ) requiredGrimoirePackages;
  forbiddenGrimoireHomeFiles = [
    ".claude/CLAUDE.md"
    ".codex/AGENTS.md"
    ".gemini/AGENTS.md"
    ".ssh/config"
    ".ssh/rc"
  ];
  leakedGrimoireHomeFiles = builtins.filter (
    path: grimoireCfg.files ? ${path}
  ) forbiddenGrimoireHomeFiles;
  forbiddenGrimoireXdgFiles = [
    "jj/conf.d/20-signing.toml"
    "systemd/user/zed-settings-sync.service"
  ];
  leakedGrimoireXdgFiles = builtins.filter (
    path: grimoireCfg.xdg.config.files ? ${path}
  ) forbiddenGrimoireXdgFiles;

  # Mirror `nix profile install` conflict checks at build time so colliding
  # files between standalone packages fail in `nix flake check` rather than
  # on grimoire.
  grimoireProfileCollisionCheck = pkgs.buildEnv {
    name = "grimoire-hjem-profile-collision-check";
    paths = grimoireCfg.packages;
    ignoreCollisions = false;
  };

  grimoireProfile = grimoireCfg.files.".profile".source;
  grimoireBashrc = grimoireCfg.files.".bashrc".source;
  grimoireJjConfig = grimoireCfg.xdg.config.files."jj/config.toml".source;
  grimoireJjIdentity = grimoireCfg.xdg.config.files."jj/conf.d/10-identity.toml".source;
  grimoireHelixConfig = grimoireCfg.xdg.config.files."helix/config.toml".source;
  grimoireStarshipConfig = grimoireCfg.xdg.config.files."starship.toml".source;
  grimoireNuEnv = grimoireCfg.xdg.config.files."nushell/env.nu".source;
  grimoireNuConfig = grimoireCfg.xdg.config.files."nushell/config.nu".source;
  grimoireZedSettings = grimoireCfg.xdg.config.files."zed/settings.json".source;
  grimoireGitConfig = grimoireCfg.xdg.config.files."git/config".source;
in
assert allHostsShareWrapper;
assert grimoireCfg.enable;
assert grimoireCfg.user == "jungblee";
assert grimoireCfg.directory == "/home/jungblee";
assert !grimoireCfg.clobberFiles;
assert leakedGrimoirePackages == [ ];
assert missingGrimoirePackages == [ ];
assert leakedGrimoireHomeFiles == [ ];
assert leakedGrimoireXdgFiles == [ ];
pkgs.runCommand "grimoire-contract" { } ''
  # Ensure standalone package profile builds without file collisions and exposes
  # both the self-updating `hjem` CLI and Ghostty terminfo.
  test -x ${grimoireProfileCollisionCheck}/bin/hjem
  test -f ${grimoireProfileCollisionCheck}/share/terminfo/x/xterm-ghostty

  # Standalone Hjem boundary on shared club host `grimoire`.
  ${pkgs.gnugrep}/bin/grep -Fq '[[ -t 0 && -t 1 && -z "''${BASH_EXECUTION_STRING-}" && "''${TERM-}" != dumb ]]' ${grimoireBashrc}
  if ${pkgs.gnugrep}/bin/grep -Eq 'SSH_AUTH_SOCK|auth_sock' ${grimoireBashrc} ${grimoireProfile}; then
    echo "grimoire standalone shell init must not configure SSH agent forwarding" >&2
    exit 1
  fi
  for expected in 'editor = "hx"' 'stack = [' 'stage = [' 'restack = ['; do
    ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" ${grimoireJjConfig}
  done
  ${pkgs.gnugrep}/bin/grep -Fq 'jungblee@student.42gyeongsan.kr' ${grimoireJjIdentity}
  if ${pkgs.gnugrep}/bin/grep -Eq 'signing|git-sign-on-push|push-main|fsmonitor|watchman' ${grimoireJjConfig} ${grimoireJjIdentity}; then
    echo "grimoire standalone jj config must omit SSH signing and watchman" >&2
    exit 1
  fi
  ${pkgs.gnugrep}/bin/grep -Fq '/bin/osc' ${grimoireHelixConfig}
  ${pkgs.gnugrep}/bin/grep -Fq '"paste"' ${grimoireHelixConfig}
  ${pkgs.gnugrep}/bin/grep -Fq '"copy"' ${grimoireHelixConfig}
  ${pkgs.gnugrep}/bin/grep -Fq 'jj-starship' ${grimoireStarshipConfig}
  ${pkgs.gnugrep}/bin/grep -Fq 'jjbla' ${grimoireNuConfig}
  if ${pkgs.gnugrep}/bin/grep -Eq 'op-login|OP_SESSION_my' ${grimoireNuConfig}; then
    echo "grimoire standalone nushell config must omit 1Password helpers" >&2
    exit 1
  fi
  for expected in '"nixd"' '"nixfmt"' '"ty"' '"ruff"'; do
    ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" ${grimoireZedSettings}
  done
  ${pkgs.gnugrep}/bin/grep -Fq 'jungblee@student.42gyeongsan.kr' ${grimoireGitConfig}

  # Exercise the real `hjem standalone` CLI lifecycle (`switch`, `rollback`,
  # `expire-generations`, clobber protection), `jj`, `git`, `tmux`, Bash, and
  # Nushell environment loading in an isolated fake $HOME.
  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg "${grimoireHjemConfigJson}"} \
    ${lib.escapeShellArg (lib.getExe hjemCli)} \
    ${lib.escapeShellArg (lib.getExe pkgs.jujutsu)} \
    ${lib.escapeShellArg (lib.getExe pkgs.git)} \
    ${lib.escapeShellArg (lib.getExe pkgs.tmux)} \
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import json
  import os
  import subprocess
  import sys
  import tempfile
  import tomllib
  from pathlib import Path

  cfg_json_path, hjem_bin, jj_bin, git_bin, tmux_bin, runtime_shell = sys.argv[1:]
  cfg_data = json.loads(Path(cfg_json_path).read_text(encoding="utf-8"))
  assert cfg_data["manifest"]["version"] == 3, cfg_data["manifest"]
  assert len(cfg_data["manifest"]["files"]) >= 12, len(cfg_data["manifest"]["files"])
  assert len(cfg_data["packages"]) >= 25, len(cfg_data["packages"])

  with tempfile.TemporaryDirectory(prefix="grimoire-hjem-") as tmp:
      root = Path(tmp)
      fake_home = root / "home"
      fake_home.mkdir()
      state_dir = root / "state"
      stubs = root / "stubs"
      stubs.mkdir()

      # Sandbox has no Nix daemon: stub `nix` (profile install) and `nix-store`
      # (--add-root) while running the real `hjem` standalone CLI binary.
      nix_store_stub = stubs / "nix-store"
      nix_store_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$@" <<\'EOF\'\n'
          'import pathlib, sys\n'
          'argv = sys.argv[1:]\n'
          'if "--add-root" in argv:\n'
          '    root_link = pathlib.Path(argv[argv.index("--add-root") + 1])\n'
          '    target = argv[-1]\n'
          '    root_link.parent.mkdir(parents=True, exist_ok=True)\n'
          '    if root_link.exists() or root_link.is_symlink():\n'
          '        root_link.unlink()\n'
          '    root_link.symlink_to(target)\n'
          'EOF\n'
      )
      nix_store_stub.chmod(0o700)

      nix_stub = stubs / "nix"
      nix_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$@" <<\'EOF\'\n'
          'import json, os, pathlib, sys\n'
          'argv = sys.argv[1:]\n'
          'if argv[:2] == ["eval", "--json"]:\n'
          '    # Return the target standalone config JSON wrapped in Hjem\'s eval envelope.\n'
          '    cfg_path = pathlib.Path(os.environ["GRIMOIRE_TEST_FLAKE_CFG"])\n'
          '    val = json.loads(cfg_path.read_text(encoding="utf-8"))\n'
          '    print(json.dumps({"value": val, "context": {}}))\n'
          'elif argv[:2] == ["build", "--no-link"]:\n'
          '    pass\n'
          'elif argv[:2] == ["profile", "install"] and "--profile" in argv:\n'
          '    if os.environ.get("GRIMOIRE_TEST_PROFILE_FAIL") == "1":\n'
          '        sys.stderr.write("simulated nix profile install failure\\n")\n'
          '        sys.exit(1)\n'
          '    prof = pathlib.Path(argv[argv.index("--profile") + 1])\n'
          '    pkgs = argv[argv.index("--profile") + 2:]\n'
          '    target_dir = prof.parent / (prof.name + "-1-link")\n'
          '    (target_dir / "bin").mkdir(parents=True, exist_ok=True)\n'
          '    (target_dir / "packages.list").write_text("\\n".join(pkgs) + "\\n")\n'
          '    if prof.exists() or prof.is_symlink():\n'
          '        prof.unlink()\n'
          '    prof.symlink_to(target_dir)\n'
          'else:\n'
          '    sys.stderr.write(f"unexpected nix stub invocation: {argv!r}\\n")\n'
          '    sys.exit(2)\n'
          'EOF\n'
      )
      nix_stub.chmod(0o700)

      # Pre-populate legacy Home Manager symlinks and mutable zed settings.json
      # to exercise one-time HM -> Hjem standalone cutover.
      hm_old = root / "old-hm"
      for rel in (".bashrc", ".profile", ".config/helix/config.toml", ".config/tmux/tmux.conf"):
          src = hm_old / rel
          src.parent.mkdir(parents=True, exist_ok=True)
          src.write_text("legacy-hm\n", encoding="utf-8")
          dst = fake_home / rel
          dst.parent.mkdir(parents=True, exist_ok=True)
          dst.symlink_to(src)
      zed_old = fake_home / ".config/zed/settings.json"
      zed_old.parent.mkdir(parents=True, exist_ok=True)
      zed_old.write_text('{"legacy_zed": true}\n', encoding="utf-8")

      rewritten_files = []
      for entry in cfg_data["manifest"]["files"]:
          item = dict(entry)
          assert item["target"].startswith("/home/jungblee/"), item
          item["target"] = str(fake_home / item["target"].removeprefix("/home/jungblee/"))
          rewritten_files.append(item)

      v1_cfg_json = root / "v1-hjem.json"
      v1_cfg_json.write_text(
          json.dumps({"manifest": {"version": 3, "files": rewritten_files}, "packages": cfg_data["packages"]}),
          encoding="utf-8",
      )

      env = {
          **os.environ,
          "HOME": str(fake_home),
          "PATH": f"{stubs}:{os.environ['PATH']}",
          "GRIMOIRE_TEST_FLAKE_CFG": str(v1_cfg_json),
      }

      # 1. Verify `--store-path` rejects non-/nix/store paths, then run initial
      #    standalone switch via `--flake` so package installation (`packages.json`,
      #    `nix profile install`, `current-profile`) is exercised end to end.
      bad_sp = subprocess.run(
          [hjem_bin, "standalone", "switch", "--store-path", str(v1_cfg_json), "--state-dir", str(state_dir)],
          env=env,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert bad_sp.returncode != 0 and "nix store" in (bad_sp.stdout + bad_sp.stderr).lower(), bad_sp

      sw1 = subprocess.run(
          [hjem_bin, "standalone", "switch", "--flake", "path:test", "--flake-attr", 'hjemConfigurations."jungblee@grimoire"', "--state-dir", str(state_dir)],
          env=env,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert sw1.returncode == 0, (sw1.stdout, sw1.stderr)
      gen1 = (state_dir / "current-generation").read_text(encoding="utf-8").strip()
      assert (state_dir / "current-profile").is_symlink()
      assert (state_dir / "current-profile").resolve() == (state_dir / "generations" / gen1 / "profile").resolve()
      gen1_pkgs = json.loads((state_dir / "generations" / gen1 / "packages.json").read_text(encoding="utf-8"))
      assert gen1_pkgs == cfg_data["packages"], (len(gen1_pkgs), len(cfg_data["packages"]))
      assert (state_dir / "generations" / gen1 / "profile" / "packages.list").read_text(encoding="utf-8").splitlines() == cfg_data["packages"]
      assert (fake_home / ".config/zed/.backup-settings.json").read_text(encoding="utf-8") == '{"legacy_zed": true}\n'
      for rel in (
          ".profile",
          ".bash_profile",
          ".bashrc",
          ".config/environment.d/10-hjem.conf",
          ".config/environment.d/20-hjem-standalone.conf",
          ".config/git/config",
          ".config/helix/config.toml",
          ".config/helix/languages.toml",
          ".config/jj/config.toml",
          ".config/jj/conf.d/10-identity.toml",
          ".config/jjui/config.toml",
          ".config/nushell/config.nu",
          ".config/nushell/env.nu",
          ".config/starship.toml",
          ".config/tmux/tmux.conf",
          ".config/zed/settings.json",
      ):
          p = fake_home / rel
          assert p.is_symlink(), f"expected symlink at {rel}"
          assert "old-hm" not in os.readlink(p), f"legacy HM symlink not replaced: {rel}"

      # Verify Helix TOML, Zed JSON, real `jj`, real `git`, and real `tmux`.
      helix_cfg = tomllib.loads((fake_home / ".config/helix/config.toml").read_text(encoding="utf-8"))
      assert helix_cfg["editor"]["clipboard-provider"]["custom"]["yank"]["args"] == ["paste"]
      assert helix_cfg["editor"]["clipboard-provider"]["custom"]["paste"]["args"] == ["copy"]
      zed_cfg = json.loads((fake_home / ".config/zed/settings.json").read_text(encoding="utf-8"))
      assert "nixd" in zed_cfg["languages"]["Nix"]["language_servers"]
      assert "ty" in zed_cfg["languages"]["Python"]["language_servers"]

      tool_env = {
          "HOME": str(fake_home),
          "XDG_CONFIG_HOME": str(fake_home / ".config"),
          "PATH": os.environ["PATH"],
      }
      assert subprocess.check_output([jj_bin, "config", "get", "ui.editor"], env=tool_env, text=True).strip() == "hx"
      assert subprocess.check_output([jj_bin, "config", "get", "user.name"], env=tool_env, text=True).strip() == "jungblee"
      assert subprocess.check_output([jj_bin, "config", "get", "user.email"], env=tool_env, text=True).strip() == "jungblee@student.42gyeongsan.kr"
      for key, expected in (("signing.backend", "none"), ("fsmonitor.backend", "none")):
          val = subprocess.check_output([jj_bin, "config", "get", key], env=tool_env, text=True).strip()
          assert val == expected, (key, val, expected)

      assert subprocess.check_output([git_bin, "config", "--get", "user.name"], env=tool_env, text=True).strip() == "jungblee"
      assert subprocess.check_output([git_bin, "config", "--get", "user.email"], env=tool_env, text=True).strip() == "jungblee@student.42gyeongsan.kr"

      tmux_sock = f"grimoire-hjem-{os.getpid()}"
      try:
          subprocess.run(
              [tmux_bin, "-L", tmux_sock, "-f", str(fake_home / ".config/tmux/tmux.conf"), "new-session", "-d", "-s", "t", "sleep 10"],
              env=tool_env,
              check=True,
          )
      finally:
          subprocess.run([tmux_bin, "-L", tmux_sock, "kill-server"], env=tool_env, capture_output=True)

      # 2. Switch to v2, verify clobber protection, simulated mid-switch package
      #    install failure + retry, rollback switching both files & current-profile,
      #    and expire-generations.
      v2_starship = root / "v2-starship.toml"
      v2_starship.write_text("add_newline = false\n", encoding="utf-8")
      v2_files = []
      for item in rewritten_files:
          copy_item = dict(item)
          if copy_item["target"].endswith("/starship.toml"):
              copy_item["source"] = str(v2_starship)
          v2_files.append(copy_item)
      v2_pkgs = cfg_data["packages"][:-1]
      v2_cfg_json = root / "v2-hjem.json"
      v2_cfg_json.write_text(
          json.dumps({"manifest": {"version": 3, "files": v2_files}, "packages": v2_pkgs}),
          encoding="utf-8",
      )
      env_v2 = {**env, "GRIMOIRE_TEST_FLAKE_CFG": str(v2_cfg_json)}

      # Locally modified managed file must block clobber=false switch.
      starship_dst = fake_home / ".config/starship.toml"
      starship_dst.unlink()
      starship_dst.write_text("# user edit\n", encoding="utf-8")
      blocked = subprocess.run(
          [hjem_bin, "standalone", "switch", "--flake", "path:test", "--flake-attr", 'hjemConfigurations."jungblee@grimoire"', "--state-dir", str(state_dir)],
          env=env_v2,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert blocked.returncode != 0, (blocked.stdout, blocked.stderr)
      assert starship_dst.read_text(encoding="utf-8") == "# user edit\n"

      # Restore managed symlink, simulate a mid-switch `nix profile install`
      # failure (proving current/manifest.json diverges from current-generation),
      # then verify retry succeeds cleanly and re-aligns generation + profile.
      starship_dst.unlink()
      starship_dst.symlink_to(next(f["source"] for f in rewritten_files if f["target"].endswith("/starship.toml")))
      failed_prof = subprocess.run(
          [hjem_bin, "standalone", "switch", "--flake", "path:test", "--flake-attr", 'hjemConfigurations."jungblee@grimoire"', "--state-dir", str(state_dir)],
          env={**env_v2, "GRIMOIRE_TEST_PROFILE_FAIL": "1"},
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert failed_prof.returncode != 0, (failed_prof.stdout, failed_prof.stderr)
      assert (state_dir / "current-generation").read_text(encoding="utf-8").strip() == gen1
      assert (state_dir / "current/manifest.json").read_bytes() != (state_dir / "generations" / gen1 / "manifest.json").read_bytes()

      sw2 = subprocess.run(
          [hjem_bin, "standalone", "switch", "--flake", "path:test", "--flake-attr", 'hjemConfigurations."jungblee@grimoire"', "--state-dir", str(state_dir)],
          env=env_v2,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert sw2.returncode == 0, (sw2.stdout, sw2.stderr)
      gen2 = (state_dir / "current-generation").read_text(encoding="utf-8").strip()
      assert gen2 != gen1
      assert (state_dir / "current/manifest.json").read_bytes() == (state_dir / "generations" / gen2 / "manifest.json").read_bytes()
      assert (state_dir / "current-profile").resolve() == (state_dir / "generations" / gen2 / "profile").resolve()
      assert len((state_dir / "current-profile" / "packages.list").read_text(encoding="utf-8").splitlines()) == len(v2_pkgs)
      assert starship_dst.read_text(encoding="utf-8") == "add_newline = false\n"

      # Explicit rollback to gen1 (bypassing any leftover failed generation dir)
      # restores both files and the gen1 package profile.
      rb = subprocess.run(
          [hjem_bin, "standalone", "rollback", "--generation", gen1, "--state-dir", str(state_dir)],
          env=env,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert rb.returncode == 0, (rb.stdout, rb.stderr)
      assert (state_dir / "current-generation").read_text(encoding="utf-8").strip() == gen1
      assert (state_dir / "current-profile").resolve() == (state_dir / "generations" / gen1 / "profile").resolve()
      assert len((state_dir / "current-profile" / "packages.list").read_text(encoding="utf-8").splitlines()) == len(cfg_data["packages"])
      assert "jj-starship" in starship_dst.read_text(encoding="utf-8")

      # Switching forward to gen3 lets `--keep-last 1` prune older generations
      # (including any partial directory) while preserving the active generation.
      sw3 = subprocess.run(
          [hjem_bin, "standalone", "switch", "--flake", "path:test", "--flake-attr", 'hjemConfigurations."jungblee@grimoire"', "--state-dir", str(state_dir)],
          env=env_v2,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert sw3.returncode == 0, (sw3.stdout, sw3.stderr)
      exp = subprocess.run(
          [hjem_bin, "standalone", "expire-generations", "--keep-last", "1", "--state-dir", str(state_dir)],
          env=env,
          capture_output=True,
          text=True,
          timeout=15,
      )
      assert exp.returncode == 0, (exp.stdout, exp.stderr)
      gens = subprocess.check_output(
          [hjem_bin, "standalone", "generations", "--state-dir", str(state_dir)],
          env=env,
          text=True,
      ).strip().splitlines()
      assert len(gens) == 1, gens
  PY

  # Verify POSIX .profile and Nushell env.nu prepend standalone current-profile/bin
  # and share/terminfo idempotently, override NixOS's inherited EDITOR=nano default
  # to hx while preserving explicit overrides (EDITOR=vim), and preserve trailing ':'.
  env -i HOME="$TMPDIR" XDG_RUNTIME_DIR="/run/user/1234" PATH="/usr/bin" EDITOR="nano" VISUAL="nano" ${lib.getExe pkgs.bash} -c '
    . ${grimoireProfile}
    . ${grimoireProfile}
    expected_bin="/home/jungblee/.local/state/hjem/standalone/current-profile/bin"
    expected_ti="/home/jungblee/.local/state/hjem/standalone/current-profile/share/terminfo"
    test "$PATH" = "$expected_bin:/usr/bin"
    test "$TERMINFO_DIRS" = "$expected_ti:"
    test "$EDITOR" = "hx"
    test "$VISUAL" = "hx"
  '
  env -i HOME="$TMPDIR" XDG_RUNTIME_DIR="/run/user/1234" PATH="" EDITOR="vim" TERMINFO_DIRS="/run/current-system/sw/share/terminfo" ${lib.getExe pkgs.bash} -c '
    . ${grimoireProfile}
    expected_bin="/home/jungblee/.local/state/hjem/standalone/current-profile/bin"
    expected_ti="/home/jungblee/.local/state/hjem/standalone/current-profile/share/terminfo"
    test "$PATH" = "$expected_bin"
    test "$TERMINFO_DIRS" = "$expected_ti:/run/current-system/sw/share/terminfo"
    test "$EDITOR" = "vim"
    test "$VISUAL" = "hx"
  '
  env -i HOME="$TMPDIR" PATH="${lib.makeBinPath [ pkgs.coreutils ]}" \
    EDITOR="nano" VISUAL="nano" XDG_RUNTIME_DIR="/run/user/1234" \
    ${lib.getExe pkgs.nushell} --no-config-file -c '
      source ${grimoireNuEnv}
      source ${grimoireNuEnv}
      let expected_bin = "/home/jungblee/.local/state/hjem/standalone/current-profile/bin"
      let expected_ti = "/home/jungblee/.local/state/hjem/standalone/current-profile/share/terminfo"
      if ($env.PATH | first) != $expected_bin {
        error make { msg: $"PATH did not prepend standalone profile: ($env.PATH)" }
      }
      if (($env.PATH | where $it == $expected_bin | length) != 1) {
        error make { msg: $"PATH duplicated standalone profile on re-source: ($env.PATH)" }
      }
      if $env.TERMINFO_DIRS != $"($expected_ti):" {
        error make { msg: $"TERMINFO_DIRS lost trailing default fallback: ($env.TERMINFO_DIRS)" }
      }
      if $env.EDITOR != "hx" or $env.VISUAL != "hx" {
        error make { msg: $"env.nu failed to override inherited nano default: EDITOR=($env.EDITOR) VISUAL=($env.VISUAL)" }
      }
      if $env.TMUX_TMPDIR != "/run/user/1234" {
        error make { msg: "env.nu did not set TMUX_TMPDIR" }
      }
    '
  env -i HOME="$TMPDIR" PATH="${lib.makeBinPath [ pkgs.coreutils ]}" \
    EDITOR="custom-editor" XDG_RUNTIME_DIR="/run/user/1234" \
    ${lib.getExe pkgs.nushell} --no-config-file -c '
      source ${grimoireNuEnv}
      if $env.EDITOR != "custom-editor" {
        error make { msg: "env.nu clobbered caller EDITOR override" }
      }
      if $env.VISUAL != "hx" {
        error make { msg: "env.nu did not set VISUAL=hx" }
      }
    '

  ${lib.concatMapStringsSep "\n" (entry: ''
    resolved="$(${pkgs.openssh}/bin/ssh -G -F ${entry.file} grimoire)"
    for expected in \
      'hostname grimoire.tail6e4506.ts.net' \
      'user jungblee' \
      'forwardagent no' \
      'connecttimeout 10' \
      'serveraliveinterval 15' \
      'serveralivecountmax 3'; do
      if ! ${pkgs.gnugrep}/bin/grep -Fqx -- "$expected" <<<"$resolved"; then
        echo "effective grimoire SSH contract on ${entry.name} is missing: $expected" >&2
        exit 1
      fi
    done
  '') sshConfigs}

  ${lib.getExe pkgs.python3} - \
    ${lib.escapeShellArg grimoireBuildExe} \
    ${lib.escapeShellArg "${pkgs.openssh}/bin"} \
    ${lib.escapeShellArg pkgs.runtimeShell} <<'PY'
  import json
  import os
  from pathlib import Path
  import shlex
  import subprocess
  import sys
  import tempfile

  installed = Path(sys.argv[1])
  openssh_bin = sys.argv[2]
  runtime_shell = sys.argv[3]

  with tempfile.TemporaryDirectory() as tmp:
      work = Path(tmp)
      stubs = work / "stubs"
      stubs.mkdir()
      log_file = work / "events.jsonl"

      wrapper = work / "grimoire-build"
      source = installed.read_text()
      assert openssh_bin in source, f"cannot isolate openssh in {installed}"
      wrapper.write_text(source.replace(openssh_bin, str(stubs)))
      wrapper.chmod(0o700)

      ssh_stub = stubs / "ssh"
      ssh_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, sys\n'
          'with open(os.environ["GRIMOIRE_TEST_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "ssh", "argv": sys.argv[2:]}) + "\\n")\n'
          'EOF\n'
          'is_remote_build=0\n'
          'is_remote_probe=0\n'
          'for arg in "$@"; do\n'
          '  case "$arg" in\n'
          '    *"nix-command"*"build"*) is_remote_build=1 ;;\n'
          '    *"for p in "*"[ -e "*) is_remote_probe=1 ;;\n'
          '  esac\n'
          'done\n'
          'if [ "$is_remote_probe" -eq 1 ]; then\n'
          '  if [ -n "''${GRIMOIRE_REMOTE_PARTIAL_OUT:-}" ]; then\n'
          '    printf "%s\\n" "$GRIMOIRE_REMOTE_PARTIAL_OUT"\n'
          '  fi\n'
          '  exit 0\n'
          'fi\n'
          'if [ "$is_remote_build" -eq 1 ]; then\n'
          '  if [ "''${GRIMOIRE_REMOTE_RC:-0}" -ne 0 ]; then\n'
          '    exit "$GRIMOIRE_REMOTE_RC"\n'
          '  fi\n'
          '  if [ "''${GRIMOIRE_REMOTE_DRY:-0}" -eq 0 ]; then\n'
          '    printf "%s\\n" "/nix/store/aaa-test" "/nix/store/bbb-test"\n'
          '  fi\n'
          'fi\n'
          'exit "''${GRIMOIRE_SSH_RC:-0}"\n'
      )
      ssh_stub.chmod(0o700)

      nix_stub = stubs / "nix"
      nix_stub.write_text(
          f"#!{runtime_shell}\n"
          f'{sys.executable} - "$0" "$@" <<\'EOF\'\n'
          'import json, os, sys\n'
          'with open(os.environ["GRIMOIRE_TEST_LOG"], "a") as fh:\n'
          '    fh.write(json.dumps({"cmd": "nix", "argv": sys.argv[2:], "sshopts": os.environ.get("NIX_SSHOPTS", "")}) + "\\n")\n'
          'EOF\n'
          'if [ "$1" = "build" ]; then\n'
          '  for arg in "$@"; do\n'
          '    if [ "$arg" = "--json" ]; then\n'
          '      if [ "''${GRIMOIRE_EVAL_RC:-0}" -ne 0 ]; then\n'
          '        printf "eval failed\\n" >&2\n'
          '        exit "$GRIMOIRE_EVAL_RC"\n'
          '      fi\n'
          '      if [ -n "''${GRIMOIRE_EVAL_JSON:-}" ]; then\n'
          '        printf "%s\\n" "$GRIMOIRE_EVAL_JSON"\n'
          '      else\n'
          '        cat <<\'JSON\'\n'
          '[{"drvPath":"/nix/store/111-pkg.drv","outputs":{"dev":"/nix/store/bbb-test","out":"/nix/store/aaa-test"}}]\n'
          'JSON\n'
          '      fi\n'
          '      exit 0\n'
          '    fi\n'
          '  done\n'
          'fi\n'
      )
      nix_stub.chmod(0o700)

      def run(args, extra_env=None):
          log_file.unlink(missing_ok=True)
          sock_root = work / "tmp"
          sock_root.mkdir(exist_ok=True)
          env = {
              **os.environ,
              "PATH": f"{stubs}:{os.environ['PATH']}",
              "TMPDIR": str(sock_root),
              "GRIMOIRE_TEST_LOG": str(log_file),
              **(extra_env or {}),
          }
          res = subprocess.run([str(wrapper), *args], env=env, text=True, capture_output=True, timeout=10)
          events = [json.loads(line) for line in log_file.read_text().splitlines()] if log_file.exists() else []
          assert list(sock_root.iterdir()) == [], f"leftover temp dirs: {list(sock_root.iterdir())}"
          return res, events

      # 1. Help prints usage without touching ssh or nix.
      res, events = run(["--help"])
      assert res.returncode == 0 and "grimoire-build" in res.stdout and events == [], (res, events)

      # 2. Default flow: single ControlMaster, local eval, drv upload, remote UDS build
      #    (enforcing --cores 12 --max-jobs 4), copy-back with -s, remote delete of own
      #    outputs/drvs, local link, teardown.
      res, events = run([".#pkg"], {"NIX_SSHOPTS": "-o ForwardAgent=yes"})
      assert res.returncode == 0 and res.stdout == "", (res, events)
      assert [e["cmd"] for e in events] == ["ssh", "nix", "nix", "ssh", "nix", "ssh", "nix", "ssh"], events
      master_ev, eval_ev, upload_ev, remote_ev, copy_ev, delete_ev, link_ev, exit_ev = events
      assert "-fN" in master_ev["argv"] and "-M" in master_ev["argv"] and "ForwardAgent=no" in master_ev["argv"], master_ev
      ctl = master_ev["argv"][master_ev["argv"].index("-S") + 1]
      assert master_ev["argv"][-2:] == ["--", "grimoire"], master_ev
      assert eval_ev["argv"] == ["build", "--no-link", "--dry-run", "--json", ".#pkg"], eval_ev
      assert upload_ev["argv"] == ["copy", "--derivation", "--to", "ssh-ng://grimoire", "/nix/store/111-pkg.drv"], upload_ev
      assert upload_ev["sshopts"].startswith(f"-o ForwardAgent=no -o ControlMaster=no -o ControlPath={ctl}"), upload_ev
      assert remote_ev["argv"][:-1] == ["-S", ctl, "-o", "ForwardAgent=no", "--", "grimoire"], remote_ev
      assert shlex.split(remote_ev["argv"][-1]) == [
          "nix", "--extra-experimental-features", "nix-command", "build",
          "--no-link", "--cores", "12", "--max-jobs", "4", "--print-out-paths",
          "/nix/store/111-pkg.drv^dev,out",
      ], remote_ev
      assert copy_ev["argv"] == [
          "copy", "--no-check-sigs", "--substitute-on-destination",
          "--from", "ssh-ng://grimoire", "/nix/store/aaa-test", "/nix/store/bbb-test",
      ], copy_ev
      assert delete_ev["argv"][:-1] == ["-S", ctl, "-o", "ForwardAgent=no", "--", "grimoire"], delete_ev
      assert "nix-store --delete" in delete_ev["argv"][-1], delete_ev
      for expected_path in ("/nix/store/aaa-test", "/nix/store/bbb-test", "/nix/store/111-pkg.drv"):
          assert expected_path in delete_ev["argv"][-1], delete_ev
      assert delete_ev["argv"][-1].index("/nix/store/aaa-test") < delete_ev["argv"][-1].index("/nix/store/111-pkg.drv"), delete_ev
      assert link_ev["argv"] == [
          "build", "--offline", "--out-link", "result", "/nix/store/aaa-test", "/nix/store/bbb-test",
      ], link_ev
      assert exit_ev["argv"] == ["-S", ctl, "-O", "exit", "--", "grimoire"], exit_ev

      # 3. --no-link --print-out-paths skips local link and prints only store paths.
      res, events = run(["--no-link", "--print-out-paths", ".#pkg"])
      assert res.returncode == 0, res
      assert res.stdout.splitlines() == ["/nix/store/aaa-test", "/nix/store/bbb-test"], res.stdout
      assert [e["cmd"] for e in events] == ["ssh", "nix", "nix", "ssh", "nix", "ssh", "ssh"], events

      # 4. Custom limits, host, out-link, remote -L/-k, and passthrough after --.
      res, events = run(["--host", "jungblee@100.88.118.2", "--cores", "8", "-j2", "-ocustom-out", "-L", "-k", "--", ".#a"])
      assert res.returncode == 0, res
      assert shlex.split(events[3]["argv"][-1]) == [
          "nix", "--extra-experimental-features", "nix-command", "build",
          "--no-link", "--cores", "8", "--max-jobs", "2", "--print-out-paths",
          "--print-build-logs", "--keep-going", "/nix/store/111-pkg.drv^dev,out",
      ], events[3]
      assert events[6]["argv"][:4] == ["build", "--offline", "--out-link", "custom-out"], events[6]

      # 5. --dry-run uploads .drv and runs remote --dry-run without copy-back or local link.
      res, events = run(["--dry-run", ".#pkg"], {"GRIMOIRE_REMOTE_DRY": "1"})
      assert res.returncode == 0, res
      assert [e["cmd"] for e in events] == ["ssh", "nix", "nix", "ssh", "ssh"], events
      assert "--dry-run" in shlex.split(events[3]["argv"][-1]), events[3]

      # 6. Remote build failure propagates exit code, skips copy without -k,
      #    probes + cleans up uploaded .drv files on grimoire, and closes ControlMaster.
      res, events = run([".#fail"], {"GRIMOIRE_REMOTE_RC": "17"})
      assert res.returncode == 17, res
      assert [e["cmd"] for e in events] == ["ssh", "nix", "nix", "ssh", "ssh", "ssh", "ssh"], events
      assert "[ -e " in events[4]["argv"][-1], events[4]
      assert "nix-store --delete" in events[5]["argv"][-1] and "/nix/store/111-pkg.drv" in events[5]["argv"][-1], events[5]
      assert events[6]["argv"][-2:] == ["--", "grimoire"] and "-O" in events[6]["argv"], events[6]

      # 6b. Partial --keep-going failure (real Nix emits empty stdout on exit 1) probes
      #     realized outputs, copies them back, deletes outputs + uploaded .drv files on
      #     grimoire, skips local link, and propagates exit code.
      res, events = run(
          ["-k", "--no-link", "--print-out-paths", ".#partial"],
          {"GRIMOIRE_REMOTE_RC": "1", "GRIMOIRE_REMOTE_PARTIAL_OUT": "/nix/store/aaa-test"},
      )
      assert res.returncode == 1, res
      assert res.stdout.splitlines() == ["/nix/store/aaa-test"], res.stdout
      assert [e["cmd"] for e in events] == ["ssh", "nix", "nix", "ssh", "ssh", "nix", "ssh", "ssh"], events
      assert "[ -e " in events[4]["argv"][-1] and "/nix/store/aaa-test" in events[4]["argv"][-1], events[4]
      assert events[5]["argv"] == [
          "copy", "--no-check-sigs", "--substitute-on-destination",
          "--from", "ssh-ng://grimoire", "/nix/store/aaa-test",
      ], events[5]
      assert "nix-store --delete" in events[6]["argv"][-1] and "/nix/store/aaa-test" in events[6]["argv"][-1], events[6]
      assert events[7]["argv"][-2:] == ["--", "grimoire"] and "-O" in events[7]["argv"], events[7]

      # 7. Realized store paths (no drvPath) fail closed without uploading and still close ControlMaster.
      res, events = run(["/nix/store/aaa-test"], {"GRIMOIRE_EVAL_JSON": '["/nix/store/aaa-test"]'})
      assert res.returncode != 0, res
      assert [e["cmd"] for e in events] == ["ssh", "nix", "ssh"], events

      # 8. Guardrails reject unsafe limits, host injection, or conflicting flags with zero side effects.
      for bad_args in [
          ["--cores", "0", ".#a"],
          ["--cores", "auto", ".#a"],
          ["--cores", "29", ".#a"],
          ["--max-jobs", "0", ".#a"],
          ["--max-jobs", "auto", ".#a"],
          ["-j0", ".#a"],
          ["-jauto", ".#a"],
          ["--host", "-evil", ".#a"],
          ["--host", "grimoire?x=1", ".#a"],
          ["--store", "ssh-ng://x", ".#a"],
          ["--eval-store", "auto", ".#a"],
          ["--json", ".#a"],
          ["--out-link", "", ".#a"],
      ]:
          res, events = run(bad_args)
          assert res.returncode == 2 and events == [], (bad_args, res, events)
  PY
  touch "$out"
''
