#!/usr/bin/env python3
"""Hard redline gate: refuses to pack/release if ANY previously fixed feature regressed!"""
import hashlib, struct, subprocess, sys, zlib
from pathlib import Path

ROOT = Path.home() / 'unixnu_work/UniXNU'
DEVICE = Path.home() / 'unixnu_work/device'
UEFI = Path.home() / 'unixnu_work/uefi-sheng'
WORK_DIR = ROOT / 'out/sheng/macos-27.3-26C5035r/sheng_macos'
MERGE_DIR = WORK_DIR / 'runtime/sheng_v101_final'

errors = []
def check(cond, msg):
    if cond:
        print(f'[PASS] {msg}')
    else:
        print(f'[FAIL] {msg}')
        errors.append(msg)

# 1. 480x480 Apple Logo & Silent UEFI/DarwinBoot/Menu
logo = UEFI / 'Silicon/Silicium/SiliciumPkg/Include/Resources/BootLogo.bmp'
check(logo.is_file() and logo.stat().st_size == 231478, '480x480 white Apple BootLogo.bmp (231478B)')
check('PcdDebugPrintErrorLevel|0x00000000' in (UEFI / 'Silicon/Silicium/SiliciumPkg/SiliciumPkg.dsc.inc').read_text(), 'UEFI PcdDebugPrintErrorLevel=0 (100% silent)')
check('if (RemainingMs == 0)' in (ROOT / 'package/UniXNUPkg/Library/UniXNULib/Menu.c').read_text(), 'UniXNU Menu.c timeout=0 silent skip')

# 2. Gold v3 data.dbr & v3 VROOTKEY
dbr = WORK_DIR / 'runtime/data.dbr'
dbr_sha = hashlib.sha256(dbr.read_bytes()).hexdigest() if dbr.is_file() else ''
check(dbr_sha == '84e28e963e7adf62a05893258b1e525594ba321d2063e4cdee516590bc2fb3fd', f'Gold v3 data.dbr exact SHA256 ({dbr_sha[:16]})')
vk = DEVICE / 'scripts/policies/macos-27.3-26C5035r/VROOTKEY'
vk_sha = hashlib.sha256(vk.read_bytes()).hexdigest() if vk.is_file() else ''
check(vk_sha.startswith('9d1d07ce'), f'v3 VROOTKEY SHA256 ({vk_sha[:16]})')

# 3. board.toml critical kernel_args
bt = (DEVICE / 'board.toml').read_text()
for arg in ['"aks-keybag=0"', '"touch-pen=1"', '"virtual-keyboard=1"', '"touch-split=1"', '"buttons=1"', '"keyboard=1"', '"fingerprint=1"']:
    check(arg in bt, f'board.toml has {arg}')

# 4. Firmware completeness
for fw in ['fpcsheng.mbn', 'keymint.mbn', 'devauth.mbn', 'MCU_Upgrade.bin', 'vpu30_4v.mbn']:
    check((DEVICE / 'firmware' / fw).is_file(), f'firmware/{fw} present')

# 5. Kernel symbols (PR #294 + OS2/3/4 FastCharge + Focus Pen + Virtual Keyboard)
kc = WORK_DIR / 'kernel/kernel'
if not kc.is_file():
    kcs = list((WORK_DIR / 'kernel').glob('kernel.macho'))
    kc = kcs[0] if kcs else kc
if kc.is_file():
    nm = subprocess.check_output(['nm', str(kc)], text=True, errors='ignore')
    for sym in ['native_hid_pen_allocate', 'native_hid_pen_pointer_allocate', 'native_hid_pen_report',
                'native_hid_pen_ble_sample', 'native_hid_virtual_keyboard_allocate',
                'native_hid_virtual_keyboard_control_allocate', 'sheng_pen_update',
                'sheng_battmgr_init', 'sheng_charge_auth_next']:
        check(sym in nm, f'kernel symbol {sym}')
else:
    check(False, f'kernel binary found ({kc})')

# 6. Addon contents (ShengKeyboard + Focus Pen + securetoken-disable + sheng-defaults v2 + keyboardtype)
addon = MERGE_DIR / 'addon-final.bin'
if addon.is_file():
    data = addon.read_bytes()
    cnt = struct.unpack_from('<I', data, 8)[0]
    at, names = 24, set()
    for _ in range(cnt):
        plen, mode, size, packed = struct.unpack_from('<IIQQ', data, at)
        at += 24
        name = data[at:at+plen-1].decode()
        at += (plen + 7) & ~7
        at += (packed + 7) & ~7
        names.add(name)
    print(f'ADDON_FILE_COUNT={len(names)}')
    for req in [
        'Applications/ShengKeyboard.app/Contents/MacOS/ShengKeyboard',
        'Library/LaunchAgents/org.unixnu.sheng-keyboard.plist',
        'Applications/Xiaomi Pen.app/Contents/MacOS/xiaomi-pen-status',
        'Library/LaunchAgents/org.unixnu.xiaomi-pen-status.plist',
        'Library/LaunchDaemons/org.unixnu.focus-pen.plist',
        'bin/unixnu-focus-pen',
        'Library/LaunchDaemons/org.unixnu.securetoken-disable.plist',
        'Library/LaunchDaemons/org.unixnu.sheng-defaults.plist',
        'Library/Preferences/com.apple.keyboardtype.plist',
    ]:
        check(req in names, f'addon contains {req}')
else:
    check(False, f'addon-final.bin exists ({addon})')

# 7. ShengKeyboard hot-unplug watchdog source check
mm = (DEVICE / 'tools/tablet/ShengKeyboard/OPDTouchBridge.mm').read_text()
check('refreshExternalKeyboards' in mm and '_keyboardWatchdog' in mm and 'OPDExternalKeyboardDidChange' in mm,
      'ShengKeyboard OPDTouchBridge hot-unplug live refresh + 1.5s watchdog')

if errors:
    print(f'\nREDLINE_VERIFY_FAILED ({len(errors)} errors)')
    sys.exit(1)
print('\n=== ALL_REDLINES_PASSED_100PCT ===')
