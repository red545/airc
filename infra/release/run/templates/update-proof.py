"""Run on buildmac under the UI lock, ONLY AFTER public feed verification.
Updates an unmodified copy of published @@PREV_VERSION@@ using its own Sparkle updater.
"""
from pathlib import Path
import signal
import json, os, plistlib, subprocess, sys, time, sqlite3, uuid, threading, hashlib, pwd
def stapler_validate(app, every=int(os.environ.get('AIRC_STAPLER_RETRY_EVERY', '120')),
                     limit=int(os.environ.get('AIRC_STAPLER_RETRY_S', '2400'))):
    """kitfix6 (release107): retry `stapler validate` only on Error 68 (Apple's ticket-delivery 503, ~30 min),
    every `every` s for at most `limit` s; notes go to stderr. Anything else raises at once, as check=True did."""
    waited = 0
    while True:
        r = subprocess.run(['xcrun', 'stapler', 'validate', str(app)], capture_output=True, text=True)
        if r.returncode == 0:
            return r
        if 'The validate action failed! Error 68' not in r.stdout + r.stderr or waited + every > limit:
            sys.stderr.write(r.stdout + r.stderr)
            raise subprocess.CalledProcessError(r.returncode, r.args, r.stdout, r.stderr)
        sys.stderr.write(f'stapler validate {app}: Error 68 (Apple ticket-delivery 503); retry in {every} s ({waited} of {limit} s)\n')
        time.sleep(every); waited += every


expected=sys.argv[1]
assert expected.isdigit() and len(expected)==12
expected_source=sys.argv[3]
manual=len(sys.argv)>4 and sys.argv[4]=='manual'
assert len(expected_source)==40
root=Path.home()/('arcfork/work/@@AGENT@@-update'+('-manual' if len(sys.argv)>4 and sys.argv[4]=='manual' else '')+'.noindex')
root.mkdir(exist_ok=False)
diagnostics=[Path.home()/'Library/Logs/DiagnosticReports',Path('/Library/Logs/DiagnosticReports')]
crashes_before={str(p) for folder in diagnostics for p in folder.glob('*')}
app=root/'installed/Airc.app'
home=root/'home'
data=home/'Airc'
(home/'Library').mkdir(parents=True)
data.mkdir()
# A fresh, synthetic schema-1 profile/Space proves that the real update retains data.
profile_id, space_id = str(uuid.uuid4()), str(uuid.uuid4())
profile = dict(id=profile_id, name='Release update proof profile', engineDirectory='Default', isDefault=True,
               archiveAfter='twelveHours', searchEngine='google', emoji='', createdAt=time.time(),
               color=dict(r=0.3,g=0.5,b=0.9,a=1))
space = dict(id=space_id, name='Release update proof space', profileID=profile_id, order=0,
             pinnedCollapsed=False, createdAt=time.time(),
             theme=dict(appearance='auto',colors=[],grain=0,intensity=0.81))
db=sqlite3.connect(data/'spaces.sqlite')
db.executescript('CREATE TABLE entities(kind TEXT NOT NULL,id TEXT NOT NULL,body TEXT NOT NULL,ts REAL NOT NULL,PRIMARY KEY(kind,id)); CREATE TABLE ops(seq INTEGER PRIMARY KEY AUTOINCREMENT,ts REAL NOT NULL,device TEXT NOT NULL,kind TEXT NOT NULL,id TEXT NOT NULL,op TEXT NOT NULL,body TEXT); CREATE TABLE meta(key TEXT PRIMARY KEY,value TEXT NOT NULL);')
for kind,body in [('profile',profile),('space',space)]:
    db.execute('INSERT INTO entities VALUES(?,?,?,?)',(kind,body['id'],json.dumps(body),time.time()))
db.executemany('INSERT INTO meta VALUES(?,?)',[('device',str(uuid.uuid4())),('schema','1'),('window',json.dumps(dict(selectedSpaceID=space_id,sidebarHidden=False,sidebarOnRight=False,sidebarWidth=228)))])
db.commit();db.close()
fixture={'profile':{k:profile[k] for k in ['id','name','engineDirectory','isDefault']},
         'space':{k:space[k] for k in ['id','name','profileID']}}
(root/'data-before.json').write_text(json.dumps(fixture,indent=2)+'\n')
def verify_data():
    connection=sqlite3.connect('file:'+str(data/'spaces.sqlite')+'?mode=ro',uri=True)
    assert connection.execute('PRAGMA integrity_check').fetchone()[0]=='ok'
    result={}
    for kind,expected_values in fixture.items():
        row=connection.execute('SELECT body FROM entities WHERE kind=? AND id=?',(kind,expected_values['id'])).fetchone()
        assert row,kind+' lost'
        body=json.loads(row[0]);result[kind]={k:body.get(k) for k in expected_values}
        assert result[kind]==expected_values,kind+' changed'
    connection.close();return result
subprocess.run(['ditto',str(Path.home()/'arcfork/updates-cache/public/@@PREV_BUILD@@/Airc.app'),str(app)],check=True)
info=lambda: plistlib.loads((app/'Contents/Info.plist').read_bytes())
assert info()['CFBundleVersion']=='@@PREV_BUILD@@'
assert info()['CFBundleIdentifier']=='com.aircbrowser.Airc'
assert info()['SUFeedURL']=='https://aircbrowser.com/appcast.xml'
exe=str(app/'Contents/MacOS/Airc')
def own_pids():
    rows=subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines()
    return [int(f[0]) for row in rows if len(f:=row.strip().split(None,1))==2 and f[1]==exe]
assert not own_pids()
def launch(timeline=None):
    extra=['--env','AIRC_LAUNCH_TIMELINE='+str(timeline)] if timeline else []
    subprocess.run(['open','-g','-n','--stderr',str(root/'stderr.log'),'--env','CFFIXED_USER_HOME='+str(home),
                    '--env','AIRC_TELEMETRY_ENABLED=0','--env','CFNETWORK_DIAGNOSTICS=3',*extra,str(app),'--args',
                    '--data-dir',str(data),'--use-mock-keychain',
                    '-SUEnableAutomaticChecks','NO' if manual else 'YES','-SUAutomaticallyUpdate','NO' if manual else 'YES'],check=True)
    for _ in range(80):
        pids=own_pids()
        if pids:return pids[0]
        time.sleep(.25)
    raise RuntimeError('scratch app did not launch')
# The frozen-source quit helper was compiled under both build locks before taking the UI lock.
source=Path(sys.argv[2]).resolve()
helper=source/'build/smoke-window'
assert helper.is_file(), 'Precompiled quit helper missing'
pid=None
predicate='processImagePath CONTAINS "/'+root.name+'/" OR processImagePath CONTAINS "/com.aircbrowser.Airc/org.sparkle-project.Sparkle/"'
stream_log=(root/'sparkle-verbose-stream.json').open('w')
stream=subprocess.Popen(['/usr/bin/log','stream','--level','debug','--style','ndjson','--predicate',predicate],stdout=stream_log,stderr=subprocess.STDOUT)
observer_stop=threading.Event()
def observe_archives():
    seen=set()
    with (root/'archive-observer.jsonl').open('w') as observed:
        while not observer_stop.is_set():
            rows=subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines()
            pids=[parts[0] for line in rows if len(parts:=line.strip().split(None,1))==2 and
                  (parts[1].startswith(str(root)+'/') or '/com.aircbrowser.Airc/org.sparkle-project.Sparkle/' in parts[1])]
            if pids:
                listing=subprocess.run(['/usr/sbin/lsof','-p',','.join(pids),'-Fn'],capture_output=True,text=True).stdout
                for line in listing.splitlines():
                    if not line.startswith('n') or expected not in line or not line.endswith(('.delta','.zip')):continue
                    name=line[1:]
                    if name in seen:continue
                    path=Path(name)
                    try:
                        record={'file':path.name,'bytes':path.stat().st_size,'sha256':hashlib.sha256(path.read_bytes()).hexdigest(),'time':time.time()}
                    except OSError:continue
                    seen.add(name);observed.write(json.dumps(record)+'\n');observed.flush()
            observer_stop.wait(.25)
observer=threading.Thread(target=observe_archives,daemon=True)
# release088 (lead, after 0.1.75's 59.85.249.88 timeouts): record where the updater connects. Every second: lsof -i of
# the app's and Sparkle's processes, and every non-loopback TCP socket of this user (nsurlsessiond included), plus DNS.
def dns_snapshot(tag):
    rows={'tag':tag,'time':time.time()}
    for host in ['aircbrowser.com','hpqylr02za4pig6a.public.blob.vercel-storage.com']:
        rows[host]=subprocess.run(['dscacheutil','-q','host','-a','name',host],capture_output=True,text=True).stdout
    with (root/'network-dns.jsonl').open('a') as f:f.write(json.dumps(rows)+'\n')
def observe_network():
    with (root/'network-lsof.jsonl').open('w') as out:
        while not observer_stop.is_set():
            rows=subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines()
            procs={parts[0]:parts[1] for line in rows if len(parts:=line.strip().split(None,1))==2 and
                  (parts[1].startswith(str(root)+'/') or '/org.sparkle-project.' in parts[1] or 'Sparkle' in parts[1])}
            mine=subprocess.run(['/usr/sbin/lsof','-nP','-a','-i','-p',','.join(procs)],capture_output=True,text=True).stdout if procs else ''
            tick=getattr(observe_network,'tick',0);observe_network.tick=tick+1
            everyone=[l for l in subprocess.run(['/usr/sbin/lsof','-nP','-iTCP'],capture_output=True,text=True).stdout.splitlines()[1:]
                      if '127.0.0.1' not in l and '[::1]' not in l and 'LISTEN' not in l] if tick%5==0 else None
            out.write(json.dumps({'time':time.time(),'processes':procs,'lsofProcesses':mine.splitlines(),'userTCP':everyone})+'\n');out.flush()
            # release088: 0.2 s for the app/Sparkle sockets (a ~2 s delta download fell between 1 s samples); all TCP every 1 s.
            observer_stop.wait(.2)
network_observer=threading.Thread(target=observe_network,daemon=True)
def interrupted(signum, frame):
    raise KeyboardInterrupt
signal.signal(signal.SIGTERM, interrupted)
preferences_snapshot=None
# release088: a loopback page sets a persistent cookie in 0.1.75; after the update 0.1.76 must send it back.
import http.server, socketserver
cookie_token=uuid.uuid4().hex
requests_seen=[]
class CookiePage(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        requests_seen.append({'path':self.path,'cookie':self.headers.get('Cookie',''),'time':time.time()})
        body=b'<!doctype html><title>release proof</title><p>release proof</p>'
        self.send_response(200);self.send_header('Content-Type','text/html')
        if self.path.startswith('/set'):
            self.send_header('Set-Cookie','@@AGENT@@='+cookie_token+'; Max-Age=86400; Path=/; HttpOnly; SameSite=Lax')
        self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body)
    def log_message(self,*a):pass
cookie_server=socketserver.TCPServer(('127.0.0.1',0),CookiePage);cookie_port=cookie_server.server_address[1]
threading.Thread(target=cookie_server.serve_forever,daemon=True).start()
def open_page(path):
    subprocess.run(['open','-g','-a',str(app),'http://127.0.0.1:%d%s'%(cookie_port,path)],check=True)
def wait_request(prefix,seconds=60):
    for _ in range(seconds*4):
        hits=[r for r in requests_seen if r['path'].startswith(prefix)]
        if hits:return hits[-1]
        time.sleep(.25)
    raise RuntimeError('page '+prefix+' never requested')
def helper_processes():
    rows=subprocess.check_output(['ps','-axo','pid=,comm='],text=True).splitlines()
    found=[]
    for row in rows:
        f=row.strip().split(None,1)
        if len(f)!=2 or not f[1].startswith(str(app)+'/') or '/Helpers/' not in f[1]:continue
        bundle=Path(f[1].split('.app/Contents/MacOS/')[0]+'.app')
        ident=plistlib.loads((bundle/'Contents/Info.plist').read_bytes())['CFBundleIdentifier'] if (bundle/'Contents/Info.plist').exists() else None
        found.append({'pid':int(f[0]),'helper':bundle.name,'bundleIdentifier':ident})
    return found
updater_error=None
try:
    subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
    pid=launch()
    observer.start();dns_snapshot('launch');network_observer.start()
    (root/'launched-pid.txt').write_text(str(pid)+'\n')
    verify_data()
    open_page('/set');set_hit=wait_request('/set');cookie_set_at=time.time()
    (root/'cookie-set.json').write_text(json.dumps({'port':cookie_port,'request':set_hit,'before':[h for h in helper_processes()]},indent=2)+'\n')
    if manual:
        # Fallback after a failed real attempt: no Sparkle. The published 0.1.76 replaces the app over the same data.
        time.sleep(15)
        subprocess.run([str(helper),'quit',str(pid),'60'],check=True)
        pid=None
        import shutil
        shutil.rmtree(app)
        subprocess.run(['ditto',str(Path.home()/'arcfork/updates-cache/public'/expected/'Airc.app'),str(app)],check=True)
        assert info()['CFBundleVersion']==expected
        print('PASS manual install of published '+expected+' over the @@PREV_VERSION@@ data (no Sparkle)',flush=True)
    else:
        log=data/'Updates.log'
        # release088: 0.1.75 has updretry. One Sparkle cycle INCLUDING its one quiet retry (5 s after a stalled
        # download) is one attempt: an 'aborted:' line only ends the attempt when no retry follows it within 15 s, or
        # when it comes after the retry's own check.
        aborted_seen=None
        for _ in range(300):
            text=log.read_text() if log.exists() else ''
            if 'ready '+expected+': installs on quit' in text:break
            retries=text.count('retrying once')
            if 'retry skipped' in text:
                dns_snapshot('retry-skipped');raise RuntimeError('quiet retry skipped; retain verbose logs')
            after_retry=text.split('retry: checking again',1)[1] if 'retry: checking again' in text else ''
            if 'aborted:' in after_retry or 'download of '+expected+' failed' in after_retry and 'aborted:' in after_retry:
                dns_snapshot('aborted-after-retry')
                raise RuntimeError('updater attempt (with its quiet retry) aborted; retain verbose logs')
            if 'aborted:' in text and not retries:
                aborted_seen=aborted_seen or time.time()
                if time.time()-aborted_seen>15:
                    dns_snapshot('aborted')
                    raise RuntimeError('updater attempt aborted and no quiet retry followed; retain verbose logs')
            if not own_pids():raise RuntimeError('old application exited before update was ready')
            time.sleep(1)
        else:raise RuntimeError('public updater did not verify/download expected build in 300 seconds')
        # release088: 0.1.75 has updatewarm (2d20745e): willInstallUpdateOnQuit checks the staged 0.1.76 and runs its
        # probe; Updates.log gets "warm-up: signature checked in X s, probe exit 1 in Y s". Wait for it (as warm-proof.py:
        # the line, then 5 s) and record it; its absence is reported, not a stop.
        ready_at=time.time()
        while 'warm-up:' not in text and time.time()-ready_at<90:
            time.sleep(.5);text=log.read_text()
        time.sleep(5);text=log.read_text()
        warm=[l for l in text.splitlines() if 'warm-up:' in l]
        (root/'warmup.json').write_text(json.dumps({'lines':warm,'waitedS':round(time.time()-ready_at,1),'load':os.getloadavg()},indent=2)+'\n')
        print(('PASS' if any('probe exit 1' in l for l in warm) else 'WARN')+' updatewarm in @@PREV_VERSION@@: '+(' | '.join(warm) or 'no warm-up line'),flush=True)
        (root/'updates-before-quit.log').write_text(text)
        (root/'retry-summary.json').write_text(json.dumps({'retries':text.count('retrying once'),'downloads':text.count('downloading '+expected),'stalls':[l for l in text.splitlines() if 'download stalled' in l or 'failed:' in l or 'aborted:' in l]},indent=2)+'\n')
        from update_delivery import check_delta
        with (root/'sparkle-verbose-stream.json').open(errors='replace') as events:
            check_delta(text, expected, pid, events, int(sys.argv[4]), int(sys.argv[5]))
        print('PASS verified delta GET from scratch process:',sys.argv[4],'bytes',flush=True)
        verify_data()
        print('PASS original @@PREV_VERSION@@ downloaded and verified public build '+expected,flush=True)
        time.sleep(max(0,15-(time.time()-cookie_set_at)))
        subprocess.run([str(helper),'quit',str(pid),'60'],check=True)
        pid=None
        for _ in range(120):
            try:
                if info()['CFBundleVersion']==expected:break
            except (FileNotFoundError,plistlib.InvalidFileException):pass
            time.sleep(1)
        else:raise RuntimeError('Sparkle did not replace the scratch installation')
    subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True)
    stapler_validate(app)
    assert info()['CFBundleShortVersionString']=='@@VERSION@@'
    assert info()['AircRevision']==expected_source
    engine_uuid=subprocess.check_output(['dwarfdump','--uuid',str(app/'Contents/Frameworks/Airc Framework.framework/Airc Framework')],text=True)
    assert '@@ENGINE_UUID@@' in engine_uuid
    # release088: the first launch after the update, timed (pre-main = the timeline's "main" mark, ms since the
    # kernel's process start; updatewarm: ~55-70 ms with the warm-up, 140-223 ms without). Sparkle doesn't relaunch on
    # an automatic install-on-quit; if it did, that launch has no timeline and is recorded as such.
    def read_timeline(path):
        # release088: attempt 1 read the file while Airc was still writing it (empty -> JSONDecodeError); wait for valid JSON.
        entries=None
        for _ in range(120):
            try: entries=json.loads(path.read_text()); break
            except (FileNotFoundError, ValueError): time.sleep(.5)
        if entries is None: entries=json.loads(path.read_text())
        first=lambda name:next((e['ms'] for e in entries if e['name']==name),None)
        return {'preMainMs':first('main'),'windowMs':first('window on screen')}
    time.sleep(3)
    pids=own_pids()
    launches={}
    if pids:
        pid=pids[0];launches['first']={'relaunchedBySparkle':True}
    else:
        t0=time.time();pid=launch(root/'timeline-first.json')
        subprocess.run([str(helper),'window',str(pid),'90'],check=True)
        launches['first']={'openToWindowS':round(time.time()-t0,2),'load':os.getloadavg(),**read_timeline(root/'timeline-first.json')}
    if pids: subprocess.run([str(helper),'window',str(pid),'90'],check=True)
    print('first launch after update: '+json.dumps(launches['first']),flush=True)
    time.sleep(8)
    assert pid in own_pids()
    check_from=len(requests_seen)
    open_page('/check');check_hit=wait_request('/check');time.sleep(3)
    helpers=helper_processes()
    whatsnew=(data/'WhatsNewState.json').read_text() if (data/'WhatsNewState.json').exists() else None
    after={'request':check_hit,'cookieKept':('@@AGENT@@='+cookie_token) in check_hit['cookie'],'helpers':helpers,'whatsNewState':whatsnew,
           'updatesLog':[l for l in (data/'Updates.log').read_text().splitlines() if "what's new" in l] if (data/'Updates.log').exists() else []}
    (root/'after-update.json').write_text(json.dumps(after,indent=2)+'\n')
    assert after['cookieKept'],'cookie set in @@PREV_VERSION@@ was not sent by @@VERSION@@'
    assert helpers and all((h['bundleIdentifier'] or '').startswith('com.aircbrowser.Airc.helper') for h in helpers),'renamed helpers not running'
    assert any('Renderer' in h['helper'] for h in helpers),'no renderer helper running'
    print('PASS cookie kept, renamed helpers running: '+', '.join(sorted({h['bundleIdentifier'] for h in helpers})),flush=True)
    subprocess.run([str(helper),'quit',str(pid),'60'],check=True)
    pid=None
    retained=verify_data()
    (root/'data-after.json').write_text(json.dumps(retained,indent=2)+'\n')
    # release088: a second, ordinary launch of 0.1.76 for comparison (same timeline marks).
    time.sleep(3)
    t0=time.time();pid=launch(root/'timeline-second.json')
    subprocess.run([str(helper),'window',str(pid),'90'],check=True)
    launches['second']={'openToWindowS':round(time.time()-t0,2),'load':os.getloadavg(),**read_timeline(root/'timeline-second.json')}
    print('second launch: '+json.dumps(launches['second']),flush=True)
    subprocess.run([str(helper),'quit',str(pid),'60'],check=True)
    pid=None
    (root/'launches.json').write_text(json.dumps(launches,indent=2)+'\n')
    print('PASS actual @@PREV_VERSION@@ → @@VERSION@@ scratch Sparkle install, target signature/staple and relaunch',flush=True)
    (root/'result.json').write_text(json.dumps({'passed':True,'from':'@@PREV_BUILD@@','to':expected,'version':'@@VERSION@@','source':expected_source,'engineUUID':'@@ENGINE_UUID@@','sameData':True,'downloadAttempts':0 if manual else 1,'mode':'manual' if manual else 'sparkle','deltaEvidenceReviewRequired':True})+'\n')
except Exception as failure:
    (root/'result.json').write_text(json.dumps({'passed':False,'from':'@@PREV_BUILD@@','to':expected,'version':'@@VERSION@@','source':expected_source,'downloadAttempts':0 if manual else 1,'mode':'manual' if manual else 'sparkle','error':repr(failure)})+'\n')
    raise
finally:
    cleanup=[]
    for p in own_pids():
        try:
            quit_result=subprocess.run([str(helper),'quit',str(p),'8'],capture_output=True,text=True,timeout=12)
            cleanup.append(dict(pid=p,action='quit',returncode=quit_result.returncode,stdout=quit_result.stdout,stderr=quit_result.stderr))
        except subprocess.TimeoutExpired:
            cleanup.append(dict(pid=p,action='quit',error='timeout'))
    for p in own_pids():
        cleanup.append(dict(pid=p,action='SIGTERM'))
        subprocess.run(['kill','-TERM',str(p)],check=False)
    for _ in range(8):
        if not own_pids(): break
        time.sleep(1)
    for p in own_pids():
        cleanup.append(dict(pid=p,action='SIGKILL'))
        subprocess.run(['kill','-KILL',str(p)],check=False)
    (root/'cleanup.json').write_text(json.dumps(cleanup,indent=2)+'\n')
    subprocess.run(['/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister','-u',str(app)],check=False)
    time.sleep(1)
    stream.terminate()
    try:stream.wait(timeout=5)
    except subprocess.TimeoutExpired:stream.kill();stream.wait()
    stream_log.close()
    observer_stop.set()
    if observer.is_alive():observer.join(timeout=10)
    if network_observer.is_alive():network_observer.join(timeout=10)
    # release088: Sparkle's and CFNetwork's own log of the attempt (download URL, task errors, remote endpoint), read-only.
    try:
        started=globals().get('proof_started_at') or ''
        log=subprocess.run(['/usr/bin/log','show','--style','compact','--last','20m','--predicate',
            'subsystem BEGINSWITH "org.sparkle-project" OR process CONTAINS "Sparkle" OR process == "Autoupdate" OR (subsystem == "com.apple.CFNetwork" AND (process == "Airc" OR process CONTAINS "Sparkle" OR process == "Downloader"))'],
            capture_output=True,text=True,timeout=120).stdout
        (root/'sparkle-log.txt').write_text(log)
    except Exception as e:(root/'sparkle-log.txt').write_text('log show failed: '+repr(e)+'\n')
    if (data/'Updates.log').exists(): (root/'Updates.log').write_bytes((data/'Updates.log').read_bytes())
    time.sleep(5)
    crashes=[]
    for folder in diagnostics:
        for path in folder.glob('*'):
            if str(path) in crashes_before or not path.is_file():continue
            raw=path.read_text(errors='replace')
            if 'Airc' in path.name or str(root) in raw:
                name=('system-' if str(folder).startswith('/Library/') else '')+path.name
                crashes.append(name);(root/name).write_text(raw)
    (root/'crash-audit.json').write_text(json.dumps({'newReports':crashes})+'\n')
    assert not crashes, 'New crash report during public update proof'
    assert not any(c.get('action') in ('SIGTERM','SIGKILL') or c.get('error') or c.get('returncode',0)!=0 for c in cleanup), 'Public update app did not quit cleanly'
