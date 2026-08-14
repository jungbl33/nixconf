import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tomllib


MD5_RE = re.compile(r"^[0-9a-fA-F]{32}$")
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_.-]+$")
CONFIG_DIR_REFERENCE_RE = re.compile(
    r"\{\{\s*config_dir\s*\}\}/([A-Za-z0-9_.][A-Za-z0-9_./-]*)"
)
COMMAND_FIELDS = ("pre_hook", "post_hook", "input_path_dynamic", "output_path_dynamic")


def safe_relative_path(value: object) -> Path:
    if not isinstance(value, str) or not value:
        raise ValueError("invalid_relative_path")
    raw_parts = value.split("/")
    relative = Path(*raw_parts)
    if (
        relative.is_absolute()
        or any(part in ("", ".", "..") for part in raw_parts)
        or not relative.parts
    ):
        raise ValueError("unsafe_relative_path")
    return relative


def safe_template_id(value: str) -> bool:
    return value not in (".", "..") and SAFE_ID_RE.fullmatch(value) is not None


def safe_regular_path(root: Path, value: object) -> Path:
    relative = safe_relative_path(value)
    if root.is_symlink() or not root.is_dir():
        raise OSError("unsafe_cache_directory")

    candidate = root
    for component in relative.parts:
        candidate /= component
        if candidate.is_symlink():
            raise OSError("symlinked_cache_path")
    if not candidate.is_file():
        raise OSError("missing_cache_file")
    return candidate


def read_regular_bytes(path: Path) -> bytes:
    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(path, flags)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise OSError("cache path is not a regular file")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            return stream.read()
    finally:
        os.close(descriptor)


def file_md5(path: Path) -> str:
    digest = hashlib.md5(usedforsecurity=False)
    flags = os.O_RDONLY
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    descriptor = os.open(path, flags)
    try:
        if not stat.S_ISREG(os.fstat(descriptor).st_mode):
            raise OSError("cache path is not a regular file")
        with os.fdopen(descriptor, "rb", closefd=False) as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
    finally:
        os.close(descriptor)
    return digest.hexdigest()


def parse_catalog(root: Path) -> tuple[bool, bool, dict[str, object], set[str]]:
    catalog_path = root / "catalog.json"
    observed = catalog_path.is_symlink() or catalog_path.exists()
    if root.is_symlink() or catalog_path.is_symlink() or not catalog_path.is_file():
        return observed, False, {}, set()

    try:
        catalog = json.loads(read_regular_bytes(catalog_path))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return True, False, {}, set()

    rows = catalog.get("templates") if isinstance(catalog, dict) else catalog
    if not isinstance(rows, list):
        return True, False, {}, set()

    entries: dict[str, object] = {}
    duplicates: set[str] = set()
    for row in rows:
        if not isinstance(row, dict):
            continue
        template_id = row.get("name", row.get("id"))
        if not isinstance(template_id, str) or not safe_template_id(template_id):
            continue
        if template_id in entries:
            duplicates.add(template_id)
            continue
        entries[template_id] = row
    return True, True, entries, duplicates


def cache_observed(template_root: Path) -> bool:
    if template_root.is_symlink():
        return True
    if not template_root.is_dir():
        return False
    try:
        return any(template_root.iterdir())
    except OSError:
        return True


def catalog_files(files: object) -> list[tuple[str, str]]:
    if not isinstance(files, list) or not files:
        raise ValueError("empty_catalog_files")
    parsed: list[tuple[str, str]] = []
    seen: set[str] = set()
    for item in files:
        if not isinstance(item, dict):
            raise TypeError("invalid_catalog_file")
        name = item.get("name")
        expected = item.get("md5")
        safe_relative_path(name)
        if (
            not isinstance(name, str)
            or name in seen
            or not isinstance(expected, str)
            or not MD5_RE.fullmatch(expected)
        ):
            raise ValueError("invalid_catalog_file")
        seen.add(name)
        parsed.append((name, expected.lower()))
    return parsed


def inspect_manifest(
    template_id: str,
    template_root: Path,
    catalog_file_names: set[str],
) -> tuple[bool, str]:
    try:
        if "template.toml" not in catalog_file_names:
            return False, "manifest_not_catalogued"
        manifest_path = safe_regular_path(template_root, "template.toml")
        manifest = tomllib.loads(read_regular_bytes(manifest_path).decode("utf-8"))
        catalog = manifest.get("catalog")
        templates = manifest.get("templates")
        if (
            not isinstance(catalog, dict)
            or template_id not in catalog
            or not isinstance(catalog[template_id], dict)
            or not isinstance(templates, dict)
            or not templates
        ):
            return False, "manifest_invalid"

        for entry in templates.values():
            if not isinstance(entry, dict):
                return False, "manifest_invalid"

            input_paths: list[object] = []
            modes = entry.get("input_path_modes")
            if (
                isinstance(modes, dict)
                and isinstance(modes.get("dark"), str)
                and isinstance(modes.get("light"), str)
            ):
                input_paths.extend((modes["dark"], modes["light"]))
            elif "input_path" in entry:
                input_paths.append(entry["input_path"])
            elif "input_path_dynamic" not in entry:
                return False, "manifest_invalid"

            for input_path in input_paths:
                relative = safe_relative_path(input_path).as_posix()
                if relative not in catalog_file_names:
                    return False, "manifest_dependency_not_catalogued"
                safe_regular_path(template_root, relative)

            if "apply_script" in entry:
                relative = safe_relative_path(entry["apply_script"]).as_posix()
                if relative not in catalog_file_names:
                    return False, "manifest_dependency_not_catalogued"
                safe_regular_path(template_root, relative)

            for field in COMMAND_FIELDS:
                command = entry.get(field)
                if command is None:
                    continue
                if not isinstance(command, str) or not command:
                    return False, "manifest_invalid"
                references = CONFIG_DIR_REFERENCE_RE.findall(command)
                if "config_dir" in command and not references:
                    return False, "manifest_invalid"
                for reference in references:
                    relative = safe_relative_path(reference).as_posix()
                    if relative not in catalog_file_names:
                        return False, "manifest_dependency_not_catalogued"
                    safe_regular_path(template_root, relative)
    except (
        OSError,
        TypeError,
        UnicodeDecodeError,
        ValueError,
        tomllib.TOMLDecodeError,
    ):
        return False, "manifest_dependency_missing"
    return True, ""


def inspect_id(
    root: Path,
    template_id: str,
    catalog_observed: bool,
    catalog_valid: bool,
    entries: dict[str, object],
    duplicates: set[str],
) -> dict:
    state = {
        "id": template_id,
        "observed": False,
        "rerender_ready": False,
        "catalog_current": False,
        "metadata_current": False,
        "bytes_current": False,
        "current": False,
        "content_fingerprint": "",
        "reason": "cache_unobserved",
    }

    if not safe_template_id(template_id):
        state["reason"] = "invalid_selected_id"
        return state
    template_root = root / template_id
    state["observed"] = cache_observed(template_root)
    if not catalog_observed:
        state["reason"] = "catalog_unobserved"
        return state
    if not catalog_valid:
        state["reason"] = "catalog_invalid"
        return state
    if template_id not in entries:
        state["reason"] = "catalog_entry_absent"
        return state
    if template_id in duplicates:
        state["reason"] = "catalog_entry_ambiguous"
        return state

    try:
        catalog_entry = entries[template_id]
        if not isinstance(catalog_entry, dict):
            raise TypeError("invalid_catalog_entry")
        # Pinned Noctalia supports inline catalog topology, but this inspector
        # cannot prove that its generated template.toml matches that topology.
        # Refuse to call it current instead of silently reusing a files-only
        # generation fingerprint.
        if catalog_entry.get("templates") not in (None, {}):
            state["reason"] = "inline_catalog_topology_unsupported"
            return state
        files = catalog_files(catalog_entry.get("files"))
        catalog_file_names = {name for name, _ in files}
        state["catalog_current"] = True
        state["content_fingerprint"] = hashlib.sha256(
            json.dumps(
                catalog_entry,
                sort_keys=True,
                separators=(",", ":"),
            ).encode("utf-8")
        ).hexdigest()
    except (TypeError, ValueError):
        state["reason"] = "catalog_entry_invalid"
        return state

    rerender_ready, manifest_reason = inspect_manifest(
        template_id,
        template_root,
        catalog_file_names,
    )
    state["rerender_ready"] = rerender_ready

    try:
        metadata_path = safe_regular_path(template_root, ".noctalia-cache.json")
        metadata_document = json.loads(read_regular_bytes(metadata_path))
        if not isinstance(metadata_document, dict):
            raise TypeError("invalid cache metadata")
        metadata = metadata_document.get("files")
        if not isinstance(metadata, dict):
            raise TypeError("invalid cache metadata")
        for name, expected in files:
            recorded = metadata[name]
            if isinstance(recorded, dict):
                recorded = recorded.get("md5")
            if not isinstance(recorded, str) or recorded.lower() != expected:
                raise ValueError("stale cache metadata")
        state["metadata_current"] = True
    except (
        KeyError,
        OSError,
        TypeError,
        UnicodeDecodeError,
        ValueError,
        json.JSONDecodeError,
    ):
        state["reason"] = "metadata_not_current"

    try:
        for name, expected in files:
            cached_path = safe_regular_path(template_root, name)
            if file_md5(cached_path) != expected:
                raise ValueError("stale cached bytes")
        state["bytes_current"] = True
    except (OSError, ValueError):
        if state["metadata_current"]:
            state["reason"] = "bytes_not_current"

    state["current"] = all(
        state[field]
        for field in (
            "rerender_ready",
            "catalog_current",
            "metadata_current",
            "bytes_current",
        )
    )
    if state["current"]:
        state["reason"] = "current"
    elif not state["rerender_ready"]:
        state["reason"] = manifest_reason
    return state


def main() -> int:
    parser = argparse.ArgumentParser()
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--json", action="store_true", dest="as_json")
    output.add_argument("--frontier", action="store_true", dest="as_frontier")
    parser.add_argument("root", type=Path)
    parser.add_argument("ids", nargs="*")
    args = parser.parse_args()

    catalog_observed, catalog_valid, entries, duplicates = parse_catalog(args.root)
    states = [
        inspect_id(
            args.root,
            template_id,
            catalog_observed,
            catalog_valid,
            entries,
            duplicates,
        )
        for template_id in args.ids
    ]
    observed_ids = [state["id"] for state in states if state["observed"]]
    ready_ids = [state["id"] for state in states if state["rerender_ready"]]
    current_ids = [state["id"] for state in states if state["current"]]

    if args.as_json:
        report = {
            "version": 1,
            "catalog_observed": catalog_observed,
            "catalog_valid": catalog_valid,
            "selected_ids": args.ids,
            "observed_ids": observed_ids,
            "ready_ids": ready_ids,
            "current_ids": current_ids,
            "ids": states,
        }
        print(json.dumps(report, sort_keys=True, separators=(",", ":")))
    elif args.as_frontier:
        current = (state for state in states if state["current"])
        print(
            "\n".join(
                f"{state['id']}:{state['content_fingerprint']}" for state in current
            )
        )
    elif current_ids:
        print("\n".join(current_ids))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        raise SystemExit(1)
