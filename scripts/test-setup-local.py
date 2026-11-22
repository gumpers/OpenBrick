#!/usr/bin/env python3
"""Exercise setup staging and token permissions with isolated fake build tools."""
import json, os, pathlib, plistlib, shutil, stat, subprocess, tempfile
REPO = pathlib.Path(__file__).resolve().parents[1]
# Resolve symlinks: macOS temp dirs live under /var, which setup-local.sh sees as /private/var.
root = pathlib.Path(tempfile.mkdtemp(prefix='still-setup-test-')).resolve()
(root/'scripts').mkdir(); (root/'Native/URLData').mkdir(parents=True); (root/'Native/Signing').mkdir(parents=True); (root/'bin').mkdir()
shutil.copy(REPO/'scripts/setup-local.sh',root/'scripts/setup-local.sh')
shutil.copy(REPO/'scripts/generate_xcode.py',root/'scripts/generate_xcode.py')
for p in ['Native/URLData/prefilter.bin','Native/URLData/url-prefilter.json','Native/Signing/PhoneHost-Info.plist']:
    if p.endswith('.plist'):
        plistlib.dump({'original': p}, open(root/p, 'wb'))
    else:
        (root/p).write_text('original-'+p)
fake_swift = '''#!/bin/sh
mkdir -p .build/spm-local/out/Products/Debug .build/pir-local/release
cat > .build/spm-local/out/Products/Debug/stillctl <<'X'
#!/bin/sh
mkdir -p "$2"
printf '%s' '{"sharding":{"shardCount":1}}' > "$2/url-config.json"
printf bin > "$2/prefilter.bin"
printf manifest > "$2/url-prefilter.json"
X
cat > .build/pir-local/release/PIRProcessDatabase <<'X'
#!/bin/sh
printf shard > url-0.bin
printf params > url-0.params.txtpb
X
cat > .build/pir-local/release/PIRService <<'X'
#!/bin/sh
exit 0
X
chmod +x .build/spm-local/out/Products/Debug/stillctl .build/pir-local/release/PIRProcessDatabase .build/pir-local/release/PIRService
'''
(root/'bin/swift').write_text(fake_swift); (root/'bin/swift').chmod(0o755)
(root/'bin/xcodebuild').write_text('#!/bin/sh\nexit 0\n'); (root/'bin/xcodebuild').chmod(0o755)
(root/'scripts/build-protection.sh').write_text('#!/bin/sh\n[ -n "$STILL_XCODE_PROJECT" ] && [ -n "$STILL_URL_DATA_PATH" ] && [ -f "$STILL_PHONE_INFO_PLIST" ]\npython3 scripts/generate_xcode.py --project-path "$STILL_XCODE_PROJECT"\nprintf "%s %s\\n" "$1" "$2" >> "$OUT/build-calls"\n[ "${TEST_FAIL:-0}" = 0 ]\n'); (root/'scripts/build-protection.sh').chmod(0o755)
env=os.environ.copy(); env['PATH']=str(root/'bin')+':'+env['PATH']
for fail, option, mode in (('0','--build-native','unsigned'), ('0','--build-native-signed','signed'), ('1','--build-native-signed','signed')):
    env['TEST_FAIL']=fail
    result=subprocess.run(['sh','scripts/setup-local.sh','--server-url=http://my-mac.local:8080',option,'--start'],cwd=root,env=env,capture_output=True,text=True)
    assert result.returncode == (0 if fail=='0' else 1), (result.returncode,result.stderr)
    for p in ['Native/URLData/prefilter.bin','Native/URLData/url-prefilter.json','Native/Signing/PhoneHost-Info.plist']:
        if p.endswith('.plist'):
            assert plistlib.load(open(root/p, 'rb')) == {'original': p}, p
        else:
            assert (root/p).read_text() == 'original-'+p, p
    runs=list((root/'.build/still-local').glob('run-*'))
    latest=max(runs,key=lambda x:x.stat().st_mtime_ns)
    token=(latest/'user-token.txt').read_text().strip()
    assert token not in result.stdout and token not in result.stderr
    assert stat.S_IMODE((latest/'user-token.txt').stat().st_mode)==0o600
    assert stat.S_IMODE((latest/'service-config.json').stat().st_mode)==0o600
    assert (latest/'build-calls').read_text().splitlines()[0] == 'mac '+mode
    info=plistlib.load(open(latest/'PhoneHost-Info.plist','rb'))
    assert info['NSPIRConfiguration']['PIRServerURL']=='http://my-mac.local:8080'
    assert info['original']=='Native/Signing/PhoneHost-Info.plist'
    project=root/'Native'/('StillLocal-'+latest.name+'.xcodeproj')
    project_text=(project/'project.pbxproj').read_text()
    assert '../.build/still-local/'+latest.name+'/dataset/prefilter.bin' in project_text
    assert '../.build/still-local/'+latest.name+'/PhoneHost-Info.plist' in project_text
    assert ('container:'+project.name) in (project/'xcshareddata/xcschemes/StillPhoneProtection.xcscheme').read_text()
    config=json.loads((latest/'service-config.json').read_text())
    assert config['issuerRequestUri']=='http://my-mac.local:8080/issue'
    assert pathlib.Path(config['usecases'][0]['fileStem']).parent == latest/'dataset'
print('mock setup success/failure restoration and private token checks passed')
