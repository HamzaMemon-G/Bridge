"""Verify the installer without installing any software or modifying audio devices."""
from pathlib import Path
import plistlib
import subprocess
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
pkg = root / 'target/Bridge.pkg'


def command(*args):
    return subprocess.check_output(args)


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    expanded = folder / 'product'
    command('pkgutil', '--expand-full', pkg, expanded)
    dist = ET.parse(expanded / 'Distribution')
    for page in ['welcome', 'readme', 'license', 'conclusion']:
        resource = expanded / 'Resources' / dist.find(page).get('file')
        require(b'Bridge2' not in resource.read_bytes(), f'Old branding in {page}')
        require(resource.stat().st_size > 0, f'Missing {page} page')
    require(dist.find('options').get('hostArchitectures') == 'arm64', 'Wrong architecture')
    expected = {'Mixer.pkg': ('/Applications', ['Bridge.app']),
                'Devices.pkg': ('/Library/Audio/Plug-Ins/HAL',
                    [f'Bridge2{name}.driver' for name in ['Main','Aux','Extra','Mix','Voice','Stream']])}
    require(set(p.name for p in expanded.glob('*.pkg')) == set(expected), 'Unexpected components')
    for filename, (destination, bundles) in expected.items():
        component = expanded / filename
        info = ET.parse(component / 'PackageInfo').getroot()
        require(info.get('install-location') == destination, 'Wrong install path')
        require(info.get('relocatable') == 'false' and not list(info.find('relocate')), 'Relocatable package')
        require(not (component / 'Scripts').exists(), 'Unexpected installer scripts')
        payload = component / 'Payload'
        require(sorted(p.name for p in payload.iterdir()) == sorted(bundles), 'Unexpected bundle')
        for bundle in bundles:
            command('codesign', '--verify', '--strict', payload / bundle)
            binary = payload / bundle / 'Contents/MacOS/Bridge'
            require(b'/Users/' not in binary.read_bytes(), f'Local path in {bundle}')
            require(command('lipo', '-archs', binary).strip() == b'arm64', 'Wrong executable architecture')
            require(b'minos 14.0\n' in command('otool', '-l', binary), 'Unexpected deployment target')
    # These queries only print selection state. Never invoke an install operation.
    for enabled in [None, 0, 1]:
        changes = folder / 'options.plist'
        opts = [] if enabled is None else [dict(choiceIdentifier='devices',
            choiceAttribute='selected', attributeSetting=enabled)]
        changes.write_bytes(plistlib.dumps(opts))
        result = plistlib.loads(command('/usr/sbin/installer', '-showChoicesAfterApplyingChangesXML',
                                       changes, '-pkg', pkg, '-target', '/'))
        selection = {r['choiceIdentifier']: r['attributeSetting'] for r in result
                     if r['choiceAttribute'] == 'selected'}
        require(selection == {'mixer': 1, 'devices': 1 if enabled is None else enabled},
                f'Unexpected choices {selection}')
print('PASS • full and app-only installer choices, resources, destinations and seven arm64 bundles')
