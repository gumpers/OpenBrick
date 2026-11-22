#!/usr/bin/env python3
"""Fail when a target or Info.plist hard-codes a version or build number.

Run: python3 scripts/check-version-sources.py [--project Native/Still.xcodeproj]
     python3 scripts/check-version-sources.py --self-test
Every target must take MARKETING_VERSION and CURRENT_PROJECT_VERSION from Native/Signing/Protection.xcconfig
(or the archive script's command line), so an app and the extensions it embeds can never differ.
App Store Connect rejects an upload whose extensions don't match the app's version and build.
"""
from pathlib import Path
import argparse
import plistlib
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SETTINGS = ['MARKETING_VERSION', 'CURRENT_PROJECT_VERSION',
            'INFOPLIST_KEY_CFBundleVersion', 'INFOPLIST_KEY_CFBundleShortVersionString']
PLIST_KEYS = {'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'CFBundleShortVersionString': '$(MARKETING_VERSION)'}


def check(native, project, xcconfig):
    errors = []
    text = (project / 'project.pbxproj').read_text()
    for body, config in re.findall(r'(?m)^[0-9A-F]{24} = \{ isa = XCBuildConfiguration;.*?buildSettings = \{ ?(.*?) ?\}; name = (\w+); \};$', text):
        product = re.search(r'PRODUCT_NAME = "?([^;"]+)', body)
        for setting in SETTINGS:
            # Plain and SDK- or arch-conditional forms: KEY = v; "KEY[sdk=macosx*]" = v;
            for value in re.findall(r'(?:^|; ?)"?' + setting + r'(?:\[[^\]]*\])?"? = ("?)([^;"]*)\1;', body):
                if value[1] != '$(inherited)':
                    errors.append(f'{product.group(1) if product else "project"} ({config}): {setting} = {value[1]} '
                                  'is set here; only Protection.xcconfig or the archive command line may set it')
        plist = re.search(r'(?:^|; ?)INFOPLIST_FILE = "?([^;"]+)"?;', body)
        if plist:
            path = native / plist.group(1)
            if not path.is_file():
                errors.append(f'{product.group(1) if product else "project"} ({config}): INFOPLIST_FILE {plist.group(1)} does not exist')
                continue
            data = plistlib.loads(path.read_bytes())
            for key, expected in PLIST_KEYS.items():
                if key in data and data[key] != expected:
                    errors.append(f'{plist.group(1)}: {key} is {data[key]!r}, expected {expected!r}')
    xc = xcconfig.read_text()
    for setting in ('MARKETING_VERSION', 'CURRENT_PROJECT_VERSION'):
        defined = re.findall(r'(?m)^\s*' + setting + r'(?:\[[^\]]*\])?\s*=\s*(\S+)', xc)
        if len(defined) != 1:
            errors.append(f'{xcconfig.name}: {setting} must be defined exactly once (found {len(defined)})')
    return sorted(set(errors))


def self_test():
    with tempfile.TemporaryDirectory() as temp:
        native = Path(temp).resolve()
        project = native / 'X.xcodeproj'
        project.mkdir()
        (native / 'Ext.plist').write_bytes(plistlib.dumps({'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'CFBundleShortVersionString': '$(MARKETING_VERSION)'}))
        xcconfig = native / 'P.xcconfig'
        xcconfig.write_text('MARKETING_VERSION = 0.2.0\nCURRENT_PROJECT_VERSION = 1\n')
        good = ('AAAAAAAAAAAAAAAAAAAAAAAA = { isa = XCBuildConfiguration; buildSettings = { PRODUCT_NAME = App; GENERATE_INFOPLIST_FILE = YES; }; name = Debug; };\n'
                'BBBBBBBBBBBBBBBBBBBBBBBB = { isa = XCBuildConfiguration; buildSettings = { PRODUCT_NAME = Ext; INFOPLIST_FILE = Ext.plist; }; name = Debug; };\n')
        (project / 'project.pbxproj').write_text(good)
        assert check(native, project, xcconfig) == [], check(native, project, xcconfig)
        (project / 'project.pbxproj').write_text(good.replace('GENERATE_INFOPLIST_FILE = YES;', 'GENERATE_INFOPLIST_FILE = YES; MARKETING_VERSION = 1.0.0;'))
        assert any('MARKETING_VERSION = 1.0.0 is set here' in e for e in check(native, project, xcconfig)), 'missed a target literal'
        (project / 'project.pbxproj').write_text(good.replace('GENERATE_INFOPLIST_FILE = YES;', 'INFOPLIST_KEY_CFBundleVersion = 1;'))
        assert any('INFOPLIST_KEY_CFBundleVersion = 1 is set here' in e for e in check(native, project, xcconfig)), 'missed an Info.plist key setting'
        (project / 'project.pbxproj').write_text(good.replace('PRODUCT_NAME = App;', 'PRODUCT_NAME = App; CURRENT_PROJECT_VERSION = "$(inherited)";'))
        assert check(native, project, xcconfig) == [], '$(inherited) is allowed'
        (project / 'project.pbxproj').write_text(good.replace('PRODUCT_NAME = App;', 'PRODUCT_NAME = App; CURRENT_PROJECT_VERSION = "$(OTHER_BUILD)";'))
        assert any('CURRENT_PROJECT_VERSION = $(OTHER_BUILD) is set here' in e for e in check(native, project, xcconfig)), 'missed another variable'
        (project / 'project.pbxproj').write_text(good.replace('PRODUCT_NAME = App;', 'PRODUCT_NAME = App; "MARKETING_VERSION[sdk=macosx*]" = 1.0;'))
        assert any('MARKETING_VERSION = 1.0 is set here' in e for e in check(native, project, xcconfig)), 'missed an SDK-conditional setting'
        # GENERATE_INFOPLIST_FILE must not be mistaken for INFOPLIST_FILE.
        (project / 'project.pbxproj').write_text(good.replace('INFOPLIST_FILE = Ext.plist;', 'GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = Ext.plist;'))
        (native / 'Ext.plist').write_bytes(plistlib.dumps({'CFBundleVersion': '7'}))
        assert any("Ext.plist: CFBundleVersion is '7'" in e for e in check(native, project, xcconfig)), 'GENERATE_INFOPLIST_FILE hid the plist'
        (project / 'project.pbxproj').write_text(good.replace('INFOPLIST_FILE = Ext.plist;', 'INFOPLIST_FILE = Missing.plist;'))
        assert any('Missing.plist does not exist' in e for e in check(native, project, xcconfig)), 'missed a missing plist'
        (project / 'project.pbxproj').write_text(good)
        (native / 'Ext.plist').write_bytes(plistlib.dumps({'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'CFBundleShortVersionString': '$(MARKETING_VERSION)'}))
        (project / 'project.pbxproj').write_text(good)
        (native / 'Ext.plist').write_bytes(plistlib.dumps({'CFBundleVersion': '1', 'CFBundleShortVersionString': '$(MARKETING_VERSION)'}))
        assert any("Ext.plist: CFBundleVersion is '1'" in e for e in check(native, project, xcconfig)), 'missed a plist literal'
        (native / 'Ext.plist').write_bytes(plistlib.dumps({'CFBundleVersion': '$(CURRENT_PROJECT_VERSION)', 'CFBundleShortVersionString': '$(MARKETING_VERSION)'}))
        xcconfig.write_text('MARKETING_VERSION = 0.2.0\n')
        assert any('CURRENT_PROJECT_VERSION must be defined exactly once' in e for e in check(native, project, xcconfig)), 'missed the xcconfig'
    print('Version source self-test passed (clean, target literal, Info.plist key setting, $(inherited), other variable, SDK-conditional, GENERATE_INFOPLIST_FILE first, missing plist, plist literal, xcconfig).')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--project', type=Path, default=ROOT / 'Native/Still.xcodeproj')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    project = args.project.resolve()
    errors = check(project.parent, project, ROOT / 'Native/Signing/Protection.xcconfig')
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print('Every target takes its version and build from Protection.xcconfig or the archive command line.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
