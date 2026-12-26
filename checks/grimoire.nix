{
  grimoireHome,
  lib,
  neumann,
  orion,
  pkgs,
  torvalds,
  turing,
}:
let
  fleetHomes = [
    {
      name = "orion";
      home = orion.config.home-manager.users.jungblee;
    }
    {
      name = "neumann";
      home = neumann.config.home-manager.users.jungblee;
    }
    {
      name = "torvalds";
      home = torvalds.config.home-manager.users.jungblee;
    }
    {
      name = "turing";
      home = turing.config.home-manager.users.jungblee;
    }
  ];

  sshConfigs = map (entry: {
    inherit (entry) name;
    file = pkgs.writeText "${entry.name}-grimoire-ssh-config" entry.home.home.file.".ssh/config".text;
  }) fleetHomes;

  findGrimoireBuild =
    entry:
    let
      pkg = lib.findFirst (
        candidate: lib.getName candidate == "grimoire-build"
      ) null entry.home.home.packages;
    in
    if pkg == null then
      throw "${entry.name} is missing the grimoire-build wrapper."
    else
      lib.getExe pkg;

  grimoireBuildBins = map findGrimoireBuild fleetHomes;
  grimoireBuildExe = builtins.head grimoireBuildBins;
  allHostsShareWrapper = lib.all (bin: bin == grimoireBuildExe) grimoireBuildBins;

  grimoireCfg = grimoireHome.config;
  grimoirePkgNames = map lib.getName grimoireCfg.home.packages;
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
    pkg: !(builtins.elem pkg grimoireCfg.home.packages)
  ) requiredGrimoirePackages;
  forbiddenGrimoireFiles = [
    ".claude/CLAUDE.md"
    ".codex/AGENTS.md"
    ".gemini/AGENTS.md"
    ".ssh/config"
  ];
  leakedGrimoireFiles = builtins.filter (
    path: grimoireCfg.home.file ? ${path}
  ) forbiddenGrimoireFiles;
  grimoireBashrc = grimoireCfg.home.file.".bashrc".source;
  grimoireJjConfig = grimoireCfg.xdg.configFile."jj/config.toml".source;
  grimoireHelixConfig = grimoireCfg.xdg.configFile."helix/config.toml".source;
  grimoireStarshipConfig = grimoireCfg.home.file."${grimoireCfg.xdg.configHome}/starship.toml".source;
  grimoireNuConfig = grimoireCfg.home.file."${grimoireCfg.xdg.configHome}/nushell/config.nu".source;
  grimoireZedSettings = pkgs.writeText "grimoire-zed-settings.json" (
    builtins.toJSON grimoireCfg.programs.zed-editor.userSettings
  );
in
assert allHostsShareWrapper;
assert grimoireCfg.home.username == "jungblee";
assert grimoireCfg.home.homeDirectory == "/home/jungblee";
assert grimoireCfg.programs.home-manager.enable;
assert !grimoireCfg.programs.ssh.enable;
assert !grimoireCfg.programs.gh.enable;
assert grimoireCfg.programs.zed-editor.enable;
assert grimoireCfg.programs.zed-editor.package == null;
assert leakedGrimoirePackages == [ ];
assert missingGrimoirePackages == [ ];
assert leakedGrimoireFiles == [ ];
pkgs.runCommand "grimoire-contract" { } ''
  # Standalone Home Manager boundary on shared club host `grimoire`.
  ${pkgs.gnugrep}/bin/grep -Fq '[[ -t 0 && -t 1 && -z "''${BASH_EXECUTION_STRING-}" && "''${TERM-}" != dumb ]]' ${grimoireBashrc}
  if ${pkgs.gnugrep}/bin/grep -Eq 'SSH_AUTH_SOCK|auth_sock' ${grimoireBashrc}; then
    echo "grimoire standalone bashrc must not configure SSH agent forwarding" >&2
    exit 1
  fi
  for expected in 'editor = "hx"' 'stack = [' 'stage = [' 'restack = ['; do
    ${pkgs.gnugrep}/bin/grep -Fq -- "$expected" ${grimoireJjConfig}
  done
  if ${pkgs.gnugrep}/bin/grep -Eq 'signing|git-sign-on-push|push-main|fsmonitor|watchman' ${grimoireJjConfig}; then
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
