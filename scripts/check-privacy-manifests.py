#!/usr/bin/env python3
"""Fail when a bundle calls a required-reason API that its privacy manifest doesn't declare.

Run: python3 scripts/check-privacy-manifests.py [--project Native/Still.xcodeproj]
     python3 scripts/check-privacy-manifests.py --self-test
For each native target in the generated project, it collects the Swift sources compiled into that
target plus the sources of the Swift package products it links (and their package dependencies),
finds required-reason API calls, and checks the target's PrivacyInfo.xcprivacy resource declares
each category. Over-declaring is allowed; missing declarations fail.
Apple's list: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
"""
from pathlib import Path
import argparse
import plistlib
import re
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
# Category -> patterns for direct calls. Comment lines are ignored.
CATEGORIES = {
    'NSPrivacyAccessedAPICategoryUserDefaults': [r'\bUserDefaults\b', r'@AppStorage\b', r'\bNSUserDefaults\b'],
    'NSPrivacyAccessedAPICategorySystemBootTime': [r'\bsystemUptime\b', r'\bmach_absolute_time\b'],
    'NSPrivacyAccessedAPICategoryFileTimestamp': [
        r'\.creationDate\b', r'\.modificationDate\b', r'\bfileModificationDate\b', r'\bcontentModificationDateKey\b',
        r'\bcreationDateKey\b', r'\bcontentModificationDate\b', r'\bgetattrlist(bulk|at)?\b', r'\bfgetattrlist\b', r'(?<![\w.])f?stat(at)?\(', r'(?<![\w.])lstat\('],
    'NSPrivacyAccessedAPICategoryDiskSpace': [
        r'\bvolumeAvailableCapacity\w*\b', r'\bvolumeTotalCapacityKey\b', r'\bsystemFreeSize\b', r'\bsystemSize\b',
        r'(?<![\w.])f?statv?fs\('],
    'NSPrivacyAccessedAPICategoryActiveKeyboards': [r'\bactiveInputModes\b'],
}


def objects(text):
    """id -> body for every one-line object the generator writes."""
    return dict(re.findall(r'(?m)^([0-9A-F]{24}) = \{ (.*) \};$', text))


def list_field(body, name):
    match = re.search(name + r' = \(([^)]*)\)', body)
    return [v.strip() for v in match.group(1).split(',') if v.strip()] if match else []


def field(body, name):
    match = re.search(name + r' = ("(?:[^"\\]|\\.)*"|[^;]+);', body)
    return match.group(1).strip('"') if match else None


def package_targets(root):
    """Swift package target name -> its package-target dependencies, from Package.swift."""
    text = (root / 'Package.swift').read_text()
    deps = {}
    for name, rest in re.findall(r'\.target\(name: "(\w+)"([^)]*)\)', text):
        found = re.search(r'dependencies: \[([^\]]*)\]', rest)
        deps[name] = re.findall(r'"(\w+)"', found.group(1)) if found else []
    return deps


def closure(names, deps):
    seen, stack = set(), list(names)
    while stack:
        name = stack.pop()
        if name not in seen:
            seen.add(name)
            stack.extend(deps.get(name, []))
    return seen


# A UserDefaults suite shared through an App Group needs reason 1C8F.1, not only CA92.1.
APP_GROUP_DEFAULTS = r'UserDefaults\(\s*suiteName:'
APP_GROUP_REASON = '1C8F.1'


def code_lines(text):
    """(line number, code) with /* */ blocks, // comments and string contents blanked out."""
    text = re.sub(r'/\*.*?\*/', lambda m: re.sub(r'[^\n]', ' ', m.group(0)), text, flags=re.S)
    for number, line in enumerate(text.splitlines(), 1):
        code, quoted, i = [], False, 0
        while i < len(line):
            ch = line[i]
            if not quoted and line.startswith('//', i):
                break
            if ch == '"' and (i == 0 or line[i - 1] != '\\'):
                quoted = not quoted
            code.append(ch if not quoted or ch == '"' else ' ')
            i += 1
        yield number, ''.join(code)


def used_categories(paths):
    used, group_defaults = {}, None
    for path in paths:
        for number, line in code_lines(path.read_text(errors='replace')):
            for category, patterns in CATEGORIES.items():
                if any(re.search(p, line) for p in patterns):
                    used.setdefault(category, f'{path}:{number}')
            if group_defaults is None and re.search(APP_GROUP_DEFAULTS, line):
                group_defaults = f'{path}:{number}'
    return used, group_defaults


def check(root, project):
    native = project.parent
    objs = objects((project / 'project.pbxproj').read_text())
    deps = package_targets(root)
    errors, report = [], []
    for target_id, body in objs.items():
        if 'isa = PBXNativeTarget' not in body:
            continue
        name = field(body, 'name')
        sources, packages, manifests = [], [], []
        for phase in list_field(body, 'buildPhases'):
            phase_body = objs.get(phase, '')
            for build in list_field(phase_body, 'files'):
                build_body = objs.get(build, '')
                ref = field(build_body, 'fileRef')
                product = field(build_body, 'productRef')
                if ref:
                    path = field(objs.get(ref, ''), 'path')
                    if not path:
                        continue
                    full = (native / path).resolve()
                    if 'PBXSourcesBuildPhase' in phase_body and full.suffix == '.swift':
                        sources.append(full)
                    if 'PBXResourcesBuildPhase' in phase_body and full.name == 'PrivacyInfo.xcprivacy':
                        manifests.append(full)
                if product:
                    packages.append(field(objs.get(product, ''), 'productName'))
        for package in sorted(closure([p for p in packages if p], deps)):
            sources += sorted((root / 'Sources' / package).rglob('*.swift'))
        used, group_defaults = used_categories(sources)
        product_type = field(body, 'productType') or ''
        if not used and 'framework' in product_type:
            continue  # A framework with no required-reason calls needs no manifest of its own.
        missing = [m for m in manifests if not m.is_file()]
        for m in missing:
            errors.append(f'{name}: its PrivacyInfo.xcprivacy is referenced but missing ({m})')
        manifests = [m for m in manifests if m.is_file()]
        if missing:
            continue
        if not manifests:
            errors.append(f'{name}: no PrivacyInfo.xcprivacy in its resources' + (f' (uses {", ".join(sorted(used))})' if used else ''))
            continue
        declared, reasons = set(), {}
        for manifest in manifests:
            data = plistlib.loads(manifest.read_bytes())
            for entry in data.get('NSPrivacyAccessedAPITypes', []):
                if entry.get('NSPrivacyAccessedAPITypeReasons'):
                    declared.add(entry['NSPrivacyAccessedAPIType'])
                    reasons.setdefault(entry['NSPrivacyAccessedAPIType'], set()).update(entry['NSPrivacyAccessedAPITypeReasons'])
        if group_defaults and APP_GROUP_REASON not in reasons.get('NSPrivacyAccessedAPICategoryUserDefaults', set()):
            errors.append(f'{name}: App Group UserDefaults suite at {group_defaults} needs reason {APP_GROUP_REASON}')
        for category, where in sorted(used.items()):
            if category not in declared:
                errors.append(f'{name}: {category} used at {where} but not declared in {manifests[0].relative_to(root)}')
        report.append(f'{name}: uses {sorted(c.removeprefix("NSPrivacyAccessedAPICategory") for c in used) or "none"}')
    return errors, report


def self_test():
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp).resolve()  # macOS: /var is a symlink to /private/var
        (root / 'Native/P').mkdir(parents=True)
        (root / 'Sources/Pkg').mkdir(parents=True)
        (root / 'Sources/App').mkdir(parents=True)
        (root / 'Package.swift').write_text('.target(name: "Pkg", dependencies: [])')
        (root / 'Sources/Pkg/Clock.swift').write_text('let t = ProcessInfo.processInfo.systemUptime\n')
        (root / 'Sources/App/A.swift').write_text('@AppStorage("x") var x = false\n// UserDefaults in a comment\n'
                                                   '/* systemUptime\n in a block */ let s = "statfs( in a string"\n')
        def manifest(categories):
            entries = [{'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategory' + c, 'NSPrivacyAccessedAPITypeReasons': ['X']} for c in categories]
            (root / 'Native/P/PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({'NSPrivacyAccessedAPITypes': entries}))
        ids = {n: f'{i:024X}' for i, n in enumerate(['t', 'src', 'res', 'fw', 'b1', 'b2', 'b3', 'r1', 'r2', 'pd'], 1)}
        project = root / 'Native/X.xcodeproj'
        project.mkdir()
        lines = [
            f'{ids["t"]} = {{ isa = PBXNativeTarget; buildPhases = ({ids["src"]},{ids["fw"]},{ids["res"]},); name = App; productType = "com.apple.product-type.application"; }};',
            f'{ids["src"]} = {{ isa = PBXSourcesBuildPhase; files = ({ids["b1"]},); }};',
            f'{ids["res"]} = {{ isa = PBXResourcesBuildPhase; files = ({ids["b2"]},); }};',
            f'{ids["fw"]} = {{ isa = PBXFrameworksBuildPhase; files = ({ids["b3"]},); }};',
            f'{ids["b1"]} = {{ isa = PBXBuildFile; fileRef = {ids["r1"]}; }};',
            f'{ids["b2"]} = {{ isa = PBXBuildFile; fileRef = {ids["r2"]}; }};',
            f'{ids["b3"]} = {{ isa = PBXBuildFile; productRef = {ids["pd"]}; }};',
            f'{ids["r1"]} = {{ isa = PBXFileReference; path = "../Sources/App/A.swift"; sourceTree = SOURCE_ROOT; }};',
            f'{ids["r2"]} = {{ isa = PBXFileReference; path = "P/PrivacyInfo.xcprivacy"; sourceTree = SOURCE_ROOT; }};',
            f'{ids["pd"]} = {{ isa = XCSwiftPackageProductDependency; productName = Pkg; }};',
        ]
        (project / 'project.pbxproj').write_text('\n'.join(lines) + '\n')
        manifest(['UserDefaults', 'SystemBootTime'])
        assert check(root, project)[0] == [], check(root, project)[0]
        manifest(['UserDefaults'])
        assert any('SystemBootTime used at' in e and 'Clock.swift' in e for e in check(root, project)[0]), 'missed a package API'
        manifest(['SystemBootTime'])
        assert any('UserDefaults used at' in e for e in check(root, project)[0]), 'missed @AppStorage'
        app = root / 'Sources/App/A.swift'
        app.write_text(app.read_text() + 'let d = UserDefaults(suiteName: "group.x")\n')
        manifest(['UserDefaults', 'SystemBootTime'])
        assert any('needs reason 1C8F.1' in e for e in check(root, project)[0]), 'missed an App Group suite'
        entries = [{'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategoryUserDefaults', 'NSPrivacyAccessedAPITypeReasons': ['CA92.1', '1C8F.1']},
                   {'NSPrivacyAccessedAPIType': 'NSPrivacyAccessedAPICategorySystemBootTime', 'NSPrivacyAccessedAPITypeReasons': ['35F9.1']}]
        (root / 'Native/P/PrivacyInfo.xcprivacy').write_bytes(plistlib.dumps({'NSPrivacyAccessedAPITypes': entries}))
        assert check(root, project)[0] == [], check(root, project)[0]
        (root / 'Native/P/PrivacyInfo.xcprivacy').unlink()
        assert any('referenced but missing' in e for e in check(root, project)[0]), 'missed a missing manifest file'
        pbx = project / 'project.pbxproj'
        pbx.write_text(pbx.read_text().replace(f'files = ({ids["b2"]},)', 'files = ()'))
        assert any('no PrivacyInfo.xcprivacy' in e for e in check(root, project)[0]), 'missed a target without a manifest'
    print('Privacy manifest self-test passed (declared, comments and strings ignored, missing package API, missing app API, App Group suite, missing file, no manifest).')


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--project', type=Path, default=ROOT / 'Native/Still.xcodeproj')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    errors, report = check(ROOT, args.project.resolve())
    print('\n'.join(report))
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print('Every bundle declares the required-reason APIs it uses.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
