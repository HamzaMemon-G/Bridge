"""Maintainer tool for an existing public GitHub repository. Read-only by default."""
import argparse
import json
import re
import subprocess


def api(path, method='GET'):
    result = subprocess.run(['gh', 'api', '--hostname', 'github.com', '--method',
                             method, path], check=True, stdout=subprocess.PIPE)
    return json.loads(result.stdout) if result.stdout.strip() else {}


def configure(repo, enable, request=api):
    if not re.fullmatch(r'[A-Za-z0-9-]+/[A-Za-z0-9_.-]+', repo) or repo.split('/')[1] in ('.', '..'):
        raise SystemExit('Expected OWNER/REPOSITORY on github.com')
    endpoint = 'repos/' + repo
    info = request(endpoint)
    if info['full_name'].lower() != repo.lower() or info.get('visibility') != 'public' or info.get('archived'):
        raise SystemExit('Requires an existing, active public repository. No changes made.')
    status = endpoint + '/private-vulnerability-reporting'
    if request(status).get('enabled') is True:
        return
    if not enable:
        raise SystemExit('Private reporting is disabled. No changes made.')
    if not info.get('permissions', {}).get('admin'):
        raise SystemExit('Administrator access required. No changes made.')
    request(status, 'PUT')
    if request(status).get('enabled') is not True:
        raise SystemExit('Enablement could not be verified. Check repository settings.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('repository', help='OWNER/REPOSITORY')
    parser.add_argument('--enable', action='store_true', help='Enable private vulnerability reporting')
    args = parser.parse_args()
    configure(args.repository, args.enable)
    print('Private reporting enabled on', args.repository)
