"""Pinned v0.1.1 Orion native corrections; no T3 source build/runtime patching.

HostedBrowserWebview.tsx: include serverDriven in renderingActive so native
server guests remain composited behind the UI when no local panel is shown.
The native backend registers orion-auth independently of client profile reports
and rejects its headless fallback before creating a browser context.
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
BACKEND = "binCli-CAnqOn0G.mjs"
BACKEND_SHA256 = "c83ef2b2050833621dce85181c39a696e992f2e7506ef7c15498f7eb64967433"
ENTRY_SHA256 = "e014860cc71dbc7e9be7f4688617c98ec3a157abf5542705257f6c3b685bfcd0"
BACKEND_BEFORE = '''const BUILT_IN_BROWSER_PROFILES = [{
\tid: DEFAULT_BROWSER_PROFILE_ID,
\tname: "Default",
\tkind: "persistent"
}, {
\tid: "incognito",
\tname: "Incognito",
\tkind: "incognito"
}];'''
BACKEND_AFTER = BACKEND_BEFORE[:-3] + '''}, {
\tid: "orion-auth",
\tname: "Orion authenticated",
\tkind: "persistent"
}];'''
BACKEND_BINDING = '''function resolveBrowserProfiles(userProfiles) {
\tconst seen = new Set(BUILT_IN_BROWSER_PROFILES.map((profile) => profile.id));
\tconst resolved = [...BUILT_IN_BROWSER_PROFILES];'''
ATTACH_BEFORE = '''\t\tconst desktop = adopted === void 0 && await desktopRenders(snapshot) ? await connectDesktop(snapshot) : null;
\t\tconst isolatedContext ='''
NATIVE_REQUIRED = '''\t\tif (snapshot.profileId === "orion-auth" && adopted === void 0 && desktop === null) throw new Error("Orion authenticated browser requires the native desktop; no headless fallback.");'''
ATTACH_AFTER = ATTACH_BEFORE.replace("\n\t\tconst isolatedContext =", "\n" + NATIVE_REQUIRED + "\n\t\tconst isolatedContext =")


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


def corrected_backend(data):
    if hashlib.sha256(data).hexdigest() != BACKEND_SHA256:
        raise ValueError("Cached backend hash changed; re-review the Orion profile registration")
    text = data.decode()
    if text.count(BACKEND_BEFORE) != 1 or text.count(BACKEND_BINDING) != 1 or text.count(ATTACH_BEFORE) != 1:
        raise ValueError("Cached backend profile declaration/resolver changed")
    return strip_source_map(text.replace(BACKEND_BEFORE, BACKEND_AFTER).replace(ATTACH_BEFORE, ATTACH_AFTER))


def copied_entry(data):
    if hashlib.sha256(data).hexdigest() != ENTRY_SHA256 or data.count(BACKEND.encode()) != 1:
        raise ValueError("Cached backend entry changed; re-review relative module loading")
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
            correction = {"client": corrected_asset, "backend": corrected_backend,
                          "entry": copied_entry}.get(action, lambda value: value)
            target.write_bytes(correction(data))
            target.chmod(child.stat().st_mode & 0o777)


def build(source, destination):
    # CJS realpath/__dirname must resolve to this overlay; all other leaves
    # continue referencing the immutable cached CLI and desktop outputs.
    mirror(source, destination, {
        "apps": {
            "desktop": {"dist-electron": {"boot.cjs": "copy", "main.cjs": "copy"}},
            "server": {"dist": {
                # ESM realpath must keep the relative binCli import in this mirror.
                "bin.mjs": "entry", BACKEND: "backend",
                "client": {"assets": {Path(ASSET).name: "client"}},
            }},
        },
    })


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
