#!/usr/bin/env python3
"""Allowlisted source archive: never includes local state, credentials, builds or Git metadata."""
from pathlib import Path
import hashlib, json, zipfile
root=Path(__file__).resolve().parents[1]
output=root/'Artifacts/Still-source.zip'; output.parent.mkdir(exist_ok=True)
allowed=['README.md','LICENSE','.gitignore','Package.swift','Sources','Tests','Native','docs','screenshots','scripts','LICENSES','Vendor']
excluded={'.git','.build','.swiftpm','Artifacts','xcuserdata','__pycache__','.DS_Store','progress.md','decision-log.md'}
files=[]
for name in allowed:
 path=root/name
 for p in ([path] if path.is_file() else sorted(path.rglob('*'))):
  rel=p.relative_to(root)
  if not p.is_file() or p.is_symlink() or any(part in excluded for part in rel.parts) or (p.name.startswith('.env') or p.name == 'LocalSigning.xcconfig') or p.suffix in {'.xcuserstate','.pyc','.p12','.p8','.mobileprovision','.provisionprofile'}: continue
  files.append(p)
with zipfile.ZipFile(output,'w',zipfile.ZIP_DEFLATED,compresslevel=6) as archive:
 for p in files: archive.write(p,Path('Still')/p.relative_to(root))
with zipfile.ZipFile(output) as archive:
 assert archive.testzip() is None
 assert all(not any(part in excluded or part.startswith('.env') for part in Path(name).parts) for name in archive.namelist())
summary={'file':output.name,'source_files':len(files),'bytes':output.stat().st_size,'sha256':hashlib.sha256(output.read_bytes()).hexdigest(),'excludes':'builds, Git, credentials/env files, app state, progress ledger'}
(root/'Artifacts/source-archive.json').write_text(json.dumps(summary,indent=2)+'\n')
print(json.dumps(summary,indent=2))
