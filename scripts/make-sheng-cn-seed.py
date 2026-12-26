#!/usr/bin/env python3
"""Wrapper around UniXNU/scripts/make-macos-data-seed.py that injects Beijing timezone,
NTP auto-sync, Simplified Chinese + Pinyin defaults, and first-boot APFS auto-grow
directly into the mounted APFS Data volume BEFORE DBRDISK1 packing."""
import importlib.util
import os
import plistlib
import sys
from pathlib import Path

UNIXNU_SEED_SCRIPT = Path(os.environ['UNIXNU_ROOT']) / 'scripts/make-macos-data-seed.py'
sys.path.insert(0, str(UNIXNU_SEED_SCRIPT.parent))
spec = importlib.util.spec_from_file_location('unixnu_make_macos_data_seed', UNIXNU_SEED_SCRIPT)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

_orig_add_auto_login = mod.add_auto_login


def _write_plist(path: Path, data: dict, uid: int = 0, gid: int = 0, mode: int = 0o644):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(data, fmt=plistlib.FMT_BINARY))
    os.chmod(path, mode)
    os.chown(path, uid, gid)


def _patched_add_auto_login(mount: Path, name: str, password: str):
    _orig_add_auto_login(mount, name, password)

    # 1. Beijing timezone (Asia/Shanghai) + automatic network time sync (timed + ntp.conf)
    localtime = mount / 'private/etc/localtime'
    localtime.parent.mkdir(parents=True, exist_ok=True)
    if localtime.exists() or localtime.is_symlink():
        localtime.unlink()
    os.symlink('/var/db/timezone/zoneinfo/Asia/Shanghai', localtime)
    os.lchown(localtime, 0, 0)

    _write_plist(mount / 'Library/Preferences/com.apple.timed.plist', {
        'TMAutomaticTimeOnlyEnabled': True,
        'TMAutomaticTimeZoneEnabled': True,
    })
    ntp_conf = mount / 'private/etc/ntp.conf'
    ntp_conf.write_text('server ntp.aliyun.com.\nserver time.apple.com.\n', encoding='utf-8')
    os.chmod(ntp_conf, 0o644)
    os.chown(ntp_conf, 0, 0)

    # 2. Simplified Chinese UI + Simplified Pinyin input method + menu bar input icon + no screensaver lock password
    global_prefs = {
        'AppleLanguages': ['zh-Hans-CN', 'en-CN'],
        'AppleLocale': 'zh_CN',
        'AppleICUForce24HourTime': True,
    }
    _write_plist(mount / 'Library/Preferences/.GlobalPreferences.plist', global_prefs, 0, 0, 0o644)

    user_prefs_dir = mount / 'Users' / name / 'Library/Preferences'
    user_prefs_dir.mkdir(parents=True, exist_ok=True)
    os.chown(mount / 'Users' / name / 'Library', 501, 20)
    os.chown(user_prefs_dir, 501, 20)

    _write_plist(user_prefs_dir / '.GlobalPreferences.plist', global_prefs, 501, 20, 0o600)
    pinyin_src = {
        'Bundle ID': 'com.apple.inputmethod.SCIM',
        'Input Mode': 'com.apple.inputmethod.SCIM.ITABC',
        'InputSourceKind': 'Input Mode',
    }
    pinyin_parent = {
        'Bundle ID': 'com.apple.inputmethod.SCIM',
        'InputSourceKind': 'Keyboard Input Method',
    }
    us_src = {
        'InputSourceKind': 'Keyboard Layout',
        'KeyboardLayout ID': 0,
        'KeyboardLayout Name': 'U.S.',
    }
    _write_plist(user_prefs_dir / 'com.apple.HIToolbox.plist', {
        'AppleCurrentKeyboardLayoutInputSourceID': 'com.apple.keylayout.US',
        'AppleEnabledInputSources': [us_src, pinyin_parent, pinyin_src],
        'AppleSelectedInputSources': [pinyin_src],
    }, 501, 20, 0o600)
    _write_plist(user_prefs_dir / 'com.apple.TextInputMenu.plist', {'visible': True}, 501, 20, 0o600)
    _write_plist(user_prefs_dir / 'com.apple.screensaver.plist', {
        'askForPassword': 0,
        'askForPasswordDelay': 0,
    }, 501, 20, 0o600)

    # 3. Disable Guest login cleanly
    lw_path = mount / mod.LOGINWINDOW_PREFS
    lw_prefs = plistlib.loads(lw_path.read_bytes()) if lw_path.is_file() else {}
    lw_prefs['GuestEnabled'] = False
    _write_plist(lw_path, lw_prefs, 0, 0, 0o644)

    # 4. First-boot auto APFS resize + immediate Beijing NTP clock sync LaunchDaemon
    firstboot_sh = (
        'if [ ! -f /var/db/.sheng_apfs_grown ]; then '
        'diskutil apfs resizeContainer disk1 0 >/dev/null 2>&1 || '
        'diskutil apfs resizeContainer disk2 0 >/dev/null 2>&1 || true; '
        'touch /var/db/.sheng_apfs_grown; fi; '
        'ln -sf /var/db/timezone/zoneinfo/Asia/Shanghai /etc/localtime 2>/dev/null || true; '
        'systemsetup -settimezone Asia/Shanghai >/dev/null 2>&1 || true; '
        'systemsetup -setusingnetworktime on >/dev/null 2>&1 || true; '
        '(i=0; while [ $i -lt 45 ]; do '
        'if sntp -sS ntp.aliyun.com >/dev/null 2>&1 || sntp -sS time.apple.com >/dev/null 2>&1; then break; fi; '
        'i=$((i+1)); sleep 2; done) &'
    )
    daemon_plist = {
        'Label': 'org.unixnu.sheng-firstboot',
        'ProgramArguments': ['/bin/sh', '-c', firstboot_sh],
        'RunAtLoad': True,
        'UserName': 'root',
    }
    _write_plist(mount / 'Library/LaunchDaemons/org.unixnu.sheng-firstboot.plist', daemon_plist, 0, 0, 0o644)
    print(f'[sheng-cn-seed] Configured user={name}, Asia/Shanghai + NTP, zh-Hans-CN + Pinyin, auto APFS grow.')


mod.add_auto_login = _patched_add_auto_login

if __name__ == '__main__':
    mod.main()
