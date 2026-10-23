"""Isolated stock keyring bootstrap/restart test; no existing keyring is read.

Arguments: evaluated tools JSON (keyring/dbus/gdbus), small bundle build JSON.
DISPLAY is a marker for the metadata gate, not evidence of a graphical session.
"""
import json, os, pathlib, subprocess, sys, tempfile

tools = json.loads(pathlib.Path(sys.argv[1]).read_text())
build = json.loads(pathlib.Path(sys.argv[2]).read_text())[0]['outputs']['out']
gate = str(pathlib.Path(build) / 'wait-for-keyring/bin/t3-orion-wait-for-keyring')
child = r'''
import os, pathlib, subprocess, sys, time
keyring, gdbus, gate, phase = sys.argv[1:]
control = os.environ['GNOME_KEYRING_CONTROL']
daemon = subprocess.Popen([keyring, '--foreground', '--components=secrets', '--control-directory='+control], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
waiting = None
def call(path, method, *args):
    return subprocess.run([gdbus, 'call', '--session', '--timeout', '3', '--dest', 'org.freedesktop.secrets', '--object-path', path, '--method', method, *args], capture_output=True, text=True, timeout=5)
try:
    for _ in range(40):
        alias = call('/org/freedesktop/secrets', 'org.freedesktop.Secret.Service.ReadAlias', 'default')
        if alias.returncode == 0: break
        assert daemon.poll() is None, 'fixture keyring exited'
        time.sleep(.1)
    assert alias.returncode == 0, 'fixture bus unavailable'
    if phase == 'restart':
        collection = alias.stdout.split("'")[1]
        locked = call(collection, 'org.freedesktop.DBus.Properties.Get', 'org.freedesktop.Secret.Collection', 'Locked')
        assert locked.stdout.strip() == '(<true>,)', 'persistent keyring must relock after restart'
    waiting = subprocess.Popen([gate], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(.5)
    assert waiting.poll() is None, 'gate must wait before unlock'
    # Synthetic fixture password, never an existing account credential.
    previous = daemon
    daemon = subprocess.Popen([keyring, '--replace', '--unlock', '--foreground', '--components=secrets', '--control-directory='+control], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
    daemon.stdin.write('fixture-only-nonempty-password'); daemon.stdin.close()
    previous.wait(timeout=5)
    waiting.wait(timeout=10)
    assert waiting.returncode == 0, 'gate failed after unlock'
    assert (pathlib.Path(os.environ['XDG_DATA_HOME'])/'keyrings/login.keyring').is_file(), 'persistent login keyring not created'
    print('PASS:', phase, 'locked gate -> stdin unlock -> persistent keyring ready')
finally:
    if waiting is not None and waiting.poll() is None:
        waiting.terminate(); waiting.wait(timeout=5)
    daemon.terminate(); daemon.wait(timeout=5)
'''
with tempfile.TemporaryDirectory(prefix='orion-session-keyring-') as directory:
    root = pathlib.Path(directory)
    env = dict(os.environ)
    for name in ['GNOME_KEYRING_CONTROL','DBUS_SESSION_BUS_ADDRESS','DBUS_STARTER_ADDRESS','DBUS_STARTER_BUS_TYPE']:
        env.pop(name, None)
    for name, leaf in [('HOME','home'),('XDG_CONFIG_HOME','config'),('XDG_DATA_HOME','data'),('XDG_CACHE_HOME','cache'),('XDG_RUNTIME_DIR','runtime')]:
        path=root/leaf; path.mkdir(mode=0o700); env[name]=str(path)
    env['GNOME_KEYRING_CONTROL']=str(root/'runtime/keyring')
    env['DISPLAY']=':fixture-metadata-only'
    for phase in ['first-creation','restart']:
        result=subprocess.run([tools['dbus'], sys.executable, '-c', child, tools['keyring'], tools['gdbus'], gate, phase], env=env, timeout=35, capture_output=True, text=True)
        print(result.stdout)
        if result.returncode:
            print(result.stderr[-1600:]); sys.exit(result.returncode)
