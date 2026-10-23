"""Build only the settings helper with private fixture state and a private port."""
import json
from pathlib import Path
import socket
import subprocess
import tempfile

repo = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="orion-session-prepare-") as directory, socket.socket() as listener:
    root = Path(directory)
    state = root / "state"
    listener.bind(("127.0.0.1", 0))
    listener.listen()
    expression = '''
      let f = builtins.getFlake FLAKE;
          p = f.nixosConfigurations.orion.pkgs;
          d = import (f.outPath + "/hosts/orion/t3-desktop.nix") {
            pkgs = p; lib = p.lib; t3CodePackage = null; t3DesktopElectron = null;
            t3State = STATE; listenPort = PORT;
          };
      in d.prepare
    '''.replace("FLAKE", json.dumps("path:" + str(repo))).replace("STATE", json.dumps(str(state))).replace("PORT", str(listener.getsockname()[1]))
    built = subprocess.run(
        ["nix", "build", "--offline", "--impure", "--no-link", "--json", "--expr", expression],
        check=True, capture_output=True, text=True,
    )
    program = Path(json.loads(built.stdout)[0]["outputs"]["out"]) / "bin/t3-orion-desktop-prepare"

    def run(success):
        result = subprocess.run([str(program)], capture_output=True, text=True)
        assert (result.returncode == 0) == success, result.stderr

    run(False)
    assert not state.exists(), "occupied port must refuse before writing state"
    listener.close()

    settings = state / "userdata/desktop-settings.json"
    settings.parent.mkdir(parents=True, mode=0o700)
    settings.write_text('{"presentation":"keep","localEnvironmentEnabled":false}')
    run(True)
    value = json.loads(settings.read_text())
    assert value["presentation"] == "keep" and value["localEnvironmentEnabled"] is True
    assert value["linuxPasswordStore"] == "gnome-libsecret" and value["serverExposureMode"] == "local-only"
    assert settings.stat().st_mode & 0o777 == 0o600

    settings.write_text("fixture invalid JSON")
    run(False)
    assert settings.read_text() == "fixture invalid JSON"
    settings.unlink()
    target = root / "unrelated.json"
    target.write_text('{"unrelated":true}')
    settings.symlink_to(target)
    run(False)
    assert settings.is_symlink() and target.read_text() == '{"unrelated":true}'
    print("PASS: occupied port, settings preservation/mode, malformed JSON, symlink refusal")
