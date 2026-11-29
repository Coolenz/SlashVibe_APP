#!/usr/bin/env python3
"""Fail packaging if the pinned firmware is missing, corrupt, undeclared, or left out of Git.

An empty catalog (`"targets": {}`) is a valid package: the build ships no device
firmware and device updates come only from the signed-in remote download.
"""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'Resources/DeviceFirmware.bundle'
APP_RELATIVE = Path('Contents/Resources/DeviceFirmware.bundle')
METADATA = {'Contents/Info.plist', 'Contents/Resources/provenance.json', 'Contents/Resources/catalog.json'}


def package_files(source):
    source = source.resolve()
    files = {}

    def read(relative):
        path = source / relative
        if not path.resolve().is_relative_to(source) or not path.is_file():
            raise ValueError(f'missing or unsafe firmware file: {relative}')
        data = path.read_bytes()
        files[relative] = data
        return data

    info = plistlib.loads(read('Contents/Info.plist'))
    if info.get('CFBundleIdentifier') != 'com.slashvibe.device-firmware':
        raise ValueError('invalid firmware bundle identifier')
    provenance = json.loads(read('Contents/Resources/provenance.json'))
    catalog = json.loads(read('Contents/Resources/catalog.json'))
    if type(catalog.get('version')) is not int or catalog['version'] != 1:
        raise ValueError('unsupported firmware catalog version')
    targets = catalog.get('targets', {})
    if not set(targets).issubset({'p4', 'tx', 'rx'}) or set(provenance) != set(targets):
        raise ValueError('unknown firmware target or provenance does not match declared targets')
    for target, entry in targets.items():
        required = {'image'} if target == 'p4' else {'image', 'manifest'}
        allowed = {'image', 'assets'} if target == 'p4' else required
        if not required.issubset(entry) or not set(entry).issubset(allowed):
            raise ValueError(f'incomplete or invalid {target} package')
        for kind, record in entry.items():
            relative = record['path']
            parts = relative.split('/')
            if PurePosixPath(relative).is_absolute() or any(p in ('', '.', '..') for p in parts):
                raise ValueError(f'invalid {target}/{kind} path')
            data = read('Contents/Resources/' + relative)
            if not data or hashlib.sha256(data).hexdigest() != record['sha256']:
                raise ValueError(f'firmware SHA256 mismatch: {target}/{kind}')
    return files


def require_tracked(source, files, repository=ROOT):
    paths = [str((source / name).resolve().relative_to(repository.resolve())) for name in files]
    result = subprocess.run(['git', '-C', str(repository), 'ls-files', '--error-unmatch', '--', *paths],
                            capture_output=True, text=True)
    if result.returncode:
        raise ValueError('firmware package contains untracked files; add the complete package to Git before Release builds')


def verify_app(app, expected):
    root = app / APP_RELATIVE
    for name, data in expected.items():
        path = root / name
        if not path.is_file() or path.read_bytes() != data:
            raise ValueError(f'App firmware missing or differs from pinned source: {name}')
    # Signing adds Contents/_CodeSignature; anything else is a stale or undeclared payload.
    present = {path.relative_to(root).as_posix() for path in root.rglob('*') if path.is_file()}
    undeclared = sorted(name for name in present - set(expected)
                        if not name.startswith('Contents/_CodeSignature/'))
    if undeclared:
        raise ValueError(f'App firmware bundle contains undeclared files: {", ".join(undeclared)}')


def verify_zip(archive, expected):
    with zipfile.ZipFile(archive) as container:
        names = container.namelist()
        prefix = 'SlashVibe.app/' + APP_RELATIVE.as_posix() + '/'
        for name, data in expected.items():
            member = prefix + name
            if names.count(member) != 1 or container.read(member) != data:
                raise ValueError(f'ZIP firmware missing or differs from pinned source: {name}')
        undeclared = sorted(member[len(prefix):] for member in names
                            if member.startswith(prefix) and not member.endswith('/')
                            and member[len(prefix):] not in expected
                            and not member[len(prefix):].startswith('Contents/_CodeSignature/'))
        if undeclared:
            raise ValueError(f'ZIP firmware bundle contains undeclared files: {", ".join(undeclared)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--require-tracked', action='store_true')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--app', type=Path)
    group.add_argument('--zip', type=Path)
    args = parser.parse_args()
    try:
        files = package_files(SOURCE)
        if args.require_tracked:
            require_tracked(SOURCE, files)
        if args.app:
            verify_app(args.app, files)
        if args.zip:
            verify_zip(args.zip, files)
    except (ValueError, KeyError, TypeError, OSError, plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        print(f'Firmware package check failed: {error}', file=sys.stderr)
        return 1
    payloads = sorted(name for name in files if name not in METADATA)
    if payloads:
        print(f'Firmware package check passed: {len(payloads)} pinned firmware files')
    else:
        print('Firmware package check passed: this build ships no device firmware '
              '(empty catalog); device updates use the signed-in remote download')
    return 0


if __name__ == '__main__':
    sys.exit(main())
