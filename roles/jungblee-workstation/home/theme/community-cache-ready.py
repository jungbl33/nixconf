import json
from pathlib import Path
import sys


root = Path(sys.argv[1])
selected = sys.argv[2:]

try:
    with (root / "catalog.json").open(encoding="utf-8") as stream:
        catalog = json.load(stream)
    entries = {
        entry.get("name", entry.get("id")): entry
        for entry in catalog
        if isinstance(entry, dict)
    }

    for template_id in selected:
        entry = entries[template_id]
        template_root = root / template_id
        with (template_root / ".noctalia-cache.json").open(
            encoding="utf-8"
        ) as stream:
            metadata = json.load(stream).get("files", {})

        for item in entry.get("files", []):
            name = item["name"]
            expected = item.get("md5", "").lower()
            recorded = metadata.get(name, "")
            if isinstance(recorded, dict):
                recorded = recorded.get("md5", "")
            if not (template_root / name).is_file():
                raise RuntimeError(f"missing cached file for {template_id}")
            if expected and str(recorded).lower() != expected:
                raise RuntimeError(f"incomplete cached file for {template_id}")
except (KeyError, OSError, TypeError, ValueError, RuntimeError):
    raise SystemExit(1)
