#!/usr/bin/env python3
"""Make InjectionIII's gzip command cache from actual successful Debug build output.

Xcode 26 CLI activity logs can end before the app target's frontend commands.
This dedicated cache is only consumed by InjectionIII; it is not a test result log.
"""
import argparse
import gzip
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('build_log', type=Path)
parser.add_argument('derived_data', type=Path)
args = parser.parse_args()
text = args.build_log.read_text()
if '** BUILD SUCCEEDED **' not in text:
    raise SystemExit('Hot UI command cache requires a successful Debug build.')
commands = [line.strip() for line in text.splitlines()
            if '/swift-frontend ' in line and '-module-name SlashVibeApp ' in line
            and '-primary-file ' in line]
if not commands:
    raise SystemExit('No app frontend commands captured. Enable EMIT_FRONTEND_COMMAND_LINES and rebuild changed UI sources.')
output = args.derived_data / 'Logs/Build/slashvibe-hot-compiler.xcactivitylog'
# Keep previous commands for UI files unchanged by an incremental build.
previous = gzip.decompress(output.read_bytes()).decode().splitlines() if output.exists() else []
output.parent.mkdir(parents=True, exist_ok=True)
output.write_bytes(gzip.compress(('\r'.join(commands + previous) + '\r').encode()))
print(f'Hot UI compiler commands captured: {len(commands)}')
