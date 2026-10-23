"""Linux integration check against the actual cached T3 desktop output.

Runs only fixture processes, on a private X display and D-Bus, with empty T3
state. Never pass a real browser profile. The fixture uses basic password
storage because it contains no real credentials; production keeps libsecret.

Use tree as the original failure control and main for mixed's graceful phase.
The Nix unit contract checks the 45-second budget and final cgroup cleanup mode.
"""

import argparse
import json
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess
import tempfile
import time




def descendants(parent):
    table = {}
    for entry in Path('/proc').iterdir():
        if not entry.name.isdigit():
            continue
        try:
            fields = (entry / 'stat').read_text().rsplit(')', 1)[1].split()
            table[int(entry.name)] = (int(fields[1]), fields[19])
        except (OSError, ValueError):
            pass
    owned = {parent}
    while True:
        expanded = owned | {pid for pid, (ppid, _) in table.items() if ppid in owned}
        if expanded == owned:
            break
        owned = expanded
    return {pid: table[pid][1] for pid in owned if pid in table}


def alive(pid, started):
    try:
        fields = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        return fields[19] == started and fields[0] != 'Z'
    except OSError:
        return False


def send(owned, sig):
    for pid, started in owned.items():
        if alive(pid, started):
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass


def run(args):
    mode = args.mode
    root = Path(tempfile.mkdtemp(prefix='t3-orion-shutdown-'))
    for name in ('state/userdata', 'config', 'data', 'cache', 'runtime', 'workspace'):
        (root / name).mkdir(parents=True, mode=0o700)
    settings = {'localEnvironmentEnabled': True, 'linuxPasswordStore': 'basic',
                'serverExposureMode': 'local-only', 'tailscaleServeEnabled': False}
    (root / 'state/userdata/desktop-settings.json').write_text(json.dumps(settings))
    with socket.socket() as listener:
        listener.bind(('127.0.0.1', 0))
        port = listener.getsockname()[1]
    display = next(f':{n}' for n in range(220, 300)
                   if not Path(f'/tmp/.X{n}-lock').exists()
                   and not Path(f'/tmp/.X11-unix/X{n}').exists())
    authority = str(root / 'Xauthority')
    subprocess.run([args.xauth, '-f', authority, 'add', display, '.', secrets.token_hex(16)],
                   check=True, capture_output=True)
    env = {k: v for k, v in os.environ.items()
           if not k.startswith('T3') and k not in ('ELECTRON_RUN_AS_NODE', 'NODE_OPTIONS',
                'DBUS_STARTER_ADDRESS', 'DBUS_STARTER_BUS_TYPE', 'SSH_AUTH_SOCK')}
    env.update({'DISPLAY': display, 'XAUTHORITY': authority,
                'XDG_CONFIG_HOME': str(root / 'config'), 'XDG_DATA_HOME': str(root / 'data'),
                'XDG_CACHE_HOME': str(root / 'cache'), 'XDG_RUNTIME_DIR': str(root / 'runtime'),
                'T3CODE_HOME': str(root / 'state'), 'T3CODE_PORT': str(port),
                'T3CODE_HOST': '127.0.0.1', 'T3CODE_AUTO_BOOTSTRAP_PROJECT_FROM_CWD': 'false',
                'T3CODE_DISABLE_AUTO_UPDATE': 'true', 'T3CODE_SERVER_BROWSER_SANDBOX': '1'})
    log = (root / 'process.log').open('wb')
    bus = subprocess.Popen([args.dbus_daemon, '--session', '--nofork', '--print-address=1',
                            '--address=unix:path=' + str(root / 'runtime/bus')],
                           env=env, stdout=subprocess.PIPE, stderr=log)
    env['DBUS_SESSION_BUS_ADDRESS'] = bus.stdout.readline().decode().strip()
    display_process = subprocess.Popen([args.xvfb, display, '-auth', authority, '-nolisten',
                                      'tcp', '-screen', '0', '1280x800x24', '-noreset'],
                                     env=env, stdout=log, stderr=log)
    desktop = None
    owned = {}
    try:
        for _ in range(100):
            if Path('/tmp/.X11-unix/X' + display[1:]).exists():
                break
            if display_process.poll() is not None:
                raise RuntimeError('private display failed')
            time.sleep(0.05)
        desktop = subprocess.Popen([args.electron, '--password-store=basic', args.desktop],
                                   cwd=root / 'workspace', env=env, stdout=log, stderr=log,
                                   start_new_session=True)
        ready = False
        for _ in range(300):
            if desktop.poll() is not None:
                raise RuntimeError(f'desktop exited before backend ready: {desktop.returncode}')
            try:
                with socket.create_connection(('127.0.0.1', port), timeout=0.1):
                    ready = True
                break
            except OSError:
                time.sleep(0.1)
        if not ready:
            raise RuntimeError('isolated backend did not become ready')
        time.sleep(3)
        owned = descendants(desktop.pid)
        print(json.dumps({'stage': 'ready', 'mode': mode, 'pid': desktop.pid,
                          'processes': len(owned), 'root': str(root)}), flush=True)
        started = time.monotonic()
        if mode == 'tree':
            send({pid: value for pid, value in owned.items() if pid != desktop.pid}, signal.SIGTERM)
        desktop.send_signal(signal.SIGTERM)
        try:
            code = desktop.wait(timeout=35)
        except subprocess.TimeoutExpired:
            code = None
        elapsed = round(time.monotonic() - started, 3)
        time.sleep(0.5)
        remaining = [pid for pid, token in owned.items() if alive(pid, token)]
        text = (root / 'process.log').read_text(errors='replace')
        interesting = [line for line in text.splitlines() if any(part in line for part in
                       ('GPU process launch failed', 'GPU process isn\'t usable',
                        'before-quit received', 'process signal received'))]
        print(json.dumps({'stage': 'stopped', 'mode': mode, 'returncode': code,
                          'elapsed': elapsed, 'remaining': remaining,
                          'diagnostics': interesting[-12:]}), flush=True)
        if mode == 'tree':
            assert code == -signal.SIGTRAP, 'the whole-tree control must reproduce SIGTRAP'
            assert "GPU process isn't usable" in text, 'expected the original GPU fatal path'
        else:
            assert code == 0, 'parent-first shutdown must exit successfully'
            assert not remaining, 'parent-first shutdown left a fixture process alive'
        with socket.socket() as probe:
            probe.settimeout(0.5)
            assert probe.connect_ex(('127.0.0.1', port)) != 0, 'fixture backend port stayed open'
    finally:
        if desktop is not None:
            owned.update(descendants(desktop.pid))
            send(owned, signal.SIGTERM)
            time.sleep(0.5)
            send(owned, signal.SIGKILL)
            if desktop.poll() is None:
                desktop.wait(timeout=5)
        for child in (display_process, bus):
            if child.poll() is None:
                child.terminate()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
                    child.wait()
        log.close()


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('mode', choices=('tree', 'main'))
    for name in ('electron', 'desktop', 'xvfb', 'xauth', 'dbus-daemon'):
        parser.add_argument('--' + name, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    run(args)
