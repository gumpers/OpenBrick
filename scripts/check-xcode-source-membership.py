#!/usr/bin/env python3
"""Check source build-phase membership without generating or modifying an Xcode project.

Run: python3 scripts/check-xcode-source-membership.py [--project Native/Still.xcodeproj]
     python3 scripts/check-xcode-source-membership.py --self-test
On macOS, also compile with xcodebuild: this static check is not a build.
"""
from hashlib import sha1
from pathlib import Path
import argparse
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def ident(name):
    return sha1(name.encode()).hexdigest()[:24].upper()


def check(root, project):
    path = project / 'project.pbxproj'
    try:
        data = path.read_text()
    except OSError as error:
        return [f'Cannot read {path}: {error}']
    errors = []
    # The generator uses deterministic IDs for source file references, build files and phases.
    # Check actual PBXSourcesBuildPhase entries, not merely the presence of a path in the project.
    groups = {
        'core': sorted((root / 'Sources/StillCore').rglob('*.swift')),
        'app': sorted((root / 'Sources/StillApp').rglob('*.swift')),
        'macfilterhost': sorted((root / 'Sources/StillApp').rglob('*.swift')),
        'urlfilterhost': sorted((root / 'Sources/StillApp').rglob('*.swift')),
        'storehost': sorted((root / 'Sources/StillApp').rglob('*.swift')),
        'macfilter': [root / 'Native/Adapters/SharedPolicySnapshot.swift',
                      root / 'Native/Adapters/Mac/StillFilterDataProvider.swift',
                      root / 'Native/Adapters/Mac/main.swift'],
        'monitor': [root / 'Native/Adapters/ActivityMonitor/StillActivityMonitor.swift',
                    root / 'Sources/StillCore/Lockdown.swift',
                    root / 'Sources/StillPacketTunnel/MediaTunnelContract.swift',
                    root / 'Sources/StillCore/Tighten.swift',
                    root / 'Sources/StillApp/TightenShield.swift',
                    root / 'Sources/StillCore/MediaRelockLog.swift',
                    root / 'Sources/StillCore/AppDeletionWindow.swift',
                    root / 'Sources/StillApp/AppDeletionShield.swift'],
        'shieldconfiguration': [root / 'Native/Adapters/ShieldConfiguration/StillShieldConfiguration.swift',
                                root / 'Sources/StillCore/MomentOfChoiceShield.swift',
                                root / 'Sources/StillCore/Lockdown.swift'],
        'shieldaction': [root / 'Native/Adapters/ShieldAction/StillShieldAction.swift'],
        'controls': [root / 'Native/Adapters/Controls/StillControls.swift',
                     root / 'Sources/StillApp/OpenTightenIntent.swift'],
        'lockscreen': [root / 'Native/Adapters/LockScreen/StillLockScreen.swift',
                       root / 'Native/Adapters/LockScreen/PresenceWidget.swift',
                       root / 'Native/Adapters/LockScreen/PresenceArt.swift',
                       root / 'Sources/StillCore/Lockdown.swift',
                       root / 'Sources/StillCore/Tighten.swift',
                       root / 'Sources/StillCore/ProtectionState.swift',
                       root / 'Sources/StillCore/AppDeletionWindow.swift',
                       root / 'Sources/StillCore/LockScreenPresence.swift',
                       root / 'Sources/StillCore/PresenceActivityPlan.swift',
                       root / 'Native/Adapters/LockScreen/PresenceLiveActivity.swift',
                       root / 'Sources/StillApp/PresenceActivityAttributes.swift',
                       root / 'Sources/StillCore/BrickWall.swift',
                       root / 'Sources/StillApp/StillDesign.swift',
                       root / 'Sources/StillApp/BrickWallView.swift'],
        'mediatunnel': [root / 'Native/Adapters/MediaTunnel/MediaTunnelProvider.swift'],
        'urlfilter': [root / 'Sources/StillCore/PIRServiceEndpoint.swift',
                      root / 'Native/Adapters/URLFilter/URLPrefilterArtifact.swift',
                      root / 'Native/Adapters/URLFilter/StillURLFilterControlProvider.swift'],
    }
    for target, paths in groups.items():
        phase_id = ident(target + 'sources')
        target_ids = {'core': 'coretarget', 'app': 'apptarget', 'macfilterhost': 'macfilterhosttarget',
                      'urlfilterhost': 'urlfilterhosttarget', 'storehost': 'storehosttarget', 'urlfilter': 'urlfiltertarget',
                      'macfilter': 'macfiltertarget', 'monitor': 'monitortarget',
                      'shieldconfiguration': 'shieldconfigurationtarget', 'shieldaction': 'shieldactiontarget',
                      'lockscreen': 'lockscreentarget', 'controls': 'controlstarget', 'mediatunnel': 'mediatunneltarget'}
        target_id = ident(target_ids[target])
        target_match = re.search(r'(?m)^' + target_id + r' = \{ isa = PBXNativeTarget;[^\n]*?buildPhases = \(([^)]*)\);', data)
        if not target_match or phase_id not in {v.strip() for v in target_match.group(1).split(',')}:
            errors.append(f'{target}: source phase not attached to target')
        match = re.search(r'(?m)^' + phase_id + r' = \{ isa = PBXSourcesBuildPhase;[^\n]*?files = \(([^)]*)\);', data)
        if not match:
            errors.append(f'{target}: source phase missing')
            continue
        phase_ids = {v.strip() for v in match.group(1).split(',') if v.strip()}
        expected_ids = {ident('build' + target + source.relative_to(root).as_posix()) for source in paths}
        for extra in sorted(phase_ids - expected_ids):
            errors.append(f'{target}: unexpected source build-phase entry: {extra}')
        for source in paths:
            rel = source.relative_to(root).as_posix()
            if not source.is_file():
                errors.append(f'{target}: required source does not exist: {rel}')
                continue
            file_id = ident(rel)
            build_id = ident('build' + target + rel)
            if build_id not in phase_ids:
                errors.append(f'{target}: missing source build-phase entry: {rel}')
            if not re.search(r'(?m)^' + build_id + r' = \{ isa = PBXBuildFile; fileRef = ' + file_id + r';', data):
                errors.append(f'{target}: missing build-file reference: {rel}')
            if not re.search(r'(?m)^' + file_id + r' = \{ isa = PBXFileReference;[^\n]*?path = "\.\./' + re.escape(rel) + r'";', data):
                errors.append(f'{target}: missing source-file reference: {rel}')
    return errors


def self_test():
    with tempfile.TemporaryDirectory(prefix='still-membership-test-') as temp:
        root = Path(temp)
        (root / 'scripts').mkdir()
        shutil.copyfile(ROOT / 'scripts/generate_xcode.py', root / 'scripts/generate_xcode.py')
        for name in ['Sources/StillCore/Base.swift', 'Sources/StillCore/PIRServiceEndpoint.swift',
                     'Sources/StillApp/App.swift', 'Sources/StillCore/Lockdown.swift',
                     'Native/Adapters/SharedPolicySnapshot.swift', 'Native/Adapters/Mac/StillFilterDataProvider.swift',
                     'Native/Adapters/Mac/main.swift', 'Native/Adapters/ActivityMonitor/StillActivityMonitor.swift',
                     'Native/Adapters/URLFilter/URLPrefilterArtifact.swift',
                     'Native/Adapters/URLFilter/StillURLFilterControlProvider.swift',
                     'Sources/StillPacketTunnel/MediaTunnelContract.swift',
                     'Native/Adapters/MediaTunnel/MediaTunnelProvider.swift',
                     'Sources/StillCore/Tighten.swift', 'Sources/StillApp/TightenShield.swift',
                     'Sources/StillCore/MediaRelockLog.swift', 'Sources/StillCore/AppDeletionWindow.swift', 'Sources/StillApp/AppDeletionShield.swift',
                     'Sources/StillCore/MomentOfChoiceShield.swift',
                     'Native/Adapters/ShieldConfiguration/StillShieldConfiguration.swift',
                     'Native/Adapters/ShieldAction/StillShieldAction.swift',
                     'Sources/StillCore/ProtectionState.swift', 'Sources/StillCore/LockScreenPresence.swift',
                     'Sources/StillApp/StillDesign.swift',
                     'Sources/StillCore/BrickWall.swift', 'Sources/StillApp/BrickWallView.swift',
                     'Native/Adapters/LockScreen/StillLockScreen.swift', 'Native/Adapters/LockScreen/PresenceWidget.swift',
                     'Native/Adapters/LockScreen/PresenceArt.swift', 'Native/Adapters/LockScreen/PresenceLiveActivity.swift',
                     'Sources/StillCore/PresenceActivityPlan.swift', 'Sources/StillApp/PresenceActivityAttributes.swift',
                     'Sources/StillApp/PresenceActivityController.swift',
                     'Native/Adapters/Controls/StillControls.swift', 'Sources/StillApp/OpenTightenIntent.swift']:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('// fixture\n')
        project = root / 'Native/Fixture.xcodeproj'
        subprocess.run([sys.executable, str(root / 'scripts/generate_xcode.py'), '--project-path', str(project)],
                       check=True, capture_output=True, text=True)
        errors = check(root, project)
        if errors:
            raise AssertionError('fresh fixture project: ' + '; '.join(errors))
        new_app = root / 'Sources/StillApp/Nested/AddedLater.swift'
        new_app.parent.mkdir()
        new_app.write_text('// new app fixture\n')
        if not any('app: missing source build-phase entry: Sources/StillApp/Nested/AddedLater.swift' in e for e in check(root, project)):
            raise AssertionError('checker missed a new nested app source')
        new_source = root / 'Sources/StillCore/Nested/AddedLater.swift'
        new_source.parent.mkdir()
        new_source.write_text('// new fixture\n')
        errors = check(root, project)
        if not any('core: missing source build-phase entry: Sources/StillCore/Nested/AddedLater.swift' in e for e in errors):
            raise AssertionError('checker missed a new StillCore source')
        subprocess.run([sys.executable, str(root / 'scripts/generate_xcode.py'), '--project-path', str(project)],
                       check=True, capture_output=True, text=True)
        errors = check(root, project)
        if errors:
            raise AssertionError('regenerated fixture project: ' + '; '.join(errors))
        # A removed or renamed source must not remain in the build phase.
        new_app.rename(new_app.with_suffix('.fixture'))
        if not any('app: unexpected source build-phase entry:' in e for e in check(root, project)):
            raise AssertionError('checker missed a removed app source')
        new_app.with_suffix('.fixture').rename(new_app)
        # A file reference alone must not mask missing target membership.
        pbx = project / 'project.pbxproj'
        text = pbx.read_text()
        build_id = ident('buildcoreSources/StillCore/Nested/AddedLater.swift')
        phase_id = ident('coresources')
        text = re.sub(r'(?m)^(' + phase_id + r' = \{ isa = PBXSourcesBuildPhase;[^\n]*?files = \()([^)]*)(\);)',
                      lambda m: m.group(1) + m.group(2).replace(build_id + ',', '') + m.group(3), text)
        pbx.write_text(text)
        if not any('core: missing source build-phase entry: Sources/StillCore/Nested/AddedLater.swift' in e for e in check(root, project)):
            raise AssertionError('checker accepted a file reference without phase membership')
    print('Source membership self-test passed (fresh, drift, regenerated, missing phase entry).')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, default=ROOT / 'Native/Still.xcodeproj')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    errors = check(ROOT, args.project.resolve())
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        print('Source membership drift detected; regenerate an appropriate project and review its diff.', file=sys.stderr)
        return 1
    print('Xcode source membership matches the inspected source tree.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
