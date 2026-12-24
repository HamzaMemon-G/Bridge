"""Check an extracted source archive before compiling any release artifacts."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
blocked = {'.git', 'target', '.DS_Store', '__pycache__', 'xcuserdata'}
suffixes = {'.p12', '.p8', '.pem', '.key', '.pkg', '.app', '.driver', '.dmg',
            '.mobileprovision', '.zip', '.wav', '.aiff', '.m4a', '.o', '.dylib'}
private = re.compile(rb'/Users' rb'/[^/\s]+/|-----BEGIN [A-Z ]*PRIVATE KEY-----|'
                     rb'192\.168\.\d+\.\d+|github_pat_[a-zA-Z0-9_]{32,}')
errors = []
for path in sorted(root.rglob('*')):
    name = path.relative_to(root)
    if path.is_symlink() or path.name in blocked or path.name.startswith('.env') or path.suffix.lower() in suffixes:
        errors.append(f'Unexpected archive entry {name}')
        continue
    if not path.is_file():
        continue
    data = path.read_bytes()
    if private.search(data):
        errors.append(f'Review possible private data in {name}')
    if path.suffix == '.md':
        for url in re.findall(r'\]\(([^)]+)\)', data.decode()):
            dest = url.split('#')[0]
            if not dest or dest.startswith(('https://', 'http://')):
                continue
            target = (path.parent / dest).resolve()
            if root not in target.parents or not target.exists():
                errors.append(f'Broken local link in {name} to {dest}')
if errors:
    sys.exit('\n'.join(errors))
print('PASS • source archive hygiene and Markdown file links')
