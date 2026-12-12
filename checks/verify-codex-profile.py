#!/usr/bin/env python3
"""Validate a layered SecondBrain Codex profile TOML with the pinned Codex binary."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import tempfile
import tomllib
from pathlib import Path


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-cfg", required=True)
    parser.add_argument("--profile-cfg", required=True)
    parser.add_argument("--profile-name", required=True)
    parser.add_argument("--codex-bin", required=True)
    parser.add_argument("--expected-command", required=True)
    parser.add_argument("--expected-args-json", required=True)
    parser.add_argument("--expected-approval-policy", required=True)
    parser.add_argument("--expected-reasoning-effort", default="")
    parser.add_argument("--expected-default-approval-mode", default="")
    parser.add_argument("--expected-tools-json", default="")
    parser.add_argument("--forbidden-tools-json", default="")
    return parser.parse_args()


def tool_set(names: object) -> set[str]:
    assert isinstance(names, list) and names and all(isinstance(name, str) for name in names), names
    tools = set(names)
    assert len(tools) == len(names), f"duplicate tool in {names!r}"
    return tools


def main() -> int:
    args = parse_args()
    profile = tomllib.loads(Path(args.profile_cfg).read_text(encoding="utf-8"))
    assert profile["approval_policy"] == args.expected_approval_policy, profile
    if args.expected_reasoning_effort:
        assert profile["model_reasoning_effort"] == args.expected_reasoning_effort, profile

    mcp = profile["mcp_servers"]["secondbrain"]
    expected_args = json.loads(args.expected_args_json)
    assert mcp["required"] is True, mcp
    assert mcp["command"] == args.expected_command, mcp
    assert mcp["args"] == expected_args, mcp
    if args.expected_default_approval_mode:
        assert mcp["default_tools_approval_mode"] == args.expected_default_approval_mode, mcp

    enabled_tools = tool_set(mcp.get("enabled_tools"))
    if args.expected_tools_json:
        assert enabled_tools == tool_set(json.loads(args.expected_tools_json)), mcp
    if args.forbidden_tools_json:
        for tool_name in json.loads(args.forbidden_tools_json):
            assert tool_name not in enabled_tools, mcp

    with tempfile.TemporaryDirectory(prefix=f"{args.profile_name}-codex-profile-") as tmp:
        root = Path(tmp)
        fake_home = root / "home"
        codex_home = root / "codex"
        work = root / "work"
        fake_home.mkdir(mode=0o700)
        codex_home.mkdir(mode=0o700)
        work.mkdir(mode=0o700)
        (codex_home / "config.toml").symlink_to(args.base_cfg)
        (codex_home / f"{args.profile_name}.config.toml").symlink_to(args.profile_cfg)

        env = {
            "PATH": os.environ.get("PATH", ""),
            "HOME": str(fake_home),
            "CODEX_HOME": str(codex_home),
        }
        layered = json.loads(
            subprocess.check_output(
                [args.codex_bin, "-p", args.profile_name, "mcp", "get", "secondbrain", "--json"],
                env=env,
                text=True,
            )
        )
        assert layered["transport"]["command"] == mcp["command"], layered
        assert layered["transport"]["args"] == mcp["args"], layered
        assert tool_set(layered["enabled_tools"]) == enabled_tools, layered

        # Pass a dummy API key inside the offline Nix sandbox so Codex 0.177+
        # advances past its pre-session login check into required-MCP startup.
        strict_env = {**env, "CODEX_API_KEY": "sk-sandbox-preflight"}
        strict = subprocess.run(
            [
                args.codex_bin,
                "--strict-config",
                "-p",
                args.profile_name,
                "exec",
                "--ephemeral",
                "--skip-git-repo-check",
                "-C",
                str(work),
                "-s",
                "read-only",
                "preflight",
            ],
            env=strict_env,
            input="",
            capture_output=True,
            text=True,
        )
        combined = strict.stdout + strict.stderr
        assert "Error loading config.toml" not in combined, combined
        assert "required MCP servers failed to initialize: secondbrain" in combined, combined

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
