"""Pinned v0.1.3 remote viewport correction.

ServerBrowser: publish a native page's measured CSS viewport to remote viewers.
Rendering activity, profiles, native/headless selection and ownership stay upstream.
"""

import hashlib
from pathlib import Path
import re
import sys


BACKEND = "binCli-CS87O_lj.mjs"
BACKEND_SHA256 = "78c9e67f27e54215ef29ffee03020e23ad4a7d41aef7ff149d87aa48882514cf"
ENTRY_SHA256 = "d8898c1585d5532a3e836042447de91d23854b42758619edfb37a38f3118afd3"
VIEWPORT_BEFORE = """\tconst broadcastViewport = (tab) => {
\t\tconst size = layoutSize(tab);
\t\tif (!size) return;
\t\tfor (const viewer of tab.viewers) viewer.push({
\t\t\t_tag: "viewport",
\t\t\t...size
\t\t});
\t};"""
VIEWPORT_AFTER = """\tconst broadcastViewport = async (tab) => {
\t\tconst size = tab.desktop ? await readPageMetrics(tab.cdp) : layoutSize(tab);
\t\tif (!size) return;
\t\tfor (const viewer of tab.viewers) viewer.push({
\t\t\t_tag: "viewport",
\t\t\twidth: size.width,
\t\t\theight: size.height
\t\t});
\t};"""
ATTACH_BEFORE = """\t\tawait broadcastViewport(tab);
\t\tyield* promise(() => startScreencast(1));"""
ATTACH_AFTER = """\t\tif (tab.desktop) {
\t\t\tsession.on("Page.frameResized", () => {
\t\t\t\tvoid broadcastViewport(tab).catch(constVoid);
\t\t\t});
\t\t\tyield* promise(() => session.send("Page.enable"));
\t\t}
\t\tyield* promise(() => broadcastViewport(tab));
\t\tyield* promise(() => startScreencast(1));"""


def strip_source_map(text):
    # The upstream source map describes the unmodified compiled asset.
    return re.sub(r"(?m)^//# sourceMappingURL=.*$", "", text).encode()


def corrected_backend(data):
    if hashlib.sha256(data).hexdigest() != BACKEND_SHA256:
        raise ValueError("Cached backend hash changed; re-review the native viewport correction")
    text = data.decode()
    if text.count(VIEWPORT_BEFORE) != 1 or text.count("const readPageMetrics = async (cdp) => {") != 1:
        raise ValueError("Cached native metrics/viewport binding changed")
    if text.count("broadcastViewport(tab);") != 4:
        raise ValueError("Cached viewport callers changed")
    text = text.replace(VIEWPORT_BEFORE, VIEWPORT_AFTER)
    text = text.replace("broadcastViewport(tab);", "await broadcastViewport(tab);")
    if text.count(ATTACH_BEFORE) != 1:
        raise ValueError("Cached remote viewer attachment changed")
    return strip_source_map(text.replace(ATTACH_BEFORE, ATTACH_AFTER))


def copied_entry(data):
    if hashlib.sha256(data).hexdigest() != ENTRY_SHA256:
        raise ValueError("Cached backend entry changed; re-review local ESM imports")
    return data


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
            correction = {
                "backend": corrected_backend,
                "entry": copied_entry,
            }.get(action, lambda value: value)
            target.write_bytes(correction(data))
            target.chmod(child.stat().st_mode & 0o777)


def build(source, destination):
    # Keep both CJS and ESM entry resolution inside the overlay. Other leaves
    # continue referencing the immutable cached CLI and desktop outputs.
    mirror(source, destination, {
        "apps": {
            "desktop": {"dist-electron": {"boot.cjs": "copy", "main.cjs": "copy"}},
            "server": {"dist": {
                "bin.mjs": "entry",
                BACKEND: "backend",
            }},
        },
    })


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
