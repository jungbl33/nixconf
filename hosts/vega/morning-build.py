#!/usr/bin/env python3
"""Daily 5-host NixOS builder for Vega with cache-split grimoire offload and Attic push."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time


def log(msg: str) -> None:
    print(f"[vega-morning-build] {msg}", file=sys.stderr, flush=True)


def run_cmd(
    argv: list[str],
    *,
    env: dict[str, str] | None = None,
    capture: bool = False,
    check: bool = True,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        argv,
        env=env,
        text=True,
        capture_output=capture,
        check=check,
    )


def parse_dry_run_drvs(stderr_text: str) -> list[str]:
    drvs: list[str] = []
    in_build_section = False
    for line in stderr_text.splitlines():
        if "will be built:" in line:
            in_build_section = True
            continue
        if "will be fetched" in line:
            in_build_section = False
            continue
        stripped = line.strip()
        if in_build_section and stripped.startswith("/nix/store/") and stripped.endswith(".drv"):
            drvs.append(stripped)
    return drvs


def _run_with_retry(argv: list[str], *, attempts: int = 3) -> None:
    for attempt in range(1, attempts + 1):
        try:
            run_cmd(argv)
            return
        except subprocess.CalledProcessError:
            if attempt >= attempts:
                raise
            delay = attempt * 2
            log(f"command failed (attempt {attempt}/{attempts}), retrying in {delay}s: {argv[0]}")
            time.sleep(delay)


def sync_repo(repo_dir: Path, repo_url: str, branch: str) -> str:
    if not (repo_dir / ".git").is_dir():
        repo_dir.parent.mkdir(parents=True, exist_ok=True)
        _run_with_retry(["git", "clone", "--depth", "1", "--branch", branch, repo_url, str(repo_dir)])
    else:
        _run_with_retry(["git", "-C", str(repo_dir), "fetch", "--depth", "1", "origin", branch])
        run_cmd(["git", "-C", str(repo_dir), "checkout", "--force", "FETCH_HEAD"])
    res = run_cmd(["git", "-C", str(repo_dir), "rev-parse", "HEAD"], capture=True)
    return res.stdout.strip()


def discover_hosts(repo_dir: Path, requested: str) -> list[str]:
    if requested != "auto":
        hosts = [h.strip() for h in requested.split(",") if h.strip()]
        if not hosts:
            raise ValueError("host list must not be empty")
        return hosts
    res = run_cmd(
        [
            "nix",
            "eval",
            "--json",
            f"{repo_dir}#nixosConfigurations",
            "--apply",
            "builtins.attrNames",
        ],
        capture=True,
    )
    hosts = json.loads(res.stdout)
    if not isinstance(hosts, list) or not all(isinstance(h, str) for h in hosts):
        raise ValueError(f"unexpected nixosConfigurations attrNames: {hosts!r}")
    return sorted(hosts)


def read_local_attic_args(pubkey_path: Path, local_cache_url: str) -> list[str]:
    if not pubkey_path.is_file():
        return []
    pubkey = pubkey_path.read_text(encoding="utf-8").strip()
    if not pubkey:
        return []
    return [
        "--extra-substituters",
        local_cache_url,
        "--extra-trusted-public-keys",
        pubkey,
    ]


def expected_drv_outputs(drvs: list[str]) -> list[str]:
    """Return expected store output paths for derivations via `nix derivation show`."""
    if not drvs:
        return []
    show = run_cmd(["nix", "derivation", "show", *drvs], capture=True, check=False)
    if show.returncode != 0:
        return []
    raw = json.loads(show.stdout)
    derivs = raw.get("derivations", raw)
    if not isinstance(derivs, dict):
        return []
    paths: list[str] = []
    for info in derivs.values():
        if not isinstance(info, dict):
            continue
        outputs = info.get("outputs") or {}
        env = info.get("env") or {}
        for out_name, out_info in outputs.items():
            raw_path = out_info.get("path") if isinstance(out_info, dict) else None
            if not raw_path and isinstance(env.get(out_name), str):
                raw_path = env[out_name]
            if isinstance(raw_path, str) and raw_path:
                full = raw_path if raw_path.startswith("/nix/store/") else f"/nix/store/{raw_path}"
                if full not in paths:
                    paths.append(full)
    return paths


def select_heavy_drvs_for_grimoire(
    drvs_to_build: list[str],
) -> list[str]:
    """Select non-trivial compiled derivations whose deps are all in cache.nixos.org.

    Skipping preferLocalBuild/FOD/buildCommand derivations avoids shipping tiny
    config scripts over SSH; checking against cache.nixos.org ensures grimoire
    (Trusted: 0) never recompiles packages already cached on numtide or noctalia.
    """
    if not drvs_to_build:
        return []

    show = run_cmd(["nix", "derivation", "show", *drvs_to_build], capture=True)
    raw = json.loads(show.stdout)
    derivs = raw.get("derivations", raw)
    if not isinstance(derivs, dict):
        return []

    build_set = set(drvs_to_build)
    candidates: list[str] = []
    for drv_key, info in derivs.items():
        if not isinstance(info, dict):
            continue
        drv_path = drv_key if drv_key.startswith("/nix/store/") else f"/nix/store/{drv_key}"
        if drv_path not in build_set:
            continue
        outputs = info.get("outputs") or {}
        if any(
            isinstance(out_info, dict) and ("hash" in out_info or "hashAlgo" in out_info)
            for out_info in outputs.values()
        ):
            continue
        attrs = info.get("structuredAttrs") or info.get("env") or {}
        if attrs.get("preferLocalBuild") in (True, "1"):
            continue
        if attrs.get("outputHash") or attrs.get("outputHashAlgo"):
            continue
        if "stdenv" in attrs and "buildCommand" not in attrs:
            candidates.append(drv_path)

    safe_drvs: list[str] = []
    for drv_path in sorted(candidates):
        probe = run_cmd(
            [
                "nix",
                "build",
                "--no-link",
                "--dry-run",
                "--option",
                "substituters",
                "https://cache.nixos.org",
                "--option",
                "extra-substituters",
                "",
                f"{drv_path}^*",
            ],
            capture=True,
            check=False,
        )
        if probe.returncode != 0:
            log(f"skipping offload candidate {drv_path}: cache.nixos.org probe failed")
            continue
        needed_on_grimoire = set(parse_dry_run_drvs(probe.stderr))
        extra_rebuilds = needed_on_grimoire - build_set
        if extra_rebuilds:
            log(
                f"keeping {drv_path} on vega: grimoire would recompile "
                f"{len(extra_rebuilds)} externally cached dependency derivation(s)"
            )
            continue
        safe_drvs.append(drv_path)

    return safe_drvs


class GrimoireSession:
    def __init__(self, host: str, key_path: Path, cores: int, max_jobs: int) -> None:
        self.host = host
        self.key_path = key_path
        self.cores = cores
        self.max_jobs = max_jobs
        self.tmpdir: Path | None = None
        self.ctl: Path | None = None
        self.active = False
        self.created_paths: list[str] = []

    def _remember_paths(self, paths: list[str]) -> None:
        for path in paths:
            if path not in self.created_paths:
                self.created_paths.append(path)

    def open(self) -> bool:
        if not self.key_path.is_file():
            log(f"grimoire builder key missing ({self.key_path}); building locally on vega")
            return False
        (Path.home() / ".ssh").mkdir(mode=0o700, parents=True, exist_ok=True)
        sock_parent = os.environ.get("TMPDIR", "/tmp")
        if any(ch.isspace() for ch in sock_parent):
            sock_parent = "/tmp"
        self.tmpdir = Path(tempfile.mkdtemp(prefix="vmb.", dir=sock_parent))
        self.ctl = self.tmpdir / "s"
        res = run_cmd(
            [
                "ssh",
                "-fN",
                "-M",
                "-S",
                str(self.ctl),
                "-i",
                str(self.key_path),
                "-o",
                "IdentitiesOnly=yes",
                "-o",
                "BatchMode=yes",
                "-o",
                "StrictHostKeyChecking=accept-new",
                "-o",
                "ControlPersist=no",
                "-o",
                "ForwardAgent=no",
                "-o",
                "ConnectTimeout=10",
                "-o",
                "ServerAliveInterval=15",
                "-o",
                "ServerAliveCountMax=3",
                "--",
                self.host,
            ],
            capture=True,
            check=False,
        )
        if res.returncode != 0:
            log(f"grimoire unavailable ({self.host}); falling back to local vega build")
            self.close()
            return False
        self.active = True
        log(f"connected to grimoire ({self.host}, cores={self.cores}, max-jobs={self.max_jobs})")
        return True

    def nix_env(self) -> dict[str, str]:
        assert self.ctl is not None
        env = dict(os.environ)
        existing = env.get("NIX_SSHOPTS", "")
        forced = (
            f"-o ForwardAgent=no -o ControlMaster=no -o ControlPath={self.ctl} "
            f"-i {self.key_path} -o IdentitiesOnly=yes -o BatchMode=yes "
            f"-o StrictHostKeyChecking=accept-new"
        )
        env["NIX_SSHOPTS"] = f"{forced} {existing}".strip()
        return env

    def offload(self, drvs: list[str]) -> bool:
        if not self.active or not drvs:
            return False
        assert self.ctl is not None
        store_uri = f"ssh-ng://{self.host}"
        env = self.nix_env()
        try:
            log(f"offloading {len(drvs)} heavy derivation(s) to grimoire")
            self._remember_paths(drvs)
            run_cmd(["nix", "copy", "--derivation", "--to", store_uri, *drvs], env=env)
            remote_argv = [
                "nix",
                "--extra-experimental-features",
                "nix-command",
                "build",
                "--no-link",
                "--print-out-paths",
                "--cores",
                str(self.cores),
                "--max-jobs",
                str(self.max_jobs),
                "--keep-going",
                *[f"{drv}^*" for drv in drvs],
            ]
            remote_cmd = " ".join(shlex.quote(arg) for arg in remote_argv)
            built = run_cmd(
                [
                    "ssh",
                    "-S",
                    str(self.ctl),
                    "-o",
                    "ForwardAgent=no",
                    "--",
                    self.host,
                    remote_cmd,
                ],
                capture=True,
                check=False,
            )
            if built.returncode == 255:
                log("grimoire SSH session dropped during offload; falling back to local vega build")
                self.close()
                return False
            out_paths = [line.strip() for line in built.stdout.splitlines() if line.strip()]
            if built.returncode != 0 and not out_paths:
                # `nix build --print-out-paths --keep-going` prints nothing on stdout when
                # any target fails; probe expected outputs so completed builds are still
                # copied back and deleted on grimoire.
                candidates = expected_drv_outputs(drvs)
                if candidates:
                    probe_quoted = " ".join(shlex.quote(path) for path in candidates)
                    probe_cmd = (
                        f"for p in {probe_quoted}; do "
                        '[ -e "$p" ] && printf "%s\\n" "$p"; done'
                    )
                    probed = run_cmd(
                        [
                            "ssh",
                            "-S",
                            str(self.ctl),
                            "-o",
                            "ForwardAgent=no",
                            "--",
                            self.host,
                            probe_cmd,
                        ],
                        capture=True,
                        check=False,
                    )
                    if probed.returncode == 255:
                        log("grimoire SSH session dropped during probe; falling back to local vega build")
                        self.close()
                        return False
                    out_paths = [
                        line.strip() for line in probed.stdout.splitlines() if line.strip()
                    ]
            if built.returncode != 0:
                log(
                    f"grimoire offload exited {built.returncode}"
                    + (
                        f" with {len(out_paths)} succeeded path(s); copying completed outputs"
                        if out_paths
                        else "; falling back to local vega build"
                    )
                )
            if not out_paths:
                if built.returncode == 0:
                    log("grimoire returned no output paths; continuing with local vega build")
                return False
            self._remember_paths(out_paths)
            run_cmd(
                [
                    "nix",
                    "copy",
                    "--no-check-sigs",
                    "--substitute-on-destination",
                    "--from",
                    store_uri,
                    *out_paths,
                ],
                env=env,
            )
            log(f"copied {len(out_paths)} built path(s) back from grimoire")
            return built.returncode == 0
        except subprocess.CalledProcessError as exc:
            log(f"grimoire offload failed (exit {exc.returncode}); falling back to local vega build")
            return False

    def cleanup_remote_paths(self) -> None:
        """Delete only our own built outputs and uploaded .drv files on grimoire.

        Never run global `nix store gc` on the shared club host (which could
        evict other users' temporary nix develop caches); `nix-store --delete`
        preserves liveness checks and leaves shared build toolchains intact.
        Built outputs are deleted before `.drv` files (with a fixed-point loop
        on partial failure) so an alive `.drv` or cross-output reference never
        blocks deleting multi-GiB outputs.
        """
        if not self.active or self.ctl is None or not self.created_paths:
            return
        outputs = [path for path in self.created_paths if not path.endswith(".drv")]
        drvs = [path for path in self.created_paths if path.endswith(".drv")]
        out_quoted = " ".join(shlex.quote(path) for path in outputs)
        drv_quoted = " ".join(shlex.quote(path) for path in drvs)
        parts = [
            "del_group() {",
            '  [ "$#" -eq 0 ] && return 0',
            '  nix-store --delete "$@" && return 0',
            "  changed=1",
            '  while [ "$changed" -eq 1 ]; do',
            "    changed=0",
            '    for p in "$@"; do',
            '      if [ -e "$p" ] && nix-store --delete "$p"; then',
            "        changed=1",
            "      fi",
            "    done",
            "  done",
            "}",
        ]
        if out_quoted:
            parts.append(f"del_group {out_quoted}")
        if drv_quoted:
            parts.append(f"del_group {drv_quoted}")
        remote_cmd = "\n".join(parts)
        res = run_cmd(
            [
                "ssh",
                "-S",
                str(self.ctl),
                "-o",
                "ForwardAgent=no",
                "--",
                self.host,
                remote_cmd,
            ],
            capture=True,
            check=False,
        )
        if res.returncode == 255:
            log(
                f"grimoire SSH unavailable during cleanup; "
                f"{len(self.created_paths)} path(s) may remain on grimoire"
            )
            return
        summary = "; ".join(
            line.strip()
            for line in (res.stdout + "\n" + res.stderr).splitlines()
            if "store paths deleted" in line or "freed" in line
        )
        log(
            f"cleaned {len(self.created_paths)} grimoire path(s)"
            + (f" ({summary})" if summary else "")
        )
        self.created_paths.clear()

    def probe_home(
        self,
    ) -> tuple[bool, str | None, tuple[int, tuple[str, ...], tuple[str, ...]] | None]:
        """Read grimoire's active standalone Hjem generation only when internally consistent.

        Pinned Hjem updates files and `current/manifest.json` before creating
        GC roots, installing packages, and committing `current-generation`.
        Requiring `current/manifest.json` to match `generations/$gen/manifest.json`,
        `generations/$gen/gc-roots` to exist, and `current-profile` to resolve to
        `generations/$gen/profile` ensures a partially failed switch is never
        mistaken for a completed sync.
        """
        if not self.active or self.ctl is None:
            return False, None, None
        probe = run_cmd(
            [
                "ssh",
                "-S",
                str(self.ctl),
                "-o",
                "ForwardAgent=no",
                "--",
                self.host,
                HJEM_PROBE_CMD,
            ],
            capture=True,
            check=False,
        )
        if probe.returncode != 0:
            log(f"grimoire Hjem probe failed (exit {probe.returncode}); deferring sync")
            return False, None, None
        raw_current = probe.stdout.strip()
        if not raw_current:
            return True, None, None
        try:
            payload = json.loads(raw_current)
        except json.JSONDecodeError:
            log("grimoire Hjem probe returned invalid JSON; treating active state as drifted")
            return True, None, None
        generation = payload.get("generation") if isinstance(payload, dict) else None
        if not isinstance(generation, str) or not generation:
            generation = None
        return True, generation, normalize_hjem_state(payload)

    def sync_home(
        self,
        desired_state: tuple[int, tuple[str, ...], tuple[str, ...]],
        flake_url: str,
        flake_attr: str,
    ) -> bool:
        """Activate grimoire's standalone Hjem configuration only when its active state changed.

        Runs synchronously inside the active SSH session so Linger=no on the
        shared club host can never terminate a switch mid-flight, builds both
        the pinned `hjem` CLI and CUE-validated `grimoire-hjem` config JSON from
        the exact commit under grimoire's own `Trusted: 0` policy (avoiding
        installed-CLI version skew while still requiring an initial operator
        bootstrap before auto-syncing), re-probes to confirm generation
        consistency, and uses `hjem standalone expire-generations` rather than
        global `nix store gc`.
        """
        if not self.active or self.ctl is None:
            return False
        desired_digest = hjem_state_digest(desired_state)
        ok, current_gen, current_state = self.probe_home()
        if not ok:
            return False
        if current_state == desired_state:
            log(f"grimoire Hjem already at {desired_digest} (gen {current_gen}); skipping switch")
            return True

        current_digest = hjem_state_digest(current_state) if current_state is not None else "<none>"
        hjem_pkg_ref = f"{flake_url}#packages.x86_64-linux.hjem"
        cfg_pkg_ref = f"{flake_url}#packages.x86_64-linux.grimoire-hjem"
        switch_cmd = "\n".join(
            [
                "set -eu",
                'state="${XDG_STATE_HOME:-$HOME/.local/state}/hjem/standalone"',
                'if command -v hjem >/dev/null 2>&1; then',
                '  existing_hjem="$(command -v hjem)"',
                'elif [ -x "$state/current-profile/bin/hjem" ]; then',
                '  existing_hjem="$state/current-profile/bin/hjem"',
                'elif [ -x "$HOME/.nix-profile/bin/hjem" ]; then',
                '  existing_hjem="$HOME/.nix-profile/bin/hjem"',
                "else",
                '  echo "hjem binary not installed — run one-time grimoire Hjem bootstrap first" >&2',
                "  exit 127",
                "fi",
                'test -x "$existing_hjem"',
                "export NIX_CONFIG='accept-flake-config = false",
                "extra-experimental-features = nix-command flakes'",
                'new_hjem=""',
                'cfg=""',
                f"for p in $(nix build --no-link --print-out-paths {shlex.quote(hjem_pkg_ref)} {shlex.quote(cfg_pkg_ref)}); do",
                '  if [ -x "$p/bin/hjem" ]; then',
                '    new_hjem="$p/bin/hjem"',
                '  elif [ -f "$p" ]; then',
                '    cfg="$p"',
                "  fi",
                "done",
                '[ -n "$new_hjem" ] && [ -n "$cfg" ] || { echo "failed to resolve built hjem CLI or grimoire-hjem config path" >&2; exit 1; }',
                '"$new_hjem" standalone switch --store-path "$cfg"',
                '"$new_hjem" standalone expire-generations --keep-last 5 || true',
            ]
        )
        prev_note = f" (prev gen {current_gen})" if current_gen else ""
        log(f"updating grimoire Hjem ({flake_attr}): {current_digest}{prev_note} -> {desired_digest}")
        res = run_cmd(
            [
                "ssh",
                "-S",
                str(self.ctl),
                "-o",
                "ForwardAgent=no",
                "--",
                self.host,
                switch_cmd,
            ],
            capture=True,
            check=False,
        )
        if res.returncode != 0:
            tail = (res.stderr or res.stdout).strip().splitlines()[-3:]
            detail = " | ".join(tail) if tail else "no output"
            rollback_hint = (
                f" (recover with: hjem standalone rollback --generation {current_gen})"
                if current_gen
                else ""
            )
            log(f"grimoire Hjem switch failed (exit {res.returncode}): {detail}{rollback_hint}")
            return False

        post_ok, post_gen, post_state = self.probe_home()
        if not post_ok or post_state != desired_state:
            post_digest = hjem_state_digest(post_state) if post_state is not None else "<inconsistent>"
            log(
                f"grimoire Hjem post-switch verification failed: expected {desired_digest}, "
                f"observed {post_digest} (gen {post_gen or '<none>'}); deferring marker"
            )
            return False
        log(f"updated grimoire Hjem to {desired_digest} (gen {post_gen})")
        return True

    def close(self) -> None:
        if self.active and self.ctl is not None:
            run_cmd(
                ["ssh", "-S", str(self.ctl), "-O", "exit", "--", self.host],
                capture=True,
                check=False,
            )
            self.active = False
        if self.tmpdir is not None:
            shutil.rmtree(self.tmpdir, ignore_errors=True)
            self.tmpdir = None
            self.ctl = None


HJEM_PROBE_CMD = "\n".join(
    [
        'state="${XDG_STATE_HOME:-$HOME/.local/state}/hjem/standalone"',
        'gen="$(cat "$state/current-generation" 2>/dev/null || true)"',
        'case "$gen" in',
        "  generation-[0-9]*-[0-9]*) ;;",
        '  *) gen="" ;;',
        "esac",
        'if [ -n "$gen" ] '
        '&& [ -f "$state/current/manifest.json" ] '
        '&& [ -f "$state/generations/$gen/manifest.json" ] '
        '&& cmp -s "$state/current/manifest.json" "$state/generations/$gen/manifest.json" '
        '&& [ -d "$state/generations/$gen/gc-roots" ] '
        '&& [ -L "$state/current-profile" ] '
        '&& [ -d "$state/current-profile" ] '
        '&& [ "$(readlink -f "$state/current-profile" 2>/dev/null || true)" = "$(readlink -f "$state/generations/$gen/profile" 2>/dev/null || true)" ]; then',
        '  printf \'{"generation":"%s","manifest":\' "$gen"',
        '  cat "$state/generations/$gen/manifest.json"',
        '  printf \',"packages":\'',
        '  if [ -f "$state/generations/$gen/packages.json" ]; then',
        '    cat "$state/generations/$gen/packages.json"',
        "  else",
        "    printf '[]'",
        "  fi",
        "  printf '}\\n'",
        "fi",
    ]
)


def read_marker(path: Path) -> str:
    if not path.is_file():
        return ""
    return path.read_text(encoding="utf-8").strip()


def normalize_hjem_state(data: object) -> tuple[int, tuple[str, ...], tuple[str, ...]] | None:
    if not isinstance(data, dict):
        return None
    manifest = data.get("manifest")
    packages = data.get("packages")
    if not isinstance(manifest, dict) or not isinstance(packages, list):
        return None
    version = manifest.get("version")
    files = manifest.get("files")
    if not isinstance(version, int) or isinstance(version, bool) or not isinstance(files, list):
        return None
    if not all(isinstance(entry, dict) for entry in files):
        return None
    if not all(isinstance(pkg, str) for pkg in packages):
        return None
    norm_files = tuple(sorted(json.dumps(entry, sort_keys=True, separators=(",", ":")) for entry in files))
    norm_pkgs = tuple(sorted(set(packages)))
    return (version, norm_files, norm_pkgs)


def hjem_state_digest(state: tuple[int, tuple[str, ...], tuple[str, ...]]) -> str:
    payload = json.dumps(
        {"version": state[0], "files": list(state[1]), "packages": list(state[2])},
        separators=(",", ":"),
    ).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()[:12]


def eval_grimoire_hjem_state(
    repo_dir: Path, home_attr: str
) -> tuple[int, tuple[str, ...], tuple[str, ...]] | None:
    flake_attr = f"hjemConfigurations.{json.dumps(home_attr)}"
    target = f"{repo_dir}#{flake_attr}"
    res = run_cmd(["nix", "eval", "--json", target], capture=True, check=False)
    if res.returncode != 0:
        log(f"skipping grimoire Hjem sync: could not evaluate {flake_attr}")
        return None
    try:
        parsed = normalize_hjem_state(json.loads(res.stdout))
    except json.JSONDecodeError:
        parsed = None
    if parsed is None:
        log(f"skipping grimoire Hjem sync: unexpected JSON schema for {flake_attr}")
        return None
    return parsed


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Build all nixconf hosts and push to Vega Attic.")
    parser.add_argument("--repo-url", default="https://github.com/jungbl33/nixconf.git")
    parser.add_argument("--branch", default="push-mlnyurqqulwu")
    parser.add_argument("--hosts", default="auto", help="'auto' or comma-separated host names")
    parser.add_argument("--grimoire-host", default="jungblee@grimoire.tail6e4506.ts.net")
    parser.add_argument("--grimoire-key", default="/var/lib/vega-morning-build/grimoire_ed25519")
    parser.add_argument("--grimoire-cores", type=int, default=12)
    parser.add_argument("--grimoire-max-jobs", type=int, default=4)
    parser.add_argument("--grimoire-home-attr", default="jungblee@grimoire")
    parser.add_argument("--skip-grimoire-home", action="store_true", help="Skip grimoire standalone Hjem sync")
    parser.add_argument("--attic-cache", default="vega:nixconf")
    parser.add_argument("--local-cache-url", default="http://127.0.0.1:8080/nixconf")
    parser.add_argument("--state-dir", default="/var/lib/vega-morning-build")
    parser.add_argument("--force", action="store_true", help="Build even if commit matches last run")
    parser.add_argument("--no-gc", action="store_true", help="Skip trailing nix store gc")
    parser.add_argument("--dry-run", action="store_true", help="Evaluate and plan without building")
    args = parser.parse_args(argv)
    if not (1 <= args.grimoire_cores <= 28):
        parser.error("--grimoire-cores must be between 1 and 28")
    if not (1 <= args.grimoire_max_jobs <= 28):
        parser.error("--grimoire-max-jobs must be between 1 and 28")
    return args


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    state_dir = Path(args.state_dir)
    state_dir.mkdir(parents=True, exist_ok=True)
    repo_dir = state_dir / "repo"
    marker_file = state_dir / "last-built-commit"
    grimoire_home_marker_file = state_dir / "last-grimoire-home-commit"
    pubkey_file = state_dir / "cache-pubkey"

    commit = sync_repo(repo_dir, args.repo_url, args.branch)
    builds_needed = args.force or args.dry_run or (read_marker(marker_file) != commit)
    grimoire_home_needed = (not args.skip_grimoire_home) and (
        args.force or args.dry_run or (read_marker(grimoire_home_marker_file) != commit)
    )
    if not builds_needed and not grimoire_home_needed:
        log(f"commit {commit[:12]} already built, cached, and grimoire home synced; nothing to do")
        return 0

    hosts = discover_hosts(repo_dir, args.hosts) if builds_needed else []
    attic_extra_args = read_local_attic_args(pubkey_file, args.local_cache_url) if builds_needed else []
    log(
        f"target commit={commit[:12]} branch={args.branch} "
        f"hosts={','.join(hosts) if hosts else '<cached>'} "
        f"grimoire_home={'sync' if grimoire_home_needed else 'skip'}"
    )

    grimoire = GrimoireSession(
        args.grimoire_host,
        Path(args.grimoire_key),
        args.grimoire_cores,
        args.grimoire_max_jobs,
    )
    if not args.dry_run:
        grimoire.open()

    link_dir = Path(tempfile.mkdtemp(prefix="vmb-links."))
    failed_hosts: list[str] = []
    try:
        for host in hosts:
            target = f"{repo_dir}#nixosConfigurations.{host}.config.system.build.toplevel"
            out_link = link_dir / f"result-{host}"
            log(f"=== evaluating {host} ===")
            try:
                dry = run_cmd(
                    ["nix", "build", "--no-link", "--dry-run", "--json", *attic_extra_args, target],
                    capture=True,
                )
                drvs_to_build = parse_dry_run_drvs(dry.stderr)
                heavy_drvs = select_heavy_drvs_for_grimoire(drvs_to_build) if drvs_to_build else []
                log(
                    f"{host}: {len(drvs_to_build)} derivation(s) to build, "
                    f"{len(heavy_drvs)} selected for grimoire offload"
                )
                if args.dry_run:
                    continue

                if heavy_drvs and grimoire.active:
                    grimoire.offload(heavy_drvs)

                run_cmd(["nix", "build", "--out-link", str(out_link), *attic_extra_args, target])
                log(f"pushing {host} closure to {args.attic_cache}")
                run_cmd(["attic", "push", args.attic_cache, str(out_link)])
            except subprocess.CalledProcessError as exc:
                log(
                    f"{host}: build/push failed (exit {exc.returncode}); "
                    "continuing with remaining hosts"
                )
                failed_hosts.append(host)
            finally:
                out_link.unlink(missing_ok=True)

        if grimoire_home_needed:
            desired_hjem = eval_grimoire_hjem_state(repo_dir, args.grimoire_home_attr)
            if desired_hjem is not None:
                if args.dry_run:
                    log(f"dry-run: grimoire Hjem target={hjem_state_digest(desired_hjem)}")
                elif grimoire.active:
                    flake_url = f"git+{args.repo_url}?ref={args.branch}&rev={commit}"
                    flake_attr = f"hjemConfigurations.{json.dumps(args.grimoire_home_attr)}"
                    if grimoire.sync_home(desired_hjem, flake_url, flake_attr):
                        grimoire_home_marker_file.write_text(f"{commit}\n", encoding="utf-8")
                else:
                    log("grimoire unavailable; deferring Hjem sync to next run")
    finally:
        grimoire.cleanup_remote_paths()
        grimoire.close()
        shutil.rmtree(link_dir, ignore_errors=True)

    if args.dry_run:
        return 0

    if builds_needed:
        if not failed_hosts:
            marker_file.write_text(f"{commit}\n", encoding="utf-8")
        if not args.no_gc:
            log("running nix store gc to keep vega root disk lean")
            run_cmd(["nix", "store", "gc"])
    if failed_hosts:
        log(f"morning run finished with failed host(s): {', '.join(failed_hosts)}")
        return 1
    log(f"completed morning run for commit {commit[:12]}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
