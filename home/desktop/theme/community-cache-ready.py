import argparse
from collections.abc import Iterator, Sequence
import contextlib
from dataclasses import dataclass
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shlex
import stat
import tomllib


MD5_RE = re.compile(r"^[0-9a-fA-F]{32}$")
SAFE_ID_RE = re.compile(r"^[A-Za-z0-9_.-]+$")
CONFIG_DIR_TOKEN_RE = re.compile(r"\{\{\s*config_dir\s*\}\}")
CONFIG_DIR_REFERENCE_RE = re.compile(r"\{\{config_dir\}\}/([A-Za-z0-9_.][A-Za-z0-9_./-]*)")
COMMAND_FIELDS = ("pre_hook", "post_hook", "input_path_dynamic", "output_path_dynamic")


def safe_relative_path(value: object) -> Path:
    if not isinstance(value, str) or not value or "\x00" in value:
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


@contextlib.contextmanager
def open_cache_file(root: Path, relative: Path) -> Iterator[io.BufferedReader]:
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    dir_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | nofollow
    dir_fds: list[int] = []
    leaf_fd = -1
    stream: io.BufferedReader | None = None
    try:
        current_fd = os.open(root, dir_flags)
        dir_fds.append(current_fd)
        for component in relative.parts[:-1]:
            current_fd = os.open(component, dir_flags, dir_fd=current_fd)
            dir_fds.append(current_fd)
        leaf_fd = os.open(
            relative.parts[-1],
            os.O_RDONLY | nofollow | getattr(os, "O_NONBLOCK", 0),
            dir_fd=current_fd,
        )
        if not stat.S_ISREG(os.fstat(leaf_fd).st_mode):
            raise OSError("cache path is not a regular file")
        stream = os.fdopen(leaf_fd, "rb")
        leaf_fd = -1
        yield stream
    finally:
        if stream is not None:
            stream.close()
        elif leaf_fd >= 0:
            os.close(leaf_fd)
        for fd in reversed(dir_fds):
            os.close(fd)


def read_cache_bytes(root: Path, relative: Path) -> bytes:
    with open_cache_file(root, relative) as stream:
        return stream.read()


def cache_file_md5(root: Path, relative: Path) -> str:
    digest = hashlib.md5(usedforsecurity=False)
    with open_cache_file(root, relative) as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


@dataclass(frozen=True)
class CatalogFile:
    relative: Path
    name: str
    md5: str


@dataclass(frozen=True)
class Catalog:
    observed: bool
    valid: bool
    entries: dict[str, dict[str, object]]
    duplicates: set[str]


@dataclass(frozen=True)
class TemplateState:
    id: str
    observed: bool = False
    rerender_ready: bool = False
    catalog_current: bool = False
    metadata_current: bool = False
    bytes_current: bool = False
    content_fingerprint: str = ""
    reason: str = ""

    @property
    def current(self) -> bool:
        return (
            self.rerender_ready
            and self.catalog_current
            and self.metadata_current
            and self.bytes_current
        )

    def to_dict(self) -> dict[str, object]:
        return {
            "id": self.id,
            "observed": self.observed,
            "rerender_ready": self.rerender_ready,
            "catalog_current": self.catalog_current,
            "metadata_current": self.metadata_current,
            "bytes_current": self.bytes_current,
            "current": self.current,
            "content_fingerprint": self.content_fingerprint,
            "reason": self.reason,
        }


def parse_catalog(root: Path) -> Catalog:
    try:
        catalog = json.loads(read_cache_bytes(root, Path("catalog.json")))
    except FileNotFoundError:
        return Catalog(observed=False, valid=False, entries={}, duplicates=set())
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return Catalog(observed=True, valid=False, entries={}, duplicates=set())

    rows = catalog.get("templates") if isinstance(catalog, dict) else catalog
    if not isinstance(rows, list):
        return Catalog(observed=True, valid=False, entries={}, duplicates=set())

    entries: dict[str, dict[str, object]] = {}
    duplicates: set[str] = set()
    for row in rows:
        if not isinstance(row, dict):
            continue
        raw_name = row.get("name")
        template_id = raw_name if raw_name is not None else row.get("id")
        if not isinstance(template_id, str) or not safe_template_id(template_id):
            continue
        if template_id in entries:
            duplicates.add(template_id)
            continue
        entries[template_id] = row
    return Catalog(observed=True, valid=True, entries=entries, duplicates=duplicates)


def cache_observed(template_root: Path) -> bool:
    try:
        st = os.lstat(template_root)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    if not stat.S_ISDIR(st.st_mode):
        return True
    try:
        return any(template_root.iterdir())
    except OSError:
        return True


def catalog_files(files: object) -> list[CatalogFile] | None:
    if not isinstance(files, list) or not files:
        return None
    parsed: list[CatalogFile] = []
    seen: set[str] = set()
    for item in files:
        if not isinstance(item, dict):
            return None
        raw_name = item.get("name")
        expected = item.get("md5")
        try:
            relative = safe_relative_path(raw_name)
        except ValueError:
            return None
        name = relative.as_posix()
        if (
            name in seen
            or not isinstance(expected, str)
            or not MD5_RE.fullmatch(expected)
        ):
            return None
        seen.add(name)
        parsed.append(CatalogFile(relative=relative, name=name, md5=expected.lower()))
    return parsed


def inspect_manifest(
    template_id: str,
    template_root: Path,
    catalog_file_names: set[str],
    manifest_bytes: bytes | None,
) -> str | None:
    if "template.toml" not in catalog_file_names:
        return "manifest_not_catalogued"
    if manifest_bytes is None:
        return "manifest_dependency_missing"
    try:
        manifest = tomllib.loads(manifest_bytes.decode("utf-8"))
    except (UnicodeDecodeError, tomllib.TOMLDecodeError):
        return "manifest_invalid"

    catalog = manifest.get("catalog")
    templates = manifest.get("templates")
    if (
        not isinstance(catalog, dict)
        or template_id not in catalog
        or not isinstance(catalog[template_id], dict)
        or not isinstance(templates, dict)
        or not templates
    ):
        return "manifest_invalid"

    dependency_paths: list[object] = []
    for entry in templates.values():
        if not isinstance(entry, dict):
            return "manifest_invalid"

        if "input_path_modes" in entry:
            modes = entry["input_path_modes"]
            if (
                not isinstance(modes, dict)
                or not isinstance(modes.get("dark"), str)
                or not isinstance(modes.get("light"), str)
            ):
                return "manifest_invalid"
            dependency_paths.extend((modes["dark"], modes["light"]))
        elif "input_path" in entry:
            dependency_paths.append(entry["input_path"])
        elif "input_path_dynamic" not in entry:
            return "manifest_invalid"

        if "apply_script" in entry:
            dependency_paths.append(entry["apply_script"])

        for field in COMMAND_FIELDS:
            command = entry.get(field)
            if command is None:
                continue
            if not isinstance(command, str) or not command:
                return "manifest_invalid"
            if "config_dir" not in command:
                continue
            # Keep template whitespace inside one shell word, then require
            # that the entire argument names a single literal dependency.
            normalized = CONFIG_DIR_TOKEN_RE.sub("{{config_dir}}", command)
            try:
                arguments = shlex.split(normalized)
            except ValueError:
                return "manifest_invalid"
            for argument in arguments:
                if "config_dir" in argument:
                    reference = CONFIG_DIR_REFERENCE_RE.fullmatch(argument)
                    if reference is None:
                        return "manifest_invalid"
                    dependency_paths.append(reference[1])

    for dependency in dependency_paths:
        try:
            relative = safe_relative_path(dependency)
        except ValueError:
            return "manifest_invalid"
        if relative.as_posix() not in catalog_file_names:
            return "manifest_dependency_not_catalogued"
        if relative == Path("template.toml"):
            continue
        try:
            with open_cache_file(template_root, relative):
                pass
        except OSError:
            return "manifest_dependency_missing"
    return None


def metadata_is_current(
    template_root: Path,
    files: Sequence[CatalogFile],
) -> bool:
    try:
        metadata_document = json.loads(
            read_cache_bytes(template_root, Path(".noctalia-cache.json"))
        )
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return False
    if not isinstance(metadata_document, dict):
        return False
    metadata = metadata_document.get("files")
    if not isinstance(metadata, dict):
        return False
    for item in files:
        if item.name not in metadata:
            return False
        recorded = metadata[item.name]
        if isinstance(recorded, dict):
            recorded = recorded.get("md5")
        if not isinstance(recorded, str) or recorded.lower() != item.md5:
            return False
    return True


def bytes_are_current(
    template_root: Path,
    files: Sequence[CatalogFile],
    manifest_bytes: bytes | None,
) -> bool:
    for item in files:
        if item.name == "template.toml":
            if manifest_bytes is None:
                return False
            actual = hashlib.md5(manifest_bytes, usedforsecurity=False).hexdigest()
        else:
            try:
                actual = cache_file_md5(template_root, item.relative)
            except OSError:
                return False
        if actual != item.md5:
            return False
    return True


def inspect_id(
    root: Path,
    template_id: str,
    catalog: Catalog,
) -> TemplateState:
    if not safe_template_id(template_id):
        return TemplateState(id=template_id, reason="invalid_selected_id")
    template_root = root / template_id
    observed = cache_observed(template_root)
    if not catalog.observed:
        return TemplateState(id=template_id, observed=observed, reason="catalog_unobserved")
    if not catalog.valid:
        return TemplateState(id=template_id, observed=observed, reason="catalog_invalid")
    if template_id not in catalog.entries:
        return TemplateState(id=template_id, observed=observed, reason="catalog_entry_absent")
    if template_id in catalog.duplicates:
        return TemplateState(id=template_id, observed=observed, reason="catalog_entry_ambiguous")

    catalog_entry = catalog.entries[template_id]
    # Pinned Noctalia supports inline catalog topology, but this inspector
    # cannot prove that its generated template.toml matches that topology.
    # Refuse to call it current instead of silently reusing a files-only
    # generation fingerprint.
    if catalog_entry.get("templates") not in (None, {}):
        return TemplateState(
            id=template_id,
            observed=observed,
            reason="inline_catalog_topology_unsupported",
        )
    files = catalog_files(catalog_entry.get("files"))
    if files is None:
        return TemplateState(id=template_id, observed=observed, reason="catalog_entry_invalid")
    catalog_file_names = {item.name for item in files}
    content_fingerprint = hashlib.sha256(
        json.dumps(
            catalog_entry,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
    ).hexdigest()

    manifest_bytes = None
    if "template.toml" in catalog_file_names:
        try:
            manifest_bytes = read_cache_bytes(template_root, Path("template.toml"))
        except OSError:
            pass
    manifest_reason = inspect_manifest(
        template_id, template_root, catalog_file_names, manifest_bytes
    )
    rerender_ready = manifest_reason is None
    metadata_current = metadata_is_current(template_root, files)
    bytes_current = bytes_are_current(template_root, files, manifest_bytes)

    if rerender_ready and metadata_current and bytes_current:
        reason = "current"
    elif manifest_reason is not None:
        reason = manifest_reason
    elif not metadata_current:
        reason = "metadata_not_current"
    else:
        reason = "bytes_not_current"

    return TemplateState(
        id=template_id,
        observed=observed,
        rerender_ready=rerender_ready,
        catalog_current=True,
        metadata_current=metadata_current,
        bytes_current=bytes_current,
        content_fingerprint=content_fingerprint,
        reason=reason,
    )


def inspect_ids(
    root: Path,
    ids: Sequence[str],
) -> tuple[Catalog, list[TemplateState]]:
    catalog = parse_catalog(root)
    return catalog, [inspect_id(root, template_id, catalog) for template_id in ids]


def frontier_from_states(states: Sequence[TemplateState]) -> list[str]:
    return sorted(
        {
            f"{state.id}:{state.content_fingerprint}"
            for state in states
            if state.current
        }
    )


def current_frontier(root: Path, ids: Sequence[str]) -> list[str]:
    _, states = inspect_ids(root, ids)
    return frontier_from_states(states)


def main() -> int:
    parser = argparse.ArgumentParser()
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--json", action="store_true", dest="as_json")
    output.add_argument("--frontier", action="store_true", dest="as_frontier")
    parser.add_argument("root", type=Path)
    parser.add_argument("ids", nargs="*")
    args = parser.parse_args()

    catalog, states = inspect_ids(args.root, args.ids)
    observed_ids = [state.id for state in states if state.observed]
    ready_ids = [state.id for state in states if state.rerender_ready]
    current_ids = [state.id for state in states if state.current]

    if args.as_json:
        report = {
            "version": 1,
            "catalog_observed": catalog.observed,
            "catalog_valid": catalog.valid,
            "selected_ids": args.ids,
            "observed_ids": observed_ids,
            "ready_ids": ready_ids,
            "current_ids": current_ids,
            "ids": [state.to_dict() for state in states],
        }
        print(json.dumps(report, sort_keys=True, separators=(",", ":")))
    elif args.as_frontier:
        print("\n".join(frontier_from_states(states)))
    elif current_ids:
        print("\n".join(current_ids))
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BrokenPipeError:
        raise SystemExit(1)
