#!/usr/bin/env python3
"""Prepare a fresh macOS Data seed (abc/123456 + Beijing time + zh-Hans + Pinyin + auto-grow)
and companion repos (NativeMetal + pinned uefi-sheng) for sheng packaging."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tomllib

DEVICE = Path(__file__).resolve().parents[1]
ROOT = Path(os.environ.get('UNIXNU_ROOT') or
            (DEVICE / tomllib.loads((DEVICE / 'board.toml').read_text())['package']['unixnu'])).resolve()
WORKSPACE = ROOT.parent
NATIVEMETAL_COMMIT = '13fdbead63070f54d7f0a95dfbbac80874fc1c81'
UEFI_COMMIT = 'f8cd5789f33614fabee0901fbb512b050efbaa58'

sys.path.insert(0, str(ROOT / 'scripts'))
from unixnu.cli import parser as cli_parser, prepare
from unixnu.config import Context
from unixnu.ipsw import Ipsw
from unixnu.userdata import disk_blocks, image_size


def ensure_companions():
    # Ensure NativeMetal checkout exists (older saysea77 workflow didn't check it out)
    nm = WORKSPACE / 'NativeMetal'
    if not (nm / '.git').exists():
        print(f'[sheng] Cloning UniXNU/NativeMetal @ {NATIVEMETAL_COMMIT[:12]}...')
        subprocess.run(['git', 'clone', 'https://github.com/UniXNU/NativeMetal.git', str(nm)], check=True)
    subprocess.run(['git', '-C', str(nm), 'fetch', '--depth', '1', 'origin', NATIVEMETAL_COMMIT], check=False)
    subprocess.run(['git', '-C', str(nm), 'checkout', '-f', NATIVEMETAL_COMMIT], check=True)
    os.environ['NATIVE_METAL_DIR'] = str(nm)
    os.environ['UNIXNU_NATIVEMETAL_DIR'] = str(nm)

    # Ensure uefi-sheng is at pinned Steve233333 / companion-pins commit
    uefi = WORKSPACE / 'uefi-sheng'
    if (uefi / '.git').exists():
        head = subprocess.check_output(['git', '-C', str(uefi), 'rev-parse', 'HEAD'], text=True).strip()
        if head != UEFI_COMMIT:
            print(f'[sheng] Updating uefi-sheng {head[:12]} -> {UEFI_COMMIT[:12]}...')
            subprocess.run(['git', '-C', str(uefi), 'fetch', '--depth', '1', 'origin', UEFI_COMMIT], check=True)
            subprocess.run(['git', '-C', str(uefi), 'checkout', '-f', UEFI_COMMIT], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reuse-policies', action='store_true', help='use the selected profile\'s signed root headers and public key')
    args = parser.parse_args()
    ensure_companions()
    subprocess.run([sys.executable, str(DEVICE / 'scripts/extract-files.py'),
                    '--device', str(DEVICE)], check=True)
    subprocess.run([sys.executable, str(DEVICE / 'drivers/Ath12kWifi/tools/fetch-sources.py')], check=True)
    ctx = Context(cli_parser().parse_args(['build', 'kernel', '-D', str(DEVICE), '--os', 'macos-27']))
    prepare(ctx, ['kernel'])
    source = Ipsw(ctx)
    runtime = ctx.work / 'runtime'
    runtime.mkdir(parents=True, exist_ok=True)
    seed = Path(ctx.args.data_ramdisk).expanduser().resolve() if ctx.args.data_ramdisk else runtime / 'data.dbr'
    if ctx.args.data_ramdisk and not seed.is_file():
        raise SystemExit(f'Preserved Data seed not found: {seed}')
    # Always build a fresh abc/123456 CN/Beijing-time seed (never reuse stale cached unixnu seed)
    if not ctx.args.data_ramdisk and seed.exists():
        seed.unlink()
    if not seed.exists():
        name = 'abc'
        password = '123456'
        env = dict(os.environ)
        env['UNIXNU_ROOT'] = str(ROOT)
        subprocess.run(['sudo', '-E', sys.executable, str(DEVICE / 'scripts/make-sheng-cn-seed.py'),
                        str(source.disk_image('OS')), str(seed), '--gib',
                        str(ctx.board['payload']['runtime']['data_gib']), '--skip-setup',
                        '--user-stdin', '--auto-login'],
                       input=json.dumps({'name': name, 'password': password}).encode(),
                       env=env, check=True)
        subprocess.run(['sudo', 'chown', str(os.getuid()), str(seed)], check=True)
    policies = ctx.work / 'policies'
    shipped_policies = ctx.device / 'scripts/policies' / ctx.work.parent.name
    if args.reuse_policies:
        def has_policy_files(base):
            return all((base / window['name'] / name).is_file()
                       for window in ctx.board['userdata']['windows']
                       for name in ('manifest.header.bin', 'trusted-key.bin', 'verification.json'))
        if not has_policy_files(policies) and not has_policy_files(shipped_policies):
            raise SystemExit('Import the selected boot image policies with scripts/import-root-policies.py before reusing them')
        print('Reusing the selected profile signed root policy inputs.')
        return
    policies.mkdir(parents=True, exist_ok=True)
    for window in ctx.board['userdata']['windows']:
        name = window['name']
        image = source.disk_image(window['component'])
        raw = runtime / f'{name}.raw'
        size = image_size(image)
        try:
            with raw.open('wb') as output:
                for block in disk_blocks(image, size):
                    output.write(block)
            volume = ctx.board['root'][name.lower() + '_volume_uuid']
            subprocess.run([sys.executable, str(ROOT / 'scripts/make-root-policies.py'),
                            '--tree', str(ctx.tree), '--output', str(policies),
                            '--window', f'{name}={raw}:{volume}'], check=True)
        finally:
            raw.unlink(missing_ok=True)


if __name__ == '__main__':
    main()
