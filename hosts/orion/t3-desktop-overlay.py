"""Pinned v0.1.1 native background-rendering correction from cached T3.

HostedBrowserWebview.tsx: include serverDriven in renderingActive so native
server guests remain composited behind the UI when no local panel is shown.
The backend, browser profiles and native/headless selection remain upstream.
"""

import hashlib
from pathlib import Path
import re
import sys


ASSET = "apps/server/dist/client/assets/main-4JJ4sDZD.js"
SHA256 = "20f7ea19f530b147a3d8cfa3b32b10233a6d9db6b2c6f1351ca26165bad87a48"
BEFORE = "let Me=re||E||s||k,Ne;"
AFTER = "let Me=f||re||E||s||k,Ne;"
BINDING = "serverDriven:u,serverRendering:d}=e,f=u!==void 0&&u"


def strip_source_map(text):
    # The upstream source map describes the unmodified compiled asset.
    return re.sub(r"(?m)^//# sourceMappingURL=.*$", "", text).encode()


def corrected_asset(data):
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise ValueError("Cached desktop client hash changed; re-review the Orion correction")
    text = data.decode()
    if text.count(BEFORE) != 1 or text.count(BINDING) != 1:
        raise ValueError("Cached client expression/binding changed; refuse an approximate patch")
    text = text.replace(BEFORE, AFTER)
    return strip_source_map(text)


def mirror(source, destination, replacements):
    destination.mkdir(parents=True)
    missing = set(replacements) - {p.name for p in source.iterdir()}
    if missing:
        raise ValueError(f"Cached desktop layout changed: missing {sorted(missing)}")
    for child in source.iterdir():
        target = destination / child.name
        action = replacements.get(child.name)
        if action is None:
            target.symlink_to(child)
        elif isinstance(action, dict):
            mirror(child, target, action)
        else:
            data = child.read_bytes()
            correction = corrected_asset if action == "client" else lambda value: value
            target.write_bytes(correction(data))
            target.chmod(child.stat().st_mode & 0o777)


def build(source, destination):
    # CJS realpath/__dirname must resolve to this overlay; all other leaves
    # continue referencing the immutable cached CLI and desktop outputs.
    mirror(source, destination, {
        "apps": {
            "desktop": {"dist-electron": {"boot.cjs": "copy", "main.cjs": "copy"}},
            "server": {"dist": {
                "client": {"assets": {Path(ASSET).name: "client"}},
            }},
        },
    })


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
