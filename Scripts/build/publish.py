#!/usr/bin/env python3
"""Build and submit once. Finish from the original build's saved DMG and receipt."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parent.parent.parent
VERSION = r'[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?'


def run(*args, **kwargs):
    return subprocess.run([str(a) for a in args], check=True, **kwargs)


def output(*args):
    return subprocess.check_output([str(a) for a in args], text=True).strip()


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def write_json(path, data):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(data, indent=2) + '\n')
    temporary.replace(path)


def emit(**values):
    print(json.dumps(values), flush=True)
    if os.environ.get('GITHUB_OUTPUT'):
        with open(os.environ['GITHUB_OUTPUT'], 'a') as stream:
            stream.writelines(f'{key}={value}\n' for key, value in values.items())


def metadata(folder):
    data = json.loads((folder / 'build.json').read_text())
    if (not re.fullmatch(VERSION, data['version']) or not re.fullmatch('[0-9a-f]{40}', data['commit'])
            or data['sha256'] != digest(folder / 'signed.dmg')):
        raise RuntimeError('Invalid build metadata or DMG checksum mismatch')
    return data


def notary(folder, command, target, timeout=300):
    if os.environ.get('NOTARY_PROFILE'):
        auth = ['--keychain-profile', os.environ['NOTARY_PROFILE']]
    else:
        auth = ['--key', os.environ['NOTARY_ASC_KEY_P8'], '--key-id', os.environ['NOTARY_ASC_KEY_ID'],
                '--issuer', os.environ['NOTARY_ASC_ISSUER_ID']]
    try:
        result = run('xcrun', 'notarytool', command, target, *auth, '--output-format', 'json',
                     capture_output=True, text=True, timeout=timeout)
    except subprocess.CalledProcessError as error:
        (folder / f'{command}-error.txt').write_text((error.stdout or '') + (error.stderr or ''))
        raise RuntimeError(f'notarytool {command} failed; diagnostic saved') from None
    except subprocess.TimeoutExpired:
        if command == 'info':
            raise TimeoutError('Apple status query timed out') from None
        raise RuntimeError(f'notarytool {command} timed out; Apple may still be processing') from None
    data = json.loads(result.stdout)
    write_json(folder / f'{command}.json', data)
    return data


def build(folder, backend):
    if (folder / 'build.json').exists():
        raise RuntimeError('Build already exists; choose a new directory or finish this build')
    identity = os.environ.get('SIGNING_IDENTITY', 'Developer ID Application')
    if identity in ('-', 'Apple Development'):
        raise RuntimeError('Developer ID Application signing required')
    run(ROOT / 'Scripts/build/build_app.sh', 'qas', '--env', backend)
    version = output('/usr/libexec/PlistBuddy', '-c', 'Print :CFBundleShortVersionString',
                     ROOT / 'dist/SlashVibe.app/Contents/Info.plist')
    if not re.fullmatch(VERSION, version):
        raise RuntimeError('Invalid release version')
    run(ROOT / 'Scripts/build/build_dmg.sh', '--skip-build', '--layout', 'template',
        env=dict(os.environ, SLASHVIBE_DMG_OUTPUT=str(folder / 'signed.dmg')))
    run('codesign', '--force', '--sign', identity, '--timestamp', folder / 'signed.dmg')
    run('codesign', '--verify', '--strict', folder / 'signed.dmg')
    write_json(folder / 'build.json', dict(version=version, commit=output('git', '-C', ROOT, 'rev-parse', 'HEAD'),
               sha256=digest(folder / 'signed.dmg')))


def submit(folder):
    metadata(folder)
    if (folder / 'submit.json').exists():
        raise RuntimeError('Already submitted; use finish to check notarization')
    receipt = notary(folder, 'submit', folder / 'signed.dmg')
    emit(submission_id=str(uuid.UUID(receipt['id'])))


def restore(folder, run_id):
    if not run_id.isdecimal():
        raise RuntimeError('Invalid build run ID')
    repo = os.environ['GITHUB_REPOSITORY']
    info = json.loads(output('gh', 'api', f'repos/{repo}/actions/runs/{run_id}'))
    if (info['event'] != 'workflow_dispatch' or info['status'] != 'completed'
            or info['path'] != '.github/workflows/release.yml'
            or info['head_repository']['full_name'] != repo):
        raise RuntimeError('Use a completed original build run from the same repository')
    artifacts = json.loads(output('gh', 'api', f'repos/{repo}/actions/runs/{run_id}/artifacts?per_page=100'))['artifacts']
    # A build rerun has a new attempt. Never mix its DMG with another attempt's receipt.
    prefix = f'notary-build-{run_id}-'
    builds = [a for a in artifacts if a['name'].startswith(prefix) and not a['expired']]
    name = max(builds, key=lambda a: int(a['name'][len(prefix):]))['name']
    run('gh', 'run', 'download', run_id, '--repo', repo, '--name', name, '--dir', folder)
    receipt = name.replace('notary-build-', 'notary-receipt-', 1)
    if any(a['name'] == receipt and not a['expired'] for a in artifacts):
        run('gh', 'run', 'download', run_id, '--repo', repo, '--name', receipt, '--dir', folder)
    data = metadata(folder)
    if data['commit'] != info['head_sha']:
        raise RuntimeError('Build metadata does not match the source run')
    emit(commit=data['commit'])


def finish(folder, wait_minutes=5):
    data = metadata(folder)
    receipt = folder / 'submit.json'
    if not receipt.exists():
        raise RuntimeError('Missing submission receipt; cannot resume. Start a new build (CI: leave resume_run_id empty; local: use a new --checkpoint directory).')
    submission_id = str(uuid.UUID(json.loads(receipt.read_text())['id']))
    deadline = time.monotonic() + wait_minutes * 60
    while True:
        remaining = deadline - time.monotonic()
        try:
            info = notary(folder, 'info', submission_id,
                          timeout=min(300, max(0.001, remaining)) if wait_minutes else 300)
        except TimeoutError:
            if not wait_minutes:
                raise
            emit(status='Query timed out; resume to check Apple', submission_id=submission_id)
            return
        if info['id'].lower() != submission_id:
            raise RuntimeError('Apple returned a different submission ID')
        emit(status=info['status'], submission_id=submission_id)
        if info['status'] != 'In Progress':
            break
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not wait_minutes:
            return
        time.sleep(min(30, remaining))
        if time.monotonic() >= deadline:
            return
    log = notary(folder, 'log', submission_id)
    if info['status'] != 'Accepted' or log.get('sha256', '').lower() != data['sha256']:
        raise RuntimeError('Not accepted or mismatched DMG; inspect log.json')
    final = folder / 'final.dmg'
    shutil.copy2(folder / 'signed.dmg', final)
    for command in [('xcrun', 'stapler', 'staple'), ('xcrun', 'stapler', 'validate'),
                    ('codesign', '--verify', '--strict'), ('hdiutil', 'verify'),
                    ('spctl', '-a', '-t', 'open', '--context', 'context:primary-signature', '-v')]:
        run(*command, final)
    with tempfile.TemporaryDirectory(prefix='slashvibe-verify-') as mount:
        run('hdiutil', 'attach', final, '-readonly', '-nobrowse', '-mountpoint', mount)
        try:
            app = Path(mount) / 'SlashVibe.app'
            run('codesign', '--verify', '--deep', '--strict', app)
            run('python3', ROOT / 'Scripts/check_device_firmware.py', '--app', app)
            run('spctl', '-a', '-t', 'exec', '-v', app)
        finally:
            run('hdiutil', 'detach', mount)
    (folder / 'final.dmg.sha256').write_text(f'{digest(final)}  final.dmg\n')
    emit(complete='true', version=data['version'], commit=data['commit'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['build', 'submit', 'finish', 'restore'])
    parser.add_argument('--checkpoint', type=Path, default=ROOT / 'release/notarization')
    parser.add_argument('--env', choices=['dev', 'qas', 'local'], default='qas')
    parser.add_argument('--run-id', default='')
    parser.add_argument('--wait-minutes', type=int, default=5, help='Apple wait budget, 0–60 minutes (default: 5)')
    args = parser.parse_args()
    if not 0 <= args.wait_minutes <= 60:
        parser.error('--wait-minutes must be between 0 and 60')
    folder = args.checkpoint.resolve()
    folder.mkdir(parents=True, exist_ok=True)
    if args.action == 'build':
        build(folder, args.env)
    elif args.action == 'submit':
        submit(folder)
        if args.wait_minutes:
            finish(folder, args.wait_minutes)
    elif args.action == 'restore':
        restore(folder, args.run_id)
    else:
        finish(folder, args.wait_minutes)


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f'ERROR: {error}')
