import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import zipfile

SCRIPT = Path(__file__).resolve().parents[2] / 'Scripts/check_device_firmware.py'
spec = importlib.util.spec_from_file_location('check_device_firmware', SCRIPT)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class FirmwarePackagingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.source = self.root / 'Resources/DeviceFirmware.bundle'
        resources = self.source / 'Contents/Resources'
        resources.mkdir(parents=True)
        (self.source / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': 'com.slashvibe.device-firmware'}))
        (resources / 'provenance.json').write_text(json.dumps({t: {} for t in ('p4', 'tx', 'rx')}))
        targets = {}
        for target in ('p4', 'tx', 'rx'):
            entry = {}
            for kind in (('image', 'assets') if target == 'p4' else ('image', 'manifest')):
                name = target + '-' + kind
                data = name.encode()
                (resources / name).write_bytes(data)
                entry[kind] = {'path': name, 'sha256': hashlib.sha256(data).hexdigest()}
            targets[target] = entry
        self.catalog = {'version': 1, 'targets': targets}
        self.write_catalog()

    def tearDown(self):
        self.temporary.cleanup()

    def write_catalog(self):
        (self.source / 'Contents/Resources/catalog.json').write_text(json.dumps(self.catalog))

    def test_complete_app_and_zip_preserve_all_pinned_bytes(self):
        expected = check.package_files(self.source)
        app = self.root / 'SlashVibe.app'
        shutil.copytree(self.source, app / check.APP_RELATIVE)
        check.verify_app(app, expected)
        archive = self.root / 'complete.zip'
        with zipfile.ZipFile(archive, 'w') as container:
            for name, data in expected.items():
                container.writestr('SlashVibe.app/' + check.APP_RELATIVE.as_posix() + '/' + name, data)
        check.verify_zip(archive, expected)
        (app / check.APP_RELATIVE / 'Contents/Resources/tx-image').unlink()
        with self.assertRaises(ValueError):
            check.verify_app(app, expected)

    def test_zip_missing_rx_fails(self):
        expected = check.package_files(self.source)
        archive = self.root / 'incomplete.zip'
        with zipfile.ZipFile(archive, 'w') as container:
            for name, data in expected.items():
                if not name.endswith('rx-image'):
                    container.writestr('SlashVibe.app/' + check.APP_RELATIVE.as_posix() + '/' + name, data)
        with self.assertRaises(ValueError):
            check.verify_zip(archive, expected)

    def test_untracked_firmware_cannot_enter_release(self):
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        expected = check.package_files(self.source)
        with self.assertRaises(ValueError):
            check.require_tracked(self.source, expected, self.root)
        subprocess.run(['git', '-C', str(self.root), 'add', 'Resources'], check=True)
        check.require_tracked(self.source, expected, self.root)

    def test_corrupt_payload_or_missing_target_fails(self):
        (self.source / 'Contents/Resources/tx-image').write_bytes(b'corrupted')
        with self.assertRaises(ValueError):
            check.package_files(self.source)
        self.catalog['targets'].pop('tx')
        self.write_catalog()
        with self.assertRaises(ValueError):
            check.package_files(self.source)

    def test_every_target_subset_including_empty_is_a_valid_release_package(self):
        original = self.catalog['targets'].copy()
        for mask in range(8):
            targets = {target: original[target] for index, target in enumerate(('tx', 'rx', 'p4'))
                       if mask & (1 << index)}
            self.catalog['targets'] = targets
            self.write_catalog()
            (self.source / 'Contents/Resources/provenance.json').write_text(json.dumps({t: {} for t in targets}))
            expected = check.package_files(self.source)
            self.assertEqual(len(expected), 3 + sum(len(entry) for entry in targets.values()))

    def test_stale_firmware_left_in_app_or_zip_fails(self):
        for target, entry in self.catalog['targets'].items():
            for record in entry.values():
                (self.source / 'Contents/Resources' / record['path']).unlink()
        self.catalog['targets'] = {}
        self.write_catalog()
        (self.source / 'Contents/Resources/provenance.json').write_text('{}')
        expected = check.package_files(self.source)
        app = self.root / 'SlashVibe.app'
        shutil.copytree(self.source, app / check.APP_RELATIVE)
        (app / check.APP_RELATIVE / 'Contents/_CodeSignature').mkdir()
        (app / check.APP_RELATIVE / 'Contents/_CodeSignature/CodeResources').write_bytes(b'seal')
        check.verify_app(app, expected)
        (app / check.APP_RELATIVE / 'Contents/Resources/p4').mkdir()
        (app / check.APP_RELATIVE / 'Contents/Resources/p4/lvgl_demo_v9.bin').write_bytes(b'stale')
        with self.assertRaises(ValueError):
            check.verify_app(app, expected)
        archive = self.root / 'stale.zip'
        prefix = 'SlashVibe.app/' + check.APP_RELATIVE.as_posix() + '/'
        with zipfile.ZipFile(archive, 'w') as container:
            for name, data in expected.items():
                container.writestr(prefix + name, data)
        check.verify_zip(archive, expected)
        with zipfile.ZipFile(archive, 'a') as container:
            container.writestr(prefix + 'Contents/Resources/tx/db_update_data.bin', b'stale')
        with self.assertRaises(ValueError):
            check.verify_zip(archive, expected)

    def test_paths_cannot_escape_the_package(self):
        self.catalog['targets']['rx']['image']['path'] = '../outside.bin'
        self.write_catalog()
        with self.assertRaises(ValueError):
            check.package_files(self.source)


if __name__ == '__main__':
    unittest.main()
