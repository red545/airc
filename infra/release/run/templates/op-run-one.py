#!/usr/bin/env python3
# onepassword (from importcard's run-one.py), on buildmac: one scripted launch, foreground and dedicated, under
# scripts/ui-check-lock.py. Modes: op (synthetic extension + fake native hosts), op-real (+ the real 1Password
# extension from build/op-fixture, no account), p09b (parityp09b's CRX fixture), gate (test gate only), plain.
# The outer deadline samples and stops only this launch's own PID. Scratch data only (CFFIXED_USER_HOME).
import os, pathlib, signal, subprocess, sys, time
root = pathlib.Path.cwd()
engine, script, label, mode = sys.argv[1:5]
extras = sys.argv[5:]
app = root / ('build/Airc.app' if engine == 'webkit' else 'build/Airc-Chromium.app')
out = root / 'build/evidence' / label / engine / script
if out.exists():
    subprocess.run(['rm', '-rf', str(out)])
out.mkdir(parents=True)
data = out / 'data'; data.mkdir(); (data / 'Chromium').mkdir()
envs = ['--env', 'AIRC_UI_DEDICATED_SESSION=1', '--env', f'CFFIXED_USER_HOME={data}']
for kv in extras:
    if '=' in kv:
        envs += ['--env', kv]
gate = [f'--airc-data-dir={data}', '--use-mock-keychain']
if mode in ('op', 'op-real'):
    # Two "other browser" host folders and Airc's own, as an owner's Mac would have them (fake hosts only).
    a, b, own = out / 'hosts-chrome', out / 'hosts-arc', data / 'Chromium/NativeMessagingHosts'
    for d in (a, b, own):
        d.mkdir(parents=True)
    for d, names in ((a, ['org.airc.fake_host', 'org.airc.both', 'org.airc.own']), (b, ['org.airc.both', 'org.airc.only_b']), (own, ['org.airc.own'])):
        for n in names:
            (d / f'{n}.json').write_text('{}')
    os.symlink(str(a / 'org.airc.gone.json'), str(own / 'org.airc.gone.json'))
    envs += ['--env', f'AIRC_NATIVE_HOST_SOURCES={a}:{b}']
    if mode == 'op-real':
        envs += ['--env', f'AIRC_OP_EXTENSION={root}/build/op-fixture']
        envs += ['--env', f'AIRC_PP_EXTENSION={root}/build/pp-fixture']
    extra = gate + ['--airc-test=unpackedExtension,modalDialogs']
elif mode == 'p09b':
    envs += ['--env', f'AIRC_EXTENSION_FIXTURE={root}/build/fixture']
    extra = gate + ['--airc-test=contextMenu', '--ephemeral', '--host-resolver-rules=MAP chromewebstore.google.com 127.0.0.1', '--disable-features=HttpsUpgrades']
elif mode == 'gate':
    extra = gate + ['--airc-test=unpackedExtension']
else:
    extra = ['--ephemeral']
command = ['open', '-g', '-n', '-W', *envs, str(app), '--args', f'--engine={engine}', '--snapshot', str(out),
           '--script', script, '--data-dir', str(data), *extra]
print('command:', ' '.join(command), flush=True)
p = subprocess.Popen(command, env=dict(os.environ, AIRC_UI_DEDICATED_SESSION='1', AIRC_UI_LOCK_STRICT='1'))
executable = str(app / 'Contents/MacOS/Airc')


def own_pid():
    for line in subprocess.check_output(['ps', '-axo', 'pid=,command='], text=True).splitlines():
        pid, _, cmd = line.strip().partition(' ')
        if cmd.startswith(executable + ' ') and str(out) in cmd:
            return int(pid)
    return None


try:
    p.wait(timeout=310)
except subprocess.TimeoutExpired:
    pid = own_pid()
    if pid:
        subprocess.run(['sample', str(pid), '2', '-file', str(out / 'timeout.sample.txt')])
        os.kill(pid, signal.SIGTERM)
        time.sleep(2)
        if own_pid() == pid:
            os.kill(pid, signal.SIGKILL)
    p.terminate(); p.wait(timeout=10)
    raise SystemExit('FAIL outer timeout')
time.sleep(1)
if own_pid():
    pid = own_pid(); os.kill(pid, signal.SIGTERM)
# Fake hosts this run started must be gone too.
subprocess.run(['pkill', '-f', str(out) + '/fake-host-'])
log = out / 'log.txt'
if p.returncode or not log.exists():
    raise SystemExit('FAIL launch or no log')
print(log.read_text())
if 'FAIL' in log.read_text():
    sys.exit(1)
