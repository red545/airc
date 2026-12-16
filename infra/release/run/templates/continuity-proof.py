"""Run on buildmac after staging; emit public identity facts, never private signing names."""
from pathlib import Path
import hashlib,json,os,plistlib,subprocess,sys,time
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


build=sys.argv[1]
assert build.isdigit() and len(build)==12
cache=Path.home()/'arcfork/updates-cache/public'
old=cache/'@@PREV_BUILD@@/Airc.app'
new=cache/build/'Airc.app'
def info(app):return plistlib.loads((app/'Contents/Info.plist').read_bytes())
def requirement(app):
    result=subprocess.run(['codesign','-d','-r-',str(app)],capture_output=True,text=True,check=True)
    return next(line for line in (result.stdout+'\n'+result.stderr).splitlines() if line.startswith('designated =>'))
a,b=info(old),info(new)
assert a['CFBundleVersion']=='@@PREV_BUILD@@' and a['CFBundleShortVersionString']=='@@PREV_VERSION@@'
assert a['AircRevision']=='@@PREV_REVISION@@'
assert b['CFBundleVersion']==build and b['CFBundleShortVersionString']=='@@VERSION@@'
assert b['AircRevision']=='BUILDREV_TBD'
for key in ['CFBundleIdentifier','SUFeedURL','SUPublicEDKey']:
    assert a[key]==b[key],key+' changed'
assert b['CFBundleIdentifier']=='com.aircbrowser.Airc'
assert b['SUPublicEDKey']==(Path.home()/'arcfork/work/@@AGENT@@-tools/infra/release/sparkle-public-key.txt').read_text().strip()
engine_uuid=subprocess.check_output(['dwarfdump','--uuid',str(new/'Contents/Frameworks/Airc Framework.framework/Airc Framework')],text=True)
assert '@@ENGINE_UUID@@' in engine_uuid,'Wrong public engine UUID'
dr=requirement(old)
assert dr==requirement(new),'Designated requirement changed'
for app in [old,new]:
    subprocess.run(['codesign','--verify','--deep','--strict',str(app)],check=True,capture_output=True)
    stapler_validate(app)
print(json.dumps({'passed':True,'from':'@@PREV_BUILD@@','to':build,'source':b['AircRevision'],
    'bundleIdentifier':b['CFBundleIdentifier'],'feed':b['SUFeedURL'],'publicEdDSAKey':b['SUPublicEDKey'],
    'sameDesignatedRequirement':True,'designatedRequirementSHA256':hashlib.sha256(dr.encode()).hexdigest(),
    'engineUUID':'@@ENGINE_UUID@@','oldAndNewSignaturesAndStaplesValid':True},indent=2))
